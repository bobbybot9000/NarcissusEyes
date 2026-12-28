import AppKit

final class FaceWindow: NSObject {
    private enum DockMode: String {
        case topEdge
        case belowNotch
    }

    private static let faceSize = NSSize(width: 140, height: 140)
    private static let eyesSize = NSSize(width: 200, height: 40)
    /// How far the eyes-only band extends on hover to make room for the controls.
    static let trayHeight: CGFloat = 38

    private let panel: NSPanel
    private let faceView: FaceView

    private static let centerXKey = "looknice.windowCenterX"
    private static let legacyOriginXKey = "looknice.windowOriginX"
    private static let dockModeKey = "looknice.dockMode"
    private static let displayIDKey = "looknice.windowDisplayID"
    private static let cropModeKey = "looknice.cropMode"
    private static let transparentKey = "looknice.transparent"

    private var preferredScreen: NSScreen?
    private var dragStartScreen: NSScreen?
    private var dragScreenID: CGDirectDisplayID?
    private var screenParamsObserver: NSObjectProtocol?
    private var pendingRedock: DispatchWorkItem?

    /// Called when a drag ends having landed on a different screen than it
    /// started on, so the owner can force the camera to match (built-in cam for
    /// the built-in display, external otherwise).
    var onUserRelocatedToScreen: ((NSScreen) -> Void)?

    // MARK: Motion state
    //
    // The panel's frame is only ever written by `applyFrame()`, from these five
    // values. The top edge is tracked rather than the origin so that height
    // changes always grow downward out of the screen edge or the notch.
    private var centerX = SpringAxis(0, damping: 24)
    private var top = SpringAxis(0, damping: 24)
    private var width = SpringAxis(FaceWindow.faceSize.width, damping: 28)
    private var height = SpringAxis(0, damping: 28)
    private var tray = SpringAxis(0, damping: 32)

    private var ticker: Timer?
    private var isDragging = false
    private var isHovering = false
    /// Where the drag wants the panel's left edge, and the width it was grabbed at.
    private var dragOriginX: CGFloat = 0
    private var dragGrabWidth: CGFloat = 0
    private var dockMode: DockMode = .topEdge

    private let tickInterval: TimeInterval = 1.0 / 60.0
    private let dragFollowFactor: CGFloat = 0.35
    /// How far the Mirror's top sits *behind* the notch's bottom edge while docked
    /// below it. The notch is a true hardware cutout with no visible pixels, so
    /// this overlap is invisible: it hides any seam from the notch's rounded
    /// corners not matching the Mirror's square top corners, without needing to
    /// know the notch's exact corner radius.
    private let notchOverlap: CGFloat = 5

    private var modeSize: NSSize {
        faceView.cropMode == .face ? Self.faceSize : Self.eyesSize
    }

    private var targetHeight: CGFloat { isMirrorVisible ? modeSize.height : 0 }

    private var targetTray: CGFloat {
        isMirrorVisible && isHovering && faceView.cropMode == .eyes ? Self.trayHeight : 0
    }

