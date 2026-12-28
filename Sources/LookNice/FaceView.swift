import AppKit
import AVFoundation
import CoreImage

final class FaceView: NSView, CameraFrameReceiver {
    private let faceTracker = FaceTracker()
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let backdropLayer = CALayer()
    private let displayLayer = CALayer()
    private let edgeLayer = CAShapeLayer()
    private let shapeMask = CAShapeLayer()
    private let bottomCornerRadius: CGFloat = 28
    private let dockView = MirrorDockView(frame: NSRect(origin: .zero, size: MirrorDockView.size))
    private let statusView = StatusView(frame: .zero)

    /// Height of the strip below the feed that the eyes-only band grows on hover to
    /// hold the controls, so they never cover the eyes. The window drives this.
    var trayHeight: CGFloat = 0 {
        didSet { if trayHeight != oldValue { needsLayout = true } }
    }

    /// Called when a drag begins, once the pointer has clearly moved.
    var onDragStart: (() -> Void)?
    /// Called on every drag update with the proposed new x origin (in screen coordinates);
    /// the owner is responsible for clamping it to the top edge / around the notch.
    var onDragMove: ((CGFloat) -> Void)?
    /// Called once the drag ends (mouse up), so the owner can persist the final position.
    var onDragEnd: (() -> Void)?
    /// Called when the Face/Eyes crop toggle changes.
    var onCropModeChange: ((CropMode) -> Void)?
    /// Called when Face/Eyes or Transparent changes, from the bar or the menu.
    var onAppearanceChange: (() -> Void)?
    /// Called when the pointer enters or leaves the Mirror.
    var onHoverChange: ((Bool) -> Void)?

    private var dragOriginWindowX: CGFloat = 0
    private var dragOriginMouseScreenX: CGFloat = 0
    private var isDragging = false
    private let dragThreshold: CGFloat = 3
    private var isHovering = false
    private(set) var cropMode: CropMode = .face
    private(set) var isTransparent = false
    private var feedState: CameraFeedState = .starting
    private var trackingArea: NSTrackingArea?
    private var blurSafetyTimer: Timer?

    // MARK: - Transition blur state
    //
    // Read/written from both the main queue (trigger/settle) and the camera's
    // background output queue (per-frame radius sampling in cameraController(_:didOutput:)),
    // so every access goes through `blurLock`.
    private let blurLock = NSLock()
    private var blurActive = false
    private var blurStartTime: CFAbsoluteTime = 0
    private var blurExitTime: CFAbsoluteTime?
    private var blurExitStartRadius: CGFloat = 0

    private let blurEnterDuration: CFAbsoluteTime = 0.15
    private let blurExitDuration: CFAbsoluteTime = 0.35
    private let blurBaseRadius: CGFloat = 14
    private let blurOscillationAmplitude: CGFloat = 5
    private let blurOscillationPeriod: CFAbsoluteTime = 1.3

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.mask = shapeMask

        backdropLayer.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(backdropLayer)

        displayLayer.contentsGravity = .resizeAspectFill
        displayLayer.masksToBounds = true
        layer?.addSublayer(displayLayer)

        // A hairline along the sides and bottom keeps the Mirror's edge legible
        // over dark windows. Nothing along the top, which meets the notch.
        edgeLayer.fillColor = nil
        edgeLayer.strokeColor = NSColor.white.withAlphaComponent(0.16).cgColor
        edgeLayer.lineWidth = 1
        layer?.addSublayer(edgeLayer)

