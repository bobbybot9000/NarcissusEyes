import AppKit
import Carbon.HIToolbox

/// A key plus modifiers. Stored by key code, which is a position on the keyboard,
/// and named using whatever layout is active when it is displayed.
struct Shortcut: Equatable {
    let keyCode: UInt32
    let modifiers: NSEvent.ModifierFlags

    static let standard = Shortcut(keyCode: UInt32(kVK_ANSI_M), modifiers: [.control, .command])

    private static let relevant: NSEvent.ModifierFlags = [.control, .option, .shift, .command]

    init(keyCode: UInt32, modifiers: NSEvent.ModifierFlags) {
        self.keyCode = keyCode
        self.modifiers = modifiers.intersection(Self.relevant)
    }

    /// Command or Control is required: anything less would swallow ordinary typing
    /// in every app, and macOS 15 refuses Option-only shortcuts outright.
    var isUsable: Bool {
        !modifiers.isDisjoint(with: [.command, .control]) && !keyName.isEmpty
    }

    var carbonModifiers: UInt32 {
        var result = 0
        if modifiers.contains(.control) { result |= controlKey }
        if modifiers.contains(.option) { result |= optionKey }
        if modifiers.contains(.shift) { result |= shiftKey }
        if modifiers.contains(.command) { result |= cmdKey }
        return UInt32(result)
    }

    /// In the order Apple writes them, e.g. "⌃⌘M".
    var displayName: String {
        var result = ""
        if modifiers.contains(.control) { result += "⌃" }
        if modifiers.contains(.option) { result += "⌥" }
        if modifiers.contains(.shift) { result += "⇧" }
        if modifiers.contains(.command) { result += "⌘" }
        return result + keyName.uppercased()
    }

    /// The unmodified character for this key, or empty for keys with no printable
    /// name (arrows, function keys), which the recorder does not accept.
    var keyName: String {
        if keyCode == UInt32(kVK_Space) { return "Space" }
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return ""
        }
        let layout = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        var deadKeys: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = layout.withUnsafeBytes { bytes -> OSStatus in
            guard let table = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return -1 }
            return UCKeyTranslate(
                table, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeys, characters.count, &length, &characters
            )
        }
        guard status == noErr, length > 0 else { return "" }
        return String(utf16CodeUnits: characters, count: length)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
    }
}

/// Registers one system-wide shortcut. Uses the Carbon hot key API because it is
/// the only one that works inside the sandbox without asking for Accessibility or
/// Input Monitoring permission: macOS tells us about this one key and no others.
final class GlobalShortcut {
    var onPress: (() -> Void)?
    /// Fired after the shortcut is changed or cleared.
    var onChange: (() -> Void)?

    /// Nil when the user has cleared it.
    private(set) var shortcut: Shortcut?

    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?

    private static let keyCodeKey = "looknice.shortcutKeyCode"
    private static let modifiersKey = "looknice.shortcutModifiers"
    private static let clearedKeyCode = -1

    init() {
        let defaults = UserDefaults.standard
        if let code = defaults.object(forKey: Self.keyCodeKey) as? Int {
            if code >= 0 {
                let raw = defaults.object(forKey: Self.modifiersKey) as? Int ?? 0
                shortcut = Shortcut(keyCode: UInt32(code), modifiers: .init(rawValue: UInt(raw)))
            }
        } else {
            shortcut = .standard
        }
        installHandler()
        resume()
    }

    deinit {
        suspend()
        if let handler { RemoveEventHandler(handler) }
    }

    /// Switches to a new shortcut, or to none. Returns false, leaving the old one
    /// in place, if macOS will not hand it over.
    @discardableResult
    func set(_ new: Shortcut?) -> Bool {
        let old = shortcut
        suspend()
        shortcut = new
        guard resume() else {
            shortcut = old
            resume()
            return false
        }
        let defaults = UserDefaults.standard
        defaults.set(new.map { Int($0.keyCode) } ?? Self.clearedKeyCode, forKey: Self.keyCodeKey)
        defaults.set(new.map { Int($0.modifiers.rawValue) } ?? 0, forKey: Self.modifiersKey)
        onChange?()
        return true
    }

    /// Lets go of the key while a new one is being recorded, so that pressing the
    /// current shortcut records it rather than toggling the Mirror.
    func suspend() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
    }

    @discardableResult
    func resume() -> Bool {
        guard hotKey == nil, let shortcut else { return true }
        let id = EventHotKeyID(signature: 0x4C4B4E43 /* LKNC */, id: 1)
        let status = RegisterEventHotKey(
            shortcut.keyCode, shortcut.carbonModifiers, id, GetApplicationEventTarget(), 0, &hotKey
        )
        return status == noErr
    }

    private func installHandler() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            guard let context else { return noErr }
            Unmanaged<GlobalShortcut>.fromOpaque(context).takeUnretainedValue().onPress?()
            return noErr
        }, 1, &spec, context, &handler)
    }
}