    init(cameraController: CameraController) {
        faceView = FaceView(frame: NSRect(origin: .zero, size: FaceWindow.faceSize))

        panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: FaceWindow.faceSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.allowsToolTipsWhenApplicationIsInactive = true
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = false
        panel.ignoresMouseEvents = false
        #if SCREENSHOTS
        // App Store screenshots only: Tools/screenshot_build.sh passes this flag.
        // The Xcode archive never does, so the shipped app stays uncapturable.
        panel.sharingType = .readOnly
        #else
        panel.sharingType = .none // excludes this window from screen capture / screen share
        #endif
        panel.contentView = faceView

        super.init()

        cameraController.frameReceiver = faceView
        faceView.onDragStart = { [weak self] in
            self?.beginDrag()
        }
        faceView.onDragMove = { [weak self] proposedX in
            self?.dragOriginX = proposedX
        }
        faceView.onDragEnd = { [weak self] in
            self?.endDrag()
        }

        // Restored before the change handlers are attached, so nothing animates
        // or gets saved back while launching.
        let defaults = UserDefaults.standard
        if defaults.string(forKey: Self.cropModeKey) == "eyes" { faceView.setCropMode(.eyes) }
        faceView.setTransparent(defaults.bool(forKey: Self.transparentKey))

        faceView.onCropModeChange = { [weak self] _ in
            self?.cropModeChanged()
        }
        faceView.onAppearanceChange = { [weak self] in
            self?.saveAppearance()
        }
        faceView.onHoverChange = { [weak self] hovering in
            self?.isHovering = hovering
            self?.updateTray()
        }
        positionAtTop(restoringSaved: true)

        // A resolution/scale/arrangement change on the *same* display never fires
        // DeviceCoordinator's preferred-screen change, so re-dock in place here or
        // the Mirror can be left stranded mid-screen. Debounced because display
        // reconfiguration fires this notification several times in a burst.
        screenParamsObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.scheduleRedock()
        }
    }

    deinit {
        if let screenParamsObserver {
            NotificationCenter.default.removeObserver(screenParamsObserver)
        }
        pendingRedock?.cancel()
    }

    private func scheduleRedock() {
        pendingRedock?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isDragging else { return }
            self.positionAtTop(restoringSaved: false)
        }
        pendingRedock = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    /// What was last asked for: false as soon as the Mirror starts retracting.
    private(set) var isMirrorVisible = false

    var cropMode: CropMode {
        get { faceView.cropMode }
        set { faceView.setCropMode(newValue) }
    }

    var isTransparent: Bool {
        get { faceView.isTransparent }
        set { faceView.setTransparent(newValue) }
    }

    /// The menu shown when the Mirror is right-clicked.
    var contextMenu: NSMenu? {
        get { faceView.menu }
        set { faceView.menu = newValue }
    }

    /// Grows out of the notch, or the top of the screen.
    func showWindow() {
        guard !isMirrorVisible else { return }
        isMirrorVisible = true
        height.aim(at: targetHeight)
        panel.orderFrontRegardless()
        animate()
    }

    /// Slips back up the same way; `finishAnimating()` then takes it off screen.
    func hideWindow() {
        guard isMirrorVisible else { return }
        isMirrorVisible = false
        faceView.endHover()
        height.aim(at: 0)
        tray.aim(at: 0)
        animate()
    }

    /// Forwards camera feed availability (denied/stalled/running) to the view so
    /// the Mirror explains itself instead of showing a black box.
    func setFeedState(_ state: CameraFeedState) {
        faceView.setFeedState(state)
    }

    func resetPosition() {
        let defaults = UserDefaults.standard
        for key in [Self.centerXKey, Self.legacyOriginXKey, Self.dockModeKey, Self.displayIDKey] {
            defaults.removeObject(forKey: key)
        }
        dockMode = .topEdge
        guard let screen = currentScreen() else { return }
        dock(near: screen.frame.midX, on: screen, animated: true)
    }

    /// Called by DeviceCoordinator when the preferred screen (built-in vs external
    /// display) changes. Re-docks the Mirror onto the new screen. This must force
    /// the relocation rather than going through `currentScreen()`: that helper
    /// intentionally favors the screen the panel is *already* on (so in-place
    /// operations like a crop-mode toggle don't get yanked onto a different
    /// display), but a device hot-swap is exactly the case where we *do* want to
    /// move: e.g. replugging a dock should bring the Mirror back to the external
    /// display, not leave it stranded on the laptop's notch.
    func setPreferredScreen(_ screen: NSScreen) {
        preferredScreen = screen
        dockMode = .topEdge
        positionAtTop(restoringSaved: false, on: screen)
    }

    /// Briefly blurs the Mirror's feed to mask the visible zoom/settle jank while a
    /// crop mode or camera switch takes effect.
    func beginTransitionBlur() {
        faceView.beginTransitionBlur()
    }

    // MARK: - Appearance

    /// The horizontal *center* is what stays put across a crop change, not the
    /// left edge: face and eyes are different widths, and the user anchored the
    /// middle of the Mirror under their webcam, not its corner.
    private func cropModeChanged() {
        faceView.beginTransitionBlur()
        guard let screen = currentScreen() else { return }
        dock(near: centerX.target, on: screen, animated: true)
    }

    private func updateTray() {
        tray.aim(at: targetTray)
        animate()
    }

    private func saveAppearance() {
        let defaults = UserDefaults.standard
        defaults.set(faceView.cropMode == .eyes ? "eyes" : "face", forKey: Self.cropModeKey)
        defaults.set(faceView.isTransparent, forKey: Self.transparentKey)
    }

    // MARK: - Initial / restored positioning

    private func positionAtTop(restoringSaved: Bool) {
        guard let screen = currentScreen() else { return }
        positionAtTop(restoringSaved: restoringSaved, on: screen)
    }

    private func positionAtTop(restoringSaved: Bool, on screen: NSScreen) {
        var center = screen.frame.midX
        // Saved coordinates are only meaningful on the display they were saved
        // for; restoring them onto a different display (changed arrangement,
        // missing monitor) would land the Mirror somewhere arbitrary.
        let defaults = UserDefaults.standard
        let savedDisplayID = defaults.object(forKey: Self.displayIDKey) as? UInt32
        if restoringSaved, let savedDisplayID, savedDisplayID == screen.displayIdentifier {
            if let saved = defaults.object(forKey: Self.centerXKey) as? CGFloat {
                center = saved
            } else if let origin = defaults.object(forKey: Self.legacyOriginXKey) as? CGFloat {
                // 1.5 and earlier saved the left edge, always of the face crop.
                center = origin + Self.faceSize.width / 2
            }
            if let savedMode = defaults.string(forKey: Self.dockModeKey).flatMap(DockMode.init) {
                dockMode = savedMode
            }
        }
        dock(near: center, on: screen, animated: false)
    }

    /// The screen the panel is actually docked on always wins for in-place
    /// operations (repositioning, mode toggles, drag/settle): a mode toggle must
    /// never silently re-target onto DeviceCoordinator's "preferred" external
    /// display out from under a deliberate notch dock. `preferredScreen` is only
    /// authoritative via the explicit `setPreferredScreen(_:)` re-dock call.
    private func currentScreen() -> NSScreen? {
        panel.screen ?? preferredScreen ?? NSScreen.main
    }

    // MARK: - Docking

    private struct Dock {
        let mode: DockMode
        let centerX: CGFloat
        let top: CGFloat
        let width: CGFloat
    }

    /// Resolves where the Mirror belongs near `center` and sends it there.
    private func dock(near center: CGFloat, on screen: NSScreen, animated: Bool) {
        settle(into: resolveDock(near: center, on: screen), animated: animated)
    }

    private func settle(into dock: Dock, animated: Bool) {
        dockMode = dock.mode
        if animated {
            centerX.aim(at: dock.centerX)
            top.aim(at: dock.top)
            width.aim(at: dock.width)
            height.aim(at: targetHeight)
            tray.aim(at: targetTray)
            animate()
        } else {
            centerX.snap(to: dock.centerX)
            top.snap(to: dock.top)
            width.snap(to: dock.width)
            height.snap(to: targetHeight)
            tray.snap(to: targetTray)
            finishAnimating()
        }
    }

    /// Decides whether the window should hug the plain top edge (sliding around the
    /// notch) or tuck directly beneath the notch, based on how close the proposed
    /// center is to the notch's horizontal span. Applies hysteresis so it doesn't
    /// flicker between modes right at the boundary.
    private func resolveDock(near center: CGFloat, on screen: NSScreen) -> Dock {
        if let notch = notchSpan(on: screen), let below = notchDock(on: screen) {
            let captureMargin: CGFloat = 40
            let hysteresis: CGFloat = dockMode == .belowNotch ? 24 : 0
            if abs(center - notch.midX) <= notch.width / 2 + captureMargin + hysteresis {
                return below
            }
        }
        return Dock(
            mode: .topEdge,
            centerX: topEdgeCenter(near: center, on: screen),
            top: screen.frame.maxY,
            width: modeSize.width
        )
    }

    /// The below-notch dock regardless of horizontal proximity. Its width is the
    /// notch's actual physical width on this Mac, so it reads as a native fit
    /// whatever the hardware. Nil if this screen has no notch to dock under.
    private func notchDock(on screen: NSScreen) -> Dock? {
        guard let notch = notchSpan(on: screen) else { return nil }
        return Dock(mode: .belowNotch, centerX: notch.midX, top: notch.minY + notchOverlap, width: notch.width)
    }

    /// The notch in screen coordinates: the gap macOS reports between the two
    /// usable strips either side of it.
    private func notchSpan(on screen: NSScreen) -> NSRect? {
        guard let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea else {
            return nil
        }
        return NSRect(x: left.maxX, y: left.minY, width: right.minX - left.maxX, height: left.height)
    }

    /// Clamps a center so the window sits at the very top of the screen while
    /// sliding left/right around any notch/camera-housing area.
    private func topEdgeCenter(near center: CGFloat, on screen: NSScreen) -> CGFloat {
        let half = modeSize.width / 2
        var result = clamp(center, halfWidth: half, to: screen)
        if let notch = notchSpan(on: screen), result + half > notch.minX, result - half < notch.maxX {
            result = result <= notch.midX ? notch.minX - half : notch.maxX + half
            result = clamp(result, halfWidth: half, to: screen)
        }
        return result
    }

    private func clamp(_ center: CGFloat, halfWidth: CGFloat, to screen: NSScreen) -> CGFloat {
        min(max(center, screen.frame.minX + halfWidth), screen.frame.maxX - halfWidth)
    }

    // MARK: - Dragging (sticky lag while the mouse moves)

    private func beginDrag() {
        isDragging = true
        dragOriginX = panel.frame.minX
        dragGrabWidth = panel.frame.width
        // The screen it is docked on, not the one under the pointer: a fast flick
        // can already be on the other display by the first drag event.
        dragStartScreen = currentScreen()
        dragScreenID = dragStartScreen?.displayIdentifier
        width.aim(at: modeSize.width)
        startTicker()
    }

    /// Follows the mouse freely, clamped only to the screen bounds. We deliberately
    /// don't steer around the notch here: staying flush against the top means the
    /// window just visually passes "behind" the cutout. Which dock it lands in is
    /// decided once, on release.
    private func stepDrag() {
        guard let screen = screenUnderMouse() ?? currentScreen() else { return }
        let wanted = clamp(dragOriginX + dragGrabWidth / 2, halfWidth: width.value / 2, to: screen)
        if screen.displayIdentifier != dragScreenID {
            // Crossing displays is a jump, not a journey: their top edges can be
            // at completely different heights.
            dragScreenID = screen.displayIdentifier
            centerX.snap(to: wanted)
            top.snap(to: screen.frame.maxY)
        } else {
            centerX.follow(wanted, factor: dragFollowFactor)
            top.follow(screen.frame.maxY, factor: dragFollowFactor)
        }
    }

    private func endDrag() {
        isDragging = false
        guard let screen = screenUnderMouse() ?? currentScreen() else { return }

        // Landing on a different screen than the drag started on is a deliberate
        // "move me here" gesture: force the camera to match, and if it's the
        // built-in display, force the notch dock outright regardless of exactly
        // where on the screen it was dropped, so the user doesn't have to
        // fine-tune the drop position for the anchor to take.
        // Compare display IDs, not object identity: AppKit doesn't guarantee
        // stable NSScreen instances across calls, and a false mismatch here
        // would silently force a camera switch on an ordinary drag.
        let landedOnNewScreen = dragStartScreen.map { $0.displayIdentifier != screen.displayIdentifier } ?? false
        if landedOnNewScreen {
            onUserRelocatedToScreen?(screen)
        }

        let dock: Dock
        if landedOnNewScreen, screen.isBuiltIn, let below = notchDock(on: screen) {
            dock = below
        } else {
            dock = resolveDock(near: centerX.value, on: screen)
        }
        settle(into: dock, animated: true)

        let defaults = UserDefaults.standard
        defaults.set(dock.centerX, forKey: Self.centerXKey)
        defaults.set(dock.mode.rawValue, forKey: Self.dockModeKey)
        if let displayID = screen.displayIdentifier {
            defaults.set(displayID, forKey: Self.displayIDKey)
        }
    }

    /// While dragging near a screen edge, panel.screen can lag; find the screen
    /// under the current mouse location so multi-monitor drags snap correctly.
    private func screenUnderMouse() -> NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(mouseLocation) }
    }

    // MARK: - Motion

    private func animate() {
        // A drag in progress already has the ticker running.
        guard !isDragging else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            centerX.snap(to: centerX.target)
            top.snap(to: top.target)
            width.snap(to: width.target)
            height.snap(to: height.target)
            tray.snap(to: tray.target)
            finishAnimating()
        } else {
            startTicker()
        }
    }

    private func startTicker() {
        guard ticker == nil else { return }
        let timer = Timer(timeInterval: tickInterval, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            self.tick()
        }
        // .common so it keeps running while a menu is open or a button is held.
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func tick() {
        let dt = CGFloat(tickInterval)
        if isDragging {
            stepDrag()
        } else {
            centerX.step(dt)
            top.step(dt)
        }
        width.step(dt)
        height.step(dt)
        tray.step(dt)

        let settled = centerX.isSettled && top.isSettled && width.isSettled
            && height.isSettled && tray.isSettled
        if settled, !isDragging {
            centerX.snap(to: centerX.target)
            top.snap(to: top.target)
            width.snap(to: width.target)
            height.snap(to: height.target)
            tray.snap(to: tray.target)
            finishAnimating()
        } else {
            applyFrame()
        }
    }

    private func finishAnimating() {
        ticker?.invalidate()
        ticker = nil
        applyFrame()
        if !isMirrorVisible { panel.orderOut(nil) }
        // The shadow is cached from the content's shape, which has just changed.
        panel.invalidateShadow()
    }

    private func applyFrame() {
        let trayHeight = max(tray.value, 0)
        let totalHeight = max(height.value, 1) + trayHeight
        faceView.trayHeight = trayHeight
        panel.setFrame(
            NSRect(
                x: centerX.value - width.value / 2,
                y: top.value - totalHeight,
                width: width.value,
                height: totalHeight
            ),
            display: true
        )
    }
}
