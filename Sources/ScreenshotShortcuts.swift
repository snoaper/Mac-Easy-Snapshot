import AppKit
import Carbon

enum ScreenshotAction: UInt32, CaseIterable {
    case screen = 1, selection, toolbar, screenClipboard, selectionClipboard

    var title: String {
        switch self {
        case .screen: return "Entire Screen"
        case .selection: return "Area / Window"
        case .toolbar: return "Screenshot Toolbar"
        case .screenClipboard: return "Entire Screen to Clipboard"
        case .selectionClipboard: return "Area / Window to Clipboard"
        }
    }

    var native: ScreenshotKey {
        let key: UInt32
        switch self {
        case .screen, .screenClipboard: key = UInt32(kVK_ANSI_3)
        case .selection, .selectionClipboard: key = UInt32(kVK_ANSI_4)
        case .toolbar: key = UInt32(kVK_ANSI_5)
        }
        let clipboard = self == .screenClipboard || self == .selectionClipboard
        return ScreenshotKey(code: key, modifiers: UInt32(cmdKey | shiftKey) | (clipboard ? UInt32(controlKey) : 0),
                             label: self == .toolbar ? "5" : (self == .screen || self == .screenClipboard ? "3" : "4"))
    }
}

struct ScreenshotKey: Codable, Equatable {
    let code: UInt32
    let modifiers: UInt32
    let label: String

    func matches(_ other: Self) -> Bool { code == other.code && modifiers == other.modifiers }

    var display: String {
        (modifiers & UInt32(controlKey) != 0 ? "⌃" : "") +
        (modifiers & UInt32(optionKey) != 0 ? "⌥" : "") +
        (modifiers & UInt32(shiftKey) != 0 ? "⇧" : "") +
        (modifiers & UInt32(cmdKey) != 0 ? "⌘" : "") + label
    }

    init(code: UInt32, modifiers: UInt32, label: String) {
        self.code = code
        self.modifiers = modifiers
        self.label = label
    }

    init?(event: NSEvent) {
        let flags = event.modifierFlags
        var modifiers: UInt32 = 0
        if flags.contains(.command) { modifiers |= UInt32(cmdKey) }
        if flags.contains(.option) { modifiers |= UInt32(optionKey) }
        if flags.contains(.control) { modifiers |= UInt32(controlKey) }
        if flags.contains(.shift) { modifiers |= UInt32(shiftKey) }
        // Avoid swallowing ordinary typing, including Shift-only letters.
        guard modifiers & UInt32(cmdKey | optionKey | controlKey) != 0 else { return nil }
        let code = UInt32(event.keyCode)
        let names: [UInt32: String] = [
            UInt32(kVK_Space): "Space", UInt32(kVK_Return): "Return", UInt32(kVK_Tab): "Tab",
            UInt32(kVK_Delete): "Delete", UInt32(kVK_ForwardDelete): "⌦",
            UInt32(kVK_LeftArrow): "←", UInt32(kVK_RightArrow): "→",
            UInt32(kVK_UpArrow): "↑", UInt32(kVK_DownArrow): "↓",
            UInt32(kVK_F1): "F1", UInt32(kVK_F2): "F2", UInt32(kVK_F3): "F3", UInt32(kVK_F4): "F4",
            UInt32(kVK_F5): "F5", UInt32(kVK_F6): "F6", UInt32(kVK_F7): "F7", UInt32(kVK_F8): "F8",
            UInt32(kVK_F9): "F9", UInt32(kVK_F10): "F10", UInt32(kVK_F11): "F11", UInt32(kVK_F12): "F12"
        ]
        guard code != UInt32(kVK_Escape) else { return nil }
        let label = names[code] ?? event.charactersIgnoringModifiers?.uppercased() ?? ""
        guard !label.isEmpty, label.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return nil }
        self.init(code: code, modifiers: modifiers, label: label)
    }

    var eventFlags: CGEventFlags {
        var flags: CGEventFlags = []
        if modifiers & UInt32(cmdKey) != 0 { flags.insert(.maskCommand) }
        if modifiers & UInt32(shiftKey) != 0 { flags.insert(.maskShift) }
        if modifiers & UInt32(optionKey) != 0 { flags.insert(.maskAlternate) }
        if modifiers & UInt32(controlKey) != 0 { flags.insert(.maskControl) }
        return flags
    }
}