        addSubview(statusView)
        addSubview(dockView)
        dockView.onFaceTapped = { [weak self] in self?.setCropMode(.face) }
        dockView.onEyesTapped = { [weak self] in self?.setCropMode(.eyes) }
        dockView.onTransparentTapped = { [weak self] in
            guard let self else { return }
            self.setTransparent(!self.isTransparent)
        }
        dockView.update(cropMode: cropMode, isTransparent: isTransparent)
        statusView.show(.starting)

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("LookNice mirror")
    }

    /// Explains why the feed is dark instead of leaving a silent black box:
    /// still starting, permission denied, or frames stopped arriving mid-run.
    func setFeedState(_ state: CameraFeedState) {
        feedState = state
        statusView.show(state)
        if state != .running {
            // A frozen last frame would read as a live picture behind the message.
            withoutAnimation { displayLayer.contents = nil }
        }
        applyTransparency()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        withoutAnimation {
            let feedFrame = NSRect(
                x: 0,
                y: trayHeight,
                width: bounds.width,
                height: max(bounds.height - trayHeight, 0)
            )
            backdropLayer.frame = bounds
            displayLayer.frame = feedFrame
            statusView.frame = feedFrame
            updateShape()
        }
        layoutDockView()
    }

    /// Layers animate property changes by default, which would leave the picture
    /// trailing the window by a quarter second and cross-fade every video frame.
    private func withoutAnimation(_ changes: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        changes()
        CATransaction.commit()
    }

    // MARK: - Transition blur
    //
    // Masks the visible zoom/settle jank while a crop mode or camera switch takes
    // effect by blurring the live feed itself (rather than covering it with an
    // opaque overlay) — the blur radius ramps in, gently oscillates so there's
    // still visible "life" (real blurred motion) while tracking converges, then
    // ramps back to zero the instant `FaceTracker.awaitSettle` fires. A safety
    // timeout guards against Vision never quite converging (e.g. face out of frame).

    func beginTransitionBlur() {
        blurLock.lock()
        blurActive = true
        blurStartTime = CFAbsoluteTimeGetCurrent()
        blurExitTime = nil
        blurLock.unlock()
        blurSafetyTimer?.invalidate()

        faceTracker.awaitSettle { [weak self] in
            self?.beginBlurExit()
        }
        blurSafetyTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: false) { [weak self] _ in
            self?.beginBlurExit()
        }
    }

    private func beginBlurExit() {
        blurLock.lock()
        guard blurActive, blurExitTime == nil else {
            blurLock.unlock()
            return
        }
        blurExitStartRadius = lockedBlurRadius(at: CFAbsoluteTimeGetCurrent())
        blurExitTime = CFAbsoluteTimeGetCurrent()
        blurLock.unlock()

        blurSafetyTimer?.invalidate()
        blurSafetyTimer = nil
    }

    /// The blur radius at a given time: ramping in and oscillating while active,
    /// or ramping back down to zero once exiting. Callers must hold `blurLock`.
    private func lockedBlurRadius(at time: CFAbsoluteTime) -> CGFloat {
        guard blurActive else { return 0 }
        if let exitTime = blurExitTime {
            let t = min((time - exitTime) / blurExitDuration, 1)
            return blurExitStartRadius * CGFloat(1 - t)
        }
        let envelope = min((time - blurStartTime) / blurEnterDuration, 1)
        let oscillation = blurBaseRadius + blurOscillationAmplitude * CGFloat(sin(2 * .pi * (time - blurStartTime) / blurOscillationPeriod))
        return oscillation * CGFloat(envelope)
    }

    /// Samples the current radius and retires the blur once its exit ramp has
    /// finished. Called from the camera's background output queue once per frame.
    private func sampleBlurRadius(at time: CFAbsoluteTime) -> CGFloat {
        blurLock.lock()
        defer { blurLock.unlock() }
        let radius = lockedBlurRadius(at: time)
        if let exitTime = blurExitTime, time - exitTime >= blurExitDuration {
            blurActive = false
            blurExitTime = nil
        }
        return radius
    }

    private func layoutDockView() {
        // Centred in the tray when there is one, inset over the feed when not.
        let trayInset = (FaceWindow.trayHeight - MirrorDockView.size.height) / 2
        dockView.frame = NSRect(
            x: ((bounds.width - MirrorDockView.size.width) / 2).rounded(),
            y: cropMode == .eyes ? trayInset : 8,
            width: MirrorDockView.size.width,
            height: MirrorDockView.size.height
        )
    }

    // MARK: - Hover reveal

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { setHovering(true) }

    override func mouseExited(with event: NSEvent) {
        // The Mirror trails the cursor during a drag, so the pointer slips out of
        // it constantly; hover is re-checked when the drag ends.
        if !isDragging { setHovering(false) }
    }

    /// The Mirror is going away, so no exit event may ever arrive.
    func endHover() { setHovering(false) }

    private func setHovering(_ hovering: Bool) {
        guard hovering != isHovering else { return }
        isHovering = hovering
        NSAnimationContext.runAnimationGroup { context in
            context.duration = hovering ? 0.18 : 0.12
            dockView.animator().alphaValue = hovering ? 1 : 0
        }
        onHoverChange?(hovering)
    }

    // MARK: - Mirror controls

    func setCropMode(_ mode: CropMode) {
        guard mode != cropMode else { return }
        cropMode = mode
        faceTracker.mode = mode
        dockView.update(cropMode: mode, isTransparent: isTransparent)
        needsLayout = true
        onCropModeChange?(mode)
        onAppearanceChange?()
    }

    func setTransparent(_ transparent: Bool) {
        guard transparent != isTransparent else { return }
        isTransparent = transparent
        dockView.update(cropMode: cropMode, isTransparent: transparent)
        applyTransparency()
        onAppearanceChange?()
    }

    /// Transparency applies to the feed layers only, not the whole window, so the
    /// control bar always renders solid and stays usable while the Mirror itself
    /// is see-through. Messages keep a solid backdrop so they stay readable.
    private func applyTransparency() {
        let seeThrough = isTransparent && feedState == .running
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.25)
        displayLayer.opacity = seeThrough ? 0.35 : 1
        backdropLayer.opacity = seeThrough ? 0.2 : 1
        CATransaction.commit()
    }

    /// Square top corners, rounded bottom corners: reads as flush-mounted against
    /// the top edge of the screen (or the underside of the notch), not floating.
    private func updateShape() {
        shapeMask.frame = bounds
        shapeMask.path = outline(inset: 0, closed: true)
        edgeLayer.frame = bounds
        edgeLayer.path = outline(inset: 0.5, closed: false)
    }

    private func outline(inset: CGFloat, closed: Bool) -> CGPath {
        let rect = bounds.insetBy(dx: inset, dy: inset)
        let radius = max(min(bottomCornerRadius - inset, rect.width / 2, rect.height / 2), 0)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: rect.maxX, y: bounds.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + radius))
        path.addArc(
            center: CGPoint(x: rect.maxX - radius, y: rect.minY + radius),
            radius: radius, startAngle: 0, endAngle: -.pi / 2, clockwise: true
        )
        path.addLine(to: CGPoint(x: rect.minX + radius, y: rect.minY))
        path.addArc(
            center: CGPoint(x: rect.minX + radius, y: rect.minY + radius),
            radius: radius, startAngle: -.pi / 2, endAngle: .pi, clockwise: true
        )
        path.addLine(to: CGPoint(x: rect.minX, y: bounds.maxY))
        if closed { path.closeSubpath() }
        return path
    }

    // MARK: - Manual window dragging
    //
    // isMovableByWindowBackground on a borderless NSPanel hands the drag off to a
    // WindowServer-level loop that never surfaces a normal mouseUp/windowDidMove to
    // the app, so we can't reliably detect "drag ended" to snap the window. Instead
    // we drive the window's frame ourselves and snap directly from our own mouseUp.

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        dragOriginWindowX = window?.frame.origin.x ?? 0
        dragOriginMouseScreenX = NSEvent.mouseLocation.x
    }

    override func mouseDragged(with event: NSEvent) {
        let deltaX = NSEvent.mouseLocation.x - dragOriginMouseScreenX
        if !isDragging {
            // Without a threshold a plain click would undock the Mirror from the
            // notch and drop it straight back.
            guard abs(deltaX) >= dragThreshold else { return }
            isDragging = true
            NSCursor.closedHand.push()
            onDragStart?()
        }
        onDragMove?(dragOriginWindowX + deltaX)
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        isDragging = false
        NSCursor.pop()
        onDragEnd?()
        if let frame = window?.frame {
            setHovering(frame.contains(NSEvent.mouseLocation))
        }
    }

    /// Opens below the Mirror rather than at the pointer: the Mirror floats above
    /// menu level and would cover the menu's first items.
    override func rightMouseDown(with event: NSEvent) {
        menu?.popUp(positioning: nil, at: NSPoint(x: 0, y: -6), in: self)
    }

    func cameraController(_ controller: CameraController, didOutput sampleBuffer: CMSampleBuffer) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        faceTracker.process(pixelBuffer: pixelBuffer)
        let cropRect = faceTracker.currentCropRect

        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = ciImage.extent
        let pixelCrop = CGRect(
            x: cropRect.origin.x * extent.width,
            y: cropRect.origin.y * extent.height,
            width: cropRect.width * extent.width,
            height: cropRect.height * extent.height
        ).intersection(extent)
        guard !pixelCrop.isEmpty else { return }

        let radius = sampleBlurRadius(at: CFAbsoluteTimeGetCurrent())

        let outputImage: CIImage
        if radius > 0.5 {
            // Blur needs source pixels beyond the crop edge to avoid falloff at the
            // border, so crop a padded region first, blur that, then render just
            // the original crop rect out of it.
            let padding = radius * 3
            let paddedCrop = pixelCrop.insetBy(dx: -padding, dy: -padding).intersection(extent)
            outputImage = ciImage.cropped(to: paddedCrop).applyingGaussianBlur(sigma: radius)
        } else {
            outputImage = ciImage
        }

        guard let cgImage = ciContext.createCGImage(outputImage, from: pixelCrop) else { return }

        DispatchQueue.main.async { [weak self] in
            guard let self, self.feedState == .running else { return }
            self.withoutAnimation { self.displayLayer.contents = cgImage }
        }
    }
}
