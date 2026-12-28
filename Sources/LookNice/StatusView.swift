import AppKit

/// What the Mirror shows when there is no picture: what happened, and the one
/// thing to do about it. Stacks vertically in the full-face Mirror and collapses
/// to a single row in the slim eyes-only band.
final class StatusView: NSView {
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let spinner = NSProgressIndicator()
    private let button = StatusButton()
    private let stack = NSStackView()

    private var hasDetail = false
    private var hasAction = false
    private var isStarting = false

    /// Below this height only the title and the action fit.
    private static let compactHeight: CGFloat = 100

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        icon.contentTintColor = .white.withAlphaComponent(0.7)
        icon.symbolConfiguration = .init(pointSize: 20, weight: .regular)

        title.font = .systemFont(ofSize: 12, weight: .semibold)
        title.textColor = .white
        title.alignment = .center
        title.lineBreakMode = .byTruncatingTail

        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .white.withAlphaComponent(0.7)
        detail.alignment = .center
        detail.preferredMaxLayoutWidth = 116

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.appearance = NSAppearance(named: .darkAqua)

        button.target = self
        button.action = #selector(openCameraSettings)

        stack.setViews([spinner, icon, title, detail, button], in: .center)
        stack.alignment = .centerX
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        isHidden = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(_ state: CameraFeedState) {
        isHidden = state == .running
        isStarting = state == .starting
        hasAction = state == .accessDenied
        hasDetail = state == .stalled

        switch state {
        case .running:
            break
        case .starting:
            title.stringValue = "Starting camera"
        case .accessDenied:
            setIcon("video.slash")
            title.stringValue = "Camera is off"
            button.setLabel("Open Settings")
        case .stalled:
            setIcon("video.slash")
            title.stringValue = "No picture"
            detail.stringValue = "Check that your camera is connected."
        }

        isStarting ? spinner.startAnimation(nil) : spinner.stopAnimation(nil)
        arrange()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        arrange()
    }

    private func arrange() {
        let compact = bounds.height < Self.compactHeight
        stack.orientation = compact ? .horizontal : .vertical
        stack.alignment = compact ? .centerY : .centerX
        stack.spacing = compact ? 8 : 5
        spinner.isHidden = !isStarting
        icon.isHidden = isStarting || (compact && hasAction)
        detail.isHidden = compact || !hasDetail
        button.isHidden = !hasAction
    }

    /// Only the button takes clicks; everywhere else still drags the Mirror.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === button ? hit : nil
    }

    private func setIcon(_ symbol: String) {
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    }

    @objc private func openCameraSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") else { return }
        NSWorkspace.shared.open(url)
    }
}

/// White capsule, black label: the only call to action the Mirror ever shows.
private final class StatusButton: NSButton {
    init() {
        super.init(frame: .zero)
        isBordered = false
        focusRingType = .none
        wantsLayer = true
        layer?.backgroundColor = NSColor.white.cgColor
        layer?.cornerRadius = 11
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setLabel(_ text: String) {
        attributedTitle = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.black
        ])
        invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: ceil(attributedTitle.size().width) + 20, height: 22)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