/// Only custom aliases are registered. Native macOS shortcuts remain owned by
/// macOS, including Space to select a window and its normal file/clipboard behavior.
final class ScreenshotShortcuts {
    private let defaults: UserDefaults
    private let storage = "ScreenshotShortcutAliases"
    private var aliases: [ScreenshotAction: ScreenshotKey] = [:]
    private var registered: [ScreenshotAction: EventHotKeyRef] = [:]
    private var handler: EventHandlerRef?
    var onError: ((String) -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: storage),
           let saved = try? JSONDecoder().decode([UInt32: ScreenshotKey].self, from: data) {
            for (id, key) in saved {
                if let action = ScreenshotAction(rawValue: id) { aliases[action] = key }
            }
        }
    }

    func key(for action: ScreenshotAction) -> ScreenshotKey { aliases[action] ?? action.native }

    func start() {
        guard handler == nil else { return }
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           numericCast(MemoryLayout<EventHotKeyID>.size), nil, &id)
            guard result == noErr, id.signature == 0x4D45534E,
                  let action = ScreenshotAction(rawValue: id.id) else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<ScreenshotShortcuts>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async { owner.invoke(action) }
            return noErr
        }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { onError?("Could not enable custom screenshot shortcuts."); return }
        resume()
    }

    func suspend() {
        for ref in registered.values { UnregisterEventHotKey(ref) }
        registered.removeAll()
    }

    func resume() {
        for (action, key) in aliases where registered[action] == nil {
            if !register(action, key) { onError?("Shortcut \(key.display) is unavailable.") }
        }
    }

    func stop() {
        suspend()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }

    static func conflict(_ key: ScreenshotKey, action: ScreenshotAction,
                         aliases: [ScreenshotAction: ScreenshotKey]) -> Bool {
        ScreenshotAction.allCases.contains {
            $0 != action && (key.matches($0.native) || aliases[$0].map { key.matches($0) } == true)
        }
    }

    private func register(_ action: ScreenshotAction, _ key: ScreenshotKey) -> Bool {
        guard handler != nil else { return false }
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: 0x4D45534E, id: action.rawValue)
        let status = RegisterEventHotKey(key.code, key.modifiers, id, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return false }
        registered[action] = ref
        return true
    }

    private func save() {
        let saved = Dictionary(uniqueKeysWithValues: aliases.map { ($0.key.rawValue, $0.value) })
        defaults.set(try? JSONEncoder().encode(saved), forKey: storage)
    }

    /// On failure leave the old preference and registration intact.
    func set(_ key: ScreenshotKey, for action: ScreenshotAction) -> String? {
        if Self.conflict(key, action: action, aliases: aliases) {
            return "That shortcut is already assigned to another screenshot action."
        }
        if let previous = registered.removeValue(forKey: action) { UnregisterEventHotKey(previous) }
        if key.matches(action.native) {
            aliases.removeValue(forKey: action)
        } else {
            guard register(action, key) else {
                if let old = aliases[action] { _ = register(action, old) }
                return "That shortcut is unavailable. Choose a different key combination."
            }
            aliases[action] = key
        }
        save()
        return nil
    }

    func reset() {
        suspend()
        aliases.removeAll()
        defaults.removeObject(forKey: storage)
    }

    private func invoke(_ action: ScreenshotAction) {
        guard registered[action] != nil else { return }
        guard CGPreflightPostEventAccess() else {
            onError?("Allow Accessibility access to use custom screenshot shortcuts.")
            return
        }
        let key = action.native
        // Send the native screenshot keystroke, not a screen recording request.
        // The normal macOS capture process still writes to the shelf directory.
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key.code), keyDown: down)
            event?.flags = key.eventFlags
            event?.post(tap: .cghidEventTap)
        }
    }
}
