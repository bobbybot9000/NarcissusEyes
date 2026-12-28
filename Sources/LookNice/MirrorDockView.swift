import AppKit

/// The hover-revealed control bar: a Face / Eyes segmented pair, a divider,
/// then a Transparent toggle. The active choices are filled in, so the bar
/// always says what state the Mirror is in as well as how to change it.
final class MirrorDockView: NSView {
    static let size = NSSize(width: 101, height: 30)

    var onFaceTapped: (() -> Void)?
    var onEyesTapped: (() -> Void)?
    var onTransparentTapped: (() -> Void)?

    private let faceButton = DockButton(symbols: ["person.crop.square"], label: "Full face")
    private let eyesButton = DockButton(symbols: ["eyes", "eye"], label: "Eyes only")
    private let transparentButton = DockButton(symbols: ["circle.lefthalf.filled"], label: "Transparent")
    private let divider = NSView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.08, alpha: 0.82).cgColor
        layer?.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor
        layer?.borderWidth = 0.5
        layer?.cornerRadius = frameRect.height / 2
        layer?.cornerCurve = .continuous
        alphaValue = 0

        divider.wantsLayer = true
        divider.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.18).cgColor

        for (button, action) in [
            (faceButton, #selector(faceTapped)),
            (eyesButton, #selector(eyesTapped)),
            (transparentButton, #selector(transparentTapped))
        ] {
            button.target = self
            button.action = action
            addSubview(button)
        }
        addSubview(divider)

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Mirror controls")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        let side = DockButton.side
        let y = (bounds.height - side) / 2
        faceButton.frame = NSRect(x: 3, y: y, width: side, height: side)
        eyesButton.frame = NSRect(x: faceButton.frame.maxX + 3, y: y, width: side, height: side)
        divider.frame = NSRect(x: eyesButton.frame.maxX + 6, y: (bounds.height - 14) / 2, width: 1, height: 14)
        transparentButton.frame = NSRect(x: bounds.width - side - 3, y: y, width: side, height: side)
    }

    /// While faded out, don't intercept clicks meant for dragging the Mirror.
    override func hitTest(_ point: NSPoint) -> NSView? {
        alphaValue < 0.05 ? nil : super.hitTest(point)
    }

    func update(cropMode: CropMode, isTransparent: Bool) {
        faceButton.isOn = cropMode == .face
        eyesButton.isOn = cropMode == .eyes
        transparentButton.isOn = isTransparent
    }

    @objc private func faceTapped() { onFaceTapped?() }
    @objc private func eyesTapped() { onEyesTapped?() }
    @objc private func transparentTapped() { onTransparentTapped?() }
}

/// A round icon button with distinct resting, hover, pressed and selected looks.
private final class DockButton: NSButton {
    static let side: CGFloat = 24

    var isOn = false {
        didSet {
            setAccessibilityValue(isOn)
            refresh()
        }
    }

    private var isHovering = false { didSet { refresh() } }
    private var hoverArea: NSTrackingArea?

    init(symbols: [String], label: String) {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        image = symbols.lazy
            .compactMap { NSImage(systemSymbolName: $0, accessibilityDescription: label) }
            .first?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        imagePosition = .imageOnly
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .none
        toolTip = label
        wantsLayer = true
        layer?.cornerRadius = Self.side / 2

        setAccessibilityLabel(label)
        setAccessibilityRole(.checkBox)
        setAccessibilityValue(false)
        refresh()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// LookNice is never the active app during a call, so the first click has to count.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    override func highlight(_ flag: Bool) {
        super.highlight(flag)
        layer?.opacity = flag ? 0.65 : 1
    }

    private func refresh() {
        let fill: NSColor
        if isOn {
            fill = .white
        } else {
            fill = .white.withAlphaComponent(isHovering ? 0.18 : 0)
        }
        layer?.backgroundColor = fill.cgColor
        contentTintColor = isOn ? .black : .white.withAlphaComponent(isHovering ? 1 : 0.82)
    }
}
