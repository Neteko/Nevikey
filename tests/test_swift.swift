import Foundation

@main
struct SwiftModelTests {
    static func main() {
        testHotkeys()
        testSecureInputClassifier()
    }

    static func testHotkeys() {
        let def = Hotkey(raw: Hotkey.defaultValue)
        assert(def.keyCode == 6, "Default hotkey should be Z (6)")
        assert(def.option, "Default hotkey should have Option modifier")
        assert(!def.beep, "Default hotkey 0x7A000206 should start with beep disabled")
        var withBeep = def
        withBeep.beep = true
        assert(withBeep.beep)
        assert(Hotkey.isValidSwitchHotkey(Hotkey.defaultValue))

        assert(!Hotkey.allowsSingleKey(0), "Plain 'A' must not be a single switch hotkey")
        assert(Hotkey.allowsSingleKey(50), "Backquote must be allowed as single switch hotkey")
        assert(Hotkey.allowsSingleKey(122), "F1 must be allowed as single switch hotkey")

        let aOnly = Hotkey(keyCode: 0, modifiers: [], beep: false)
        assert(!Hotkey.isValidSwitchHotkey(aOnly.raw))

        let ctrlShiftOnly = Hotkey(keyCode: Hotkey.noKey, modifiers: [.control, .shift], beep: true)
        assert(Hotkey.isValidSwitchHotkey(ctrlShiftOnly.raw))
        assert(Hotkey.sameKeys(def.raw, Hotkey(keyCode: 6, modifiers: [.option], beep: false).raw))

        print("  [PASS] Hotkey validation and encoding")
    }

    static func testSecureInputClassifier() {
        // Disabled -> nil
        assert(SecureInputMonitor.classifyBlocker(
            secureEnabled: false, holderPID: 5217, selfPID: 100, frontmostPID: 200,
            bundleID: "com.example.pwa", displayName: "GL-inet"
        ) == nil)

        // Foreground app holding secure input (user typing password actively) -> nil
        assert(SecureInputMonitor.classifyBlocker(
            secureEnabled: true, holderPID: 200, selfPID: 100, frontmostPID: 200,
            bundleID: "com.apple.Terminal", displayName: "Terminal"
        ) == nil)

        // Self PID -> nil
        assert(SecureInputMonitor.classifyBlocker(
            secureEnabled: true, holderPID: 100, selfPID: 100, frontmostPID: 200,
            bundleID: "thevi.keyneteko", displayName: "Nevikey"
        ) == nil)

        // System security UI -> nil
        assert(SecureInputMonitor.classifyBlocker(
            secureEnabled: true, holderPID: 300, selfPID: 100, frontmostPID: 200,
            bundleID: "com.apple.SecurityAgent", displayName: "SecurityAgent"
        ) == nil)
        assert(SecureInputMonitor.classifyBlocker(
            secureEnabled: true, holderPID: 301, selfPID: 100, frontmostPID: 200,
            bundleID: "com.apple.loginwindow", displayName: "loginwindow"
        ) == nil)

        // Background stuck app (e.g. GL-inet PWA) -> flagged!
        let blocker = SecureInputMonitor.classifyBlocker(
            secureEnabled: true, holderPID: 5217, selfPID: 100, frontmostPID: 200,
            bundleID: "com.brave.Browser.app.glinet", displayName: "GL-inet"
        )
        assert(blocker == SecureInputBlocker(pid: 5217, bundleId: "com.brave.Browser.app.glinet", name: "GL-inet"))

        // Name fallback
        let fallback = SecureInputMonitor.classifyBlocker(
            secureEnabled: true, holderPID: 9001, selfPID: 100, frontmostPID: 200,
            bundleID: nil, displayName: nil
        )
        assert(fallback == SecureInputBlocker(pid: 9001, bundleId: nil, name: "PID 9001"))

        print("  [PASS] SecureInputMonitor blocker classification")
    }
}
