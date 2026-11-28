import AppKit

/// The switch hotkey, stored in the core's format: low byte = key code (0xFE = modifiers only),
/// 0x100 ⌃, 0x200 ⌥, 0x400 ⌘, 0x800 ⇧, 0x8000 = beep on switch.
struct Hotkey: Equatable {
    static let defaultValue = 0x7A000206   // ⌥Z
    static let noKey = 0xFE

    var raw: Int

    var keyCode: Int {
        get { raw & 0xFF }
        set { raw = (raw & ~0xFF) | (newValue & 0xFF) }
    }
    var control: Bool {
        get { raw & 0x100 != 0 }
        set { raw = newValue ? raw | 0x100 : raw & ~0x100 }
    }
    var option: Bool {
        get { raw & 0x200 != 0 }
        set { raw = newValue ? raw | 0x200 : raw & ~0x200 }
    }
    var command: Bool {
        get { raw & 0x400 != 0 }
        set { raw = newValue ? raw | 0x400 : raw & ~0x400 }
    }
    var shift: Bool {
        get { raw & 0x800 != 0 }
        set { raw = newValue ? raw | 0x800 : raw & ~0x800 }
    }
    var hasModifiers: Bool { (raw & 0xF00) != 0 }
    var beep: Bool {
        get { raw & 0x8000 != 0 }
        set { raw = newValue ? raw | 0x8000 : raw & ~0x8000 }
    }

    /// Only ` (50) and F1–F20 can be used as a standalone switch key without ⌃/⌥/⌘/⇧.
    static func allowsSingleKey(_ code: Int) -> Bool {
        switch code {
        case 50, 122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90:
            return true
        default:
            return false
        }
    }

    static func isValidSwitchHotkey(_ raw: Int) -> Bool {
        guard raw != 0 else { return false }
        let h = Hotkey(raw: raw)
        return h.hasModifiers || (h.keyCode != noKey && allowsSingleKey(h.keyCode))
    }

    init(raw: Int) { self.raw = raw }

    /// Same key and modifiers: the beep bit and the default's legacy high bits (0x7A000206) don't count.
    static func sameKeys(_ a: Int, _ b: Int) -> Bool { (a & 0xFFF) == (b & 0xFFF) }

    init(keyCode: Int, modifiers: NSEvent.ModifierFlags, beep: Bool) {
        var r = keyCode & 0xFF
        if modifiers.contains(.control) { r |= 0x100 }
        if modifiers.contains(.option) { r |= 0x200 }
        if modifiers.contains(.command) { r |= 0x400 }
        if modifiers.contains(.shift) { r |= 0x800 }
        if beep { r |= 0x8000 }
        raw = r
    }

    var display: String {
        var s = ""
        if control { s += "⌃" }
        if option { s += "⌥" }
        if shift { s += "⇧" }
        if command { s += "⌘" }
        if keyCode != Hotkey.noKey { s += Hotkey.keyName(keyCode) }
        return s.isEmpty ? "—" : s
    }

    private static let keyNames: [Int: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 11: "B", 12: "Q", 13: "W",
        14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9",
        26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 36: "↩", 37: "L",
        38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 48: "⇥", 49: "Space",
        50: "`", 51: "⌫", 53: "⎋",
        65: "Num .", 67: "Num *", 69: "Num +", 71: "Clear", 75: "Num /", 76: "⌤", 78: "Num -", 81: "Num =",
        82: "Num 0", 83: "Num 1", 84: "Num 2", 85: "Num 3", 86: "Num 4", 87: "Num 5", 88: "Num 6", 89: "Num 7",
        91: "Num 8", 92: "Num 9",
        114: "Help", 115: "Home", 116: "PgUp", 117: "⌦", 119: "End", 121: "PgDn",
        123: "←", 124: "→", 125: "↓", 126: "↑",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
        101: "F9", 109: "F10", 103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17",
        79: "F18", 80: "F19", 90: "F20",
    ]

    static func keyName(_ code: Int) -> String {
        keyNames[code] ?? "#\(code)"
    }
}
