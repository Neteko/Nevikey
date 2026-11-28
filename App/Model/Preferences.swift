import Foundation
import ServiceManagement

/// UserDefaults keys shared with the keyboard core (EventTapCore.mm reads them in VKLoadSettings).
enum PrefKey {
    static let language = "InputMethod"
    static let spelling = "Spelling"
    static let restoreIfInvalid = "RestoreIfInvalidWord"
    static let modernOrthography = "ModernOrthography"
    static let smartSwitch = "UseSmartSwitchKey"
    static let spotlightMode = "SpotlightLanguageMode"
    static let autoSwitch = "AutoSwitchByTyping"
    static let hotkey = "SwitchKeyStatus"
    static let teencode = "Teencode"
    static let excludedApps = "ExcludedApps"
    static let mainTab = "MainWindowTab"
}

enum Preferences {
    static func register(in defaults: UserDefaults = .standard) {
        defaults.register(defaults: [
            PrefKey.language: 1,
            PrefKey.spelling: 1,
            PrefKey.restoreIfInvalid: 1,
            PrefKey.modernOrthography: 1,
            PrefKey.smartSwitch: 1,
            PrefKey.spotlightMode: 0,
            PrefKey.autoSwitch: 1,
            PrefKey.hotkey: Hotkey.defaultValue,
            PrefKey.teencode: 1,
            PrefKey.mainTab: "general",
            PrefKey.excludedApps: ExcludedApps.defaults,
        ])
    }

    /// Call after changing a setting so the keyboard core picks it up.
    static func apply() { NevikeyCore.reloadSettings() }
}

enum LaunchAtLogin {
    struct Result: Sendable {
        let ok: Bool
        let status: SMAppService.Status
        let errorMessage: String?
    }

    static var status: SMAppService.Status { SMAppService.mainApp.status }
    static var isEnabled: Bool { status == .enabled }
    static var needsApproval: Bool { status == .requiresApproval }

    @discardableResult
    static func set(_ on: Bool) -> Result {
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            let current = status
            let ok = on ? (current == .enabled) : (current != .enabled)
            return Result(ok: ok, status: current, errorMessage: nil)
        } catch {
            NSLog("Nevikey: launch at login change failed: %@", String(describing: error))
            return Result(ok: false, status: status, errorMessage: error.localizedDescription)
        }
    }

    static func openSystemSettingsLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
