import AppKit

/// The first thing a new user sees: what LookNice is and why it is about to ask
/// for the camera. Then, with the real Mirror already growing out of the top of
/// the screen, how to use it.
final class WelcomeWindow: NSObject, NSWindowDelegate {
    private enum Step {
        case intro, ready, denied
    }

    /// Asks macOS for the camera and reports back on the main queue.
    var requestCamera: ((@escaping (Bool) -> Void) -> Void)?
    /// Whether the camera has been allowed since, from System Settings.
    var isCameraAllowed: (() -> Bool)?
    /// Called once permission is settled, either way.
    var onFinished: (() -> Void)?

    private let window: NSWindow
    private let art = WelcomeArtView(frame: NSRect(x: 0, y: 0, width: WelcomeWindow.width, height: 190))
    private let content = NSStackView()
    private let button = NSButton(title: "", target: nil, action: nil)
    private let globalShortcut: GlobalShortcut
    private let recorder: ShortcutRecorder
    private var step = Step.intro
    private var activeObserver: NSObjectProtocol?

    private static let width: CGFloat = 460
    private static let textWidth: CGFloat = 380

    init(globalShortcut: GlobalShortcut) {
        self.globalShortcut = globalShortcut
        recorder = ShortcutRecorder(globalShortcut: globalShortcut)
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 480),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        super.init()

        window.title = "Welcome to LookNice"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.delegate = self

        content.orientation = .vertical
        content.alignment = .centerX
        content.spacing = 10

        button.target = self
        button.action = #selector(advance)
        button.bezelStyle = .rounded
        button.controlSize = .large
        button.keyEquivalent = "\r"

        let root = NSView(frame: .zero)
        for view in [art, content, button] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: Self.width),
            art.topAnchor.constraint(equalTo: root.topAnchor),
            art.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            art.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            art.heightAnchor.constraint(equalToConstant: 190),
            content.topAnchor.constraint(equalTo: art.bottomAnchor, constant: 28),
            content.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            content.widthAnchor.constraint(equalToConstant: Self.textWidth),
            button.topAnchor.constraint(equalTo: content.bottomAnchor, constant: 26),
            button.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 150),
            button.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -28)
        ])
        window.contentView = root
        go(to: .intro)

        // Coming back from System Settings with the camera switched on should
        // move things along without another click.
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, self.step == .denied, self.isCameraAllowed?() == true else { return }
            self.go(to: .ready)
            self.onFinished?()
        }
    }

    deinit {
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
    }

    func show() {
        if !window.isVisible { window.center() }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        art.play()
    }

    func windowWillClose(_ notification: Notification) { recorder.stopRecording() }
    func windowDidResignKey(_ notification: Notification) { recorder.stopRecording() }

    // MARK: - Steps

    @objc private func advance() {
        switch step {
        case .intro:
            // Apple's own prompt does the asking; this button only leads to it.
            button.isEnabled = false
            requestCamera?({ [weak self] granted in
                guard let self else { return }
                self.button.isEnabled = true
                self.go(to: granted ? .ready : .denied)
                self.onFinished?()
            })
        case .ready:
            window.close()
        case .denied:
            SystemSettings.openCameraPrivacy()
        }
    }

    private func go(to next: Step) {
        step = next
        let views: [NSView]
        switch next {
        case .intro:
            button.title = "Continue"
            views = [
                heading("Look at yourself.\nLook like you\u{2019}re listening."),
                body("LookNice puts a small mirror right under your webcam, so checking yourself on a call reads as eye contact."),
                body("Next, macOS will ask to use your camera. The picture stays on this Mac. It is never recorded or sent anywhere.")
            ]
        case .ready:
            button.title = "Start Looking Nice"
            recorder.refresh()
            views = [
                heading("There you are"),
                body("Your mirror is at the top of the screen."),
                tip("cursorarrow.motionlines", "Point at it to switch between full face, eyes only and transparent."),
                tip("arrow.left.and.right", "Drag it along the top edge to line it up with your camera."),
                tip("menubar.rectangle", "Everything else is under the eyes in your menu bar."),
                tip("keyboard", "Show or hide it from any app:", accessory: recorder)
            ]
        case .denied:
            button.title = "Open Settings"
            views = [
                heading("LookNice needs your camera"),
                body("Without it there is nothing to show. Turn LookNice on under Privacy & Security, Camera. macOS may ask you to reopen the app.")
            ]
        }

        content.arrangedSubviews.forEach { $0.removeFromSuperview() }
        views.forEach { content.addArrangedSubview($0) }
        if let title = views.first { content.setCustomSpacing(14, after: title) }
        if next == .ready { content.setCustomSpacing(20, after: views[1]) }

        // Resize from the top, so the picture stays put while the text changes.
        if let root = window.contentView {
            root.layoutSubtreeIfNeeded()
            var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: root.fittingSize))
            frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
            window.setFrame(frame, display: true)
        }
    }

    // MARK: - Pieces

    private func heading(_ text: String) -> NSTextField {
        let label = wrapping(text, width: Self.textWidth)
        label.font = .systemFont(ofSize: 24, weight: .bold)
        label.alignment = .center
        return label
    }

    private func body(_ text: String) -> NSTextField {
        let label = wrapping(text, width: Self.textWidth)
        label.font = .systemFont(ofSize: 13)
        label.textColor = .secondaryLabelColor
        label.alignment = .center
        return label
    }

    private func tip(_ symbol: String, _ text: String, accessory: NSView? = nil) -> NSView {
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 15, weight: .medium)
        icon.contentTintColor = .controlAccentColor
        icon.widthAnchor.constraint(equalToConstant: 26).isActive = true

        let textWidth = Self.textWidth - 38 - (accessory == nil ? 0 : 162)
        let label = wrapping(text, width: textWidth)
        label.font = .systemFont(ofSize: 13)
        label.widthAnchor.constraint(equalToConstant: textWidth).isActive = true

        let row = NSStackView(views: [icon, label] + (accessory.map { [$0] } ?? []))
        row.spacing = 12
        row.alignment = .centerY
        row.widthAnchor.constraint(equalToConstant: Self.textWidth).isActive = true
        return row
    }

    private func wrapping(_ text: String, width: CGFloat) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.preferredMaxLayoutWidth = width
        label.isSelectable = false
        return label
    }
}

enum SystemSettings {
    static func openCameraPrivacy() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") else { return }
        NSWorkspace.shared.open(url)
    }
}
