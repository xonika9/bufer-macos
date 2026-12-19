import Foundation

public struct HotkeyDescriptor: Codable, Sendable, Equatable, Hashable {
    public static let commandKey: UInt32 = 0x0100
    public static let shiftKey: UInt32 = 0x0200
    public static let optionKey: UInt32 = 0x0800
    public static let controlKey: UInt32 = 0x1000
    public static let knownModifiersMask: UInt32 = commandKey | shiftKey | optionKey | controlKey
    public static let requiredModifiersMask: UInt32 = commandKey | controlKey | optionKey

    /// Carbon virtual key code for `V` (`kVK_ANSI_V`).
    public static let kVK_ANSI_V: UInt32 = 0x09

    public let keyCode: UInt32
    public let carbonModifiers: UInt32

    public static let `default` = HotkeyDescriptor(
        validatedKeyCode: kVK_ANSI_V,
        carbonModifiers: optionKey
    )

    public static func isValid(keyCode: UInt32, carbonModifiers: UInt32) -> Bool {
        _ = keyCode
        guard carbonModifiers & ~knownModifiersMask == 0 else {
            return false
        }
        return carbonModifiers & requiredModifiersMask != 0
    }

    public init?(keyCode: UInt32, carbonModifiers: UInt32) {
        guard Self.isValid(keyCode: keyCode, carbonModifiers: carbonModifiers) else {
            return nil
        }
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
    }

    private init(validatedKeyCode: UInt32, carbonModifiers: UInt32) {
        self.keyCode = validatedKeyCode
        self.carbonModifiers = carbonModifiers
    }

    private enum CodingKeys: String, CodingKey {
        case keyCode
        case carbonModifiers
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let keyCode = try container.decode(UInt32.self, forKey: .keyCode)
        let carbonModifiers = try container.decode(UInt32.self, forKey: .carbonModifiers)
        guard Self.isValid(keyCode: keyCode, carbonModifiers: carbonModifiers) else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: decoder.codingPath,
                    debugDescription: "Invalid hotkey modifiers"
                )
            )
        }
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
    }

    public var modifierSymbols: String {
        var symbols = ""
        if carbonModifiers & Self.commandKey != 0 {
            symbols += "⌘"
        }
        if carbonModifiers & Self.controlKey != 0 {
            symbols += "⌃"
        }
        if carbonModifiers & Self.optionKey != 0 {
            symbols += "⌥"
        }
        if carbonModifiers & Self.shiftKey != 0 {
            symbols += "⇧"
        }
        return symbols
    }

    public var keyDisplayName: String {
        if let name = Self.keyDisplayNames[keyCode] {
            return name
        }
        return "Key \(keyCode)"
    }

    /// Human-readable shortcut label such as `⌥V` or `⌘⇧V`.
    public var displayString: String {
        modifierSymbols + keyDisplayName
    }

    private static let keyDisplayNames: [UInt32: String] = [
        0x00: "A", 0x01: "S", 0x02: "D", 0x03: "F", 0x04: "H",
        0x05: "G", 0x06: "Z", 0x07: "X", 0x08: "C", 0x09: "V",
        0x0A: "§", 0x0B: "B", 0x0C: "Q", 0x0D: "W", 0x0E: "E", 0x0F: "R",
        0x10: "Y", 0x11: "T", 0x12: "1", 0x13: "2", 0x14: "3",
        0x15: "4", 0x16: "6", 0x17: "5", 0x18: "=", 0x19: "9",
        0x1A: "7", 0x1B: "-", 0x1C: "8", 0x1D: "0", 0x1E: "]",
        0x1F: "O", 0x20: "U", 0x21: "[", 0x22: "I", 0x23: "P",
        0x24: "↩", 0x25: "L", 0x26: "J", 0x27: "'", 0x28: "K",
        0x29: ";", 0x2A: "\\", 0x2B: ",", 0x2C: "/", 0x2D: "N",
        0x2E: "M", 0x2F: ".", 0x30: "⇥", 0x31: "Space", 0x32: "`",
        0x33: "⌫", 0x35: "⎋", 0x36: "⌘", 0x37: "⌘", 0x38: "⇧",
        0x39: "Caps Lock", 0x3A: "⌥", 0x3B: "⌃", 0x3C: "⇧", 0x3D: "⌥",
        0x3E: "⌃", 0x3F: "fn",
        // Keypad
        0x41: "Keypad .", 0x43: "Keypad *", 0x45: "Keypad +",
        0x47: "Keypad Clear", 0x4B: "Keypad /", 0x4C: "Keypad Enter",
        0x4E: "Keypad -", 0x51: "Keypad =",
        0x52: "Keypad 0", 0x53: "Keypad 1", 0x54: "Keypad 2",
        0x55: "Keypad 3", 0x56: "Keypad 4", 0x57: "Keypad 5",
        0x58: "Keypad 6", 0x59: "Keypad 7", 0x5B: "Keypad 8",
        0x5C: "Keypad 9",
        // Function keys F1-F20
        0x7A: "F1", 0x78: "F2", 0x63: "F3", 0x76: "F4",
        0x60: "F5", 0x61: "F6", 0x62: "F7", 0x64: "F8",
        0x65: "F9", 0x6D: "F10", 0x67: "F11", 0x6F: "F12",
        0x69: "F13", 0x6B: "F14", 0x71: "F15", 0x6A: "F16",
        0x40: "F17", 0x4F: "F18", 0x50: "F19", 0x5A: "F20",
        // Navigation and editing
        0x72: "Help", 0x73: "Home", 0x74: "Page Up", 0x75: "⌦",
        0x77: "End", 0x79: "Page Down",
        0x7B: "←", 0x7C: "→", 0x7D: "↓", 0x7E: "↑"
    ]
}
