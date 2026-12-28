import AppKit

/// Shows the current shortcut; click it and press keys to change it. Escape
/// cancels, Delete clears.
final class ShortcutRecorder: NSControl {
    private let globalShortcut: GlobalShortcut
    private let label = NSTextField(labelWithString: "")
    private var isRecording = false { didSet { refresh() } }
    private var problem: String?

    init(globalShortcut: GlobalShortcut) {
        self.globalShortcut = globalShortcut
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.borderWidth = 1

        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 150),
            heightAnchor.constraint(equalToConstant: 28),
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        toolTip = "Click, then press the keys you want. Delete clears it."
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Show or hide the mirror shortcut")
        refresh()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func refresh() {
        let text: String
        if let problem {
            text = problem
        } else if isRecording {
            text = "Press keys"
        } else {
            text = globalShortcut.shortcut?.displayName ?? "None"
        }
        label.stringValue = text
        label.textColor = isRecording ? .secondaryLabelColor : .labelColor
        setAccessibilityValue(text)
        needsDisplay = true
    }

    /// Layer colours are fixed when set, so they are re-resolved here, which also
    /// runs when the system switches between light and dark.
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        layer?.borderColor = (isRecording ? NSColor.controlAccentColor : NSColor.separatorColor).cgColor
    }

    // MARK: - Recording

    override var acceptsFirstResponder: Bool { true }
    /// The welcome window drags by its background; this is not background.
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        startRecording()
    }

    override func accessibilityPerformPress() -> Bool {
        window?.makeFirstResponder(self)
        startRecording()
        return true
    }

    override func resignFirstResponder() -> Bool {
        stopRecording()
        return super.resignFirstResponder()
    }

    private func startRecording() {
        guard !isRecording else { return }
        problem = nil
        globalShortcut.suspend()
        isRecording = true
    }

    /// Also called by the owning window as it closes, so the shortcut can never
    /// be left switched off.
    func stopRecording() {
        guard isRecording else { return }
        problem = nil
        globalShortcut.resume()
        isRecording = false
    }

    /// Command combinations arrive here rather than in keyDown.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isRecording, event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
        record(event)
        return true
    }

    override func keyDown(with event: NSEvent) {
        if isRecording {
            record(event)
        } else if event.keyCode == 49 || event.keyCode == 36 { // Space, Return
            startRecording()
        } else {
            super.keyDown(with: event)
        }
    }

    private func record(_ event: NSEvent) {
        let candidate = Shortcut(keyCode: UInt32(event.keyCode), modifiers: event.modifierFlags)
        if candidate.modifiers.isEmpty {
            switch event.keyCode {
            case 53: // Escape
                stopRecording()
                return
            case 51, 117: // Delete, Forward Delete
                globalShortcut.set(nil)
                stopRecording()
                return
            default:
                break
            }
        }
        guard candidate.isUsable else {
            problem = "Add ⌘ or ⌃"
            refresh()
            return
        }
        guard globalShortcut.set(candidate) else {
            problem = "Already in use"
            globalShortcut.suspend()
            refresh()
            return
        }
        stopRecording()
    }
}

/// A small window holding the recorder, opened from the menu.
final class ShortcutWindow: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let recorder: ShortcutRecorder
    private let globalShortcut: GlobalShortcut

    init(globalShortcut: GlobalShortcut) {
        self.globalShortcut = globalShortcut
        recorder = ShortcutRecorder(globalShortcut: globalShortcut)
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 130),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        super.init()

        let title = NSTextField(labelWithString: "Show or hide the mirror:")
        let hint = NSTextField(labelWithString: "Works in any app. Press Delete to turn it off.")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        let reset = NSButton(title: "Use Default", target: self, action: #selector(useDefault))
        reset.controlSize = .small

        let row = NSStackView(views: [title, recorder])
        row.spacing = 10
        let footer = NSStackView(views: [hint, reset])
        footer.spacing = 10
        let stack = NSStackView(views: [row, footer])
        stack.orientation = .vertical
        stack.spacing = 16
        stack.edgeInsets = NSEdgeInsets(top: 22, left: 22, bottom: 20, right: 22)

        window.title = "Keyboard Shortcut"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = stack
        window.setContentSize(stack.fittingSize)
    }

    func show() {
        recorder.refresh()
        if !window.isVisible { window.center() }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) { recorder.stopRecording() }
    func windowDidResignKey(_ notification: Notification) { recorder.stopRecording() }

    @objc private func useDefault() {
        recorder.stopRecording()
        globalShortcut.set(.standard)
        recorder.refresh()
    }
}
