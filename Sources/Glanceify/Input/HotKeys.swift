import AppKit
import Carbon.HIToolbox

/// Global keyboard shortcuts through Carbon hot keys: they need no Accessibility or Input
/// Monitoring permission.
final class HotKeyCenter {
    static let shared = HotKeyCenter()

    private var handlers: [UInt32: () -> Void] = [:]
    private var references: [UInt32: EventHotKeyRef] = [:]
    private var installed = false
    /// Shortcuts that could not be registered (taken by another app or not understood).
    private(set) var failures: [String] = []

    private static let keyCodes: [String: Int] = [
        "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F,
        "g": kVK_ANSI_G, "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L,
        "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O, "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R,
        "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X,
        "y": kVK_ANSI_Y, "z": kVK_ANSI_Z,
        "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4,
        "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
        "space": kVK_Space, "espacio": kVK_Space, "return": kVK_Return, "enter": kVK_Return,
        "f1": kVK_F1, "f2": kVK_F2, "f3": kVK_F3, "f4": kVK_F4, "f5": kVK_F5, "f6": kVK_F6,
        "f7": kVK_F7, "f8": kVK_F8, "f9": kVK_F9, "f10": kVK_F10, "f11": kVK_F11, "f12": kVK_F12,
    ]

    /// Parses "ctrl+alt+space" into a key code and Carbon modifier mask.
    static func parse(_ text: String) -> (keyCode: UInt32, modifiers: UInt32)? {
        var modifiers: UInt32 = 0
        var keyCode: Int?
        for part in text.lowercased().split(separator: "+").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            switch part {
            case "cmd", "command", "⌘": modifiers |= UInt32(cmdKey)
            case "ctrl", "control", "⌃": modifiers |= UInt32(controlKey)
            case "alt", "opt", "option", "⌥": modifiers |= UInt32(optionKey)
            case "shift", "⇧": modifiers |= UInt32(shiftKey)
            default:
                guard keyCode == nil, let code = keyCodes[part] else { return nil }
                keyCode = code
            }
        }
        // A shortcut without Cmd or Ctrl would swallow ordinary typing.
        guard let keyCode, modifiers & UInt32(cmdKey | controlKey) != 0 else { return nil }
        return (UInt32(keyCode), modifiers)
    }

    /// Human form for menus: "⌃⌥Space" ("⌃⌥Espacio" in Spanish).
    static func describe(_ text: String) -> String {
        guard parse(text) != nil else { return "" }
        var result = ""
        var key = ""
        for part in text.lowercased().split(separator: "+").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            switch part {
            case "ctrl", "control", "⌃": result += "⌃"
            case "alt", "opt", "option", "⌥": result += "⌥"
            case "shift", "⇧": result += "⇧"
            case "cmd", "command", "⌘": result += "⌘"
            case "space", "espacio": key = loc("Space", "Espacio")
            default: key = part.uppercased()
            }
        }
        return result + key
    }

    private func installHandler() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetEventDispatcherTarget(), { _, event, _ -> OSStatus in
            var identifier = EventHotKeyID()
            let status = GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                MemoryLayout<EventHotKeyID>.size, nil, &identifier
            )
            guard status == noErr else { return status }
            let id = identifier.id
            DispatchQueue.main.async {
                MainActor.assumeIsolated { HotKeyCenter.shared.handlers[id]?() }
            }
            return noErr
        }, 1, &spec, nil, nil)
    }

    /// Replaces every registered shortcut. `bindings`: shortcut text -> action.
    func register(_ bindings: [(shortcut: String, action: () -> Void)]) {
        installHandler()
        for reference in references.values { UnregisterEventHotKey(reference) }
        references = [:]
        handlers = [:]
        failures = []
        var nextID: UInt32 = 1
        for binding in bindings where !binding.shortcut.isEmpty {
            guard let parsed = Self.parse(binding.shortcut) else {
                failures.append(binding.shortcut)
                continue
            }
            var reference: EventHotKeyRef?
            let identifier = EventHotKeyID(signature: OSType(0x4442_434C), id: nextID) // 'GFYL'
            let status = RegisterEventHotKey(parsed.keyCode, parsed.modifiers, identifier, GetEventDispatcherTarget(), 0, &reference)
            if status == noErr, let reference {
                references[nextID] = reference
                handlers[nextID] = binding.action
            } else {
                failures.append(binding.shortcut)
            }
            nextID += 1
        }
        if !failures.isEmpty { Diagnostics.log("hotkeys failed count=\(failures.count)") }
    }
}
