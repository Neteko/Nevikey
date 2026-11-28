import SwiftUI

struct MenuBarContent: View {
    @EnvironmentObject var state: AppState
    @AppStorage(PrefKey.autoSwitch) private var autoSwitch = 1
    @AppStorage(PrefKey.hotkey) private var hotkeyRaw = Hotkey.defaultValue

    var body: some View {
        if state.needsOnboarding {
            Button("Cấp quyền cho Nevikey…") { OnboardingWindow.show() }
            Divider()
        } else if let blocker = state.secureInputBlocker {
            Text("Đang bị chặn bởi \(blocker.name)")
            Button("Mở \(blocker.name)") { state.openBlockerApp() }
            Button("Tắt \(blocker.name)") { state.terminateBlockerApp() }
            Divider()
        }

        Toggle(isOn: Binding(get: { state.language == 1 }, set: { state.setLanguage($0 ? 1 : 0) })) {
            Text("Tiếng Việt   \(Hotkey(raw: hotkeyRaw).display)")
        }
        .disabled(!state.isRunning || state.otherInputLanguage)

        if state.otherInputLanguage {
            Text("Tạm tắt: bàn phím khác tiếng Anh").foregroundStyle(.secondary)
        }

        Toggle("Song ngữ ở chế độ V", isOn: Binding(get: { autoSwitch == 1 }, set: { autoSwitch = $0 ? 1 : 0; Preferences.apply() }))
            .onAppear { state.evaluateSecureInputNow() }

        if state.frontAppTick >= 0 {
            let app = NevikeyCore.frontAppName()
            let appID = NevikeyCore.frontAppIdentifier()
            if app != "UnknownApp", !appID.isEmpty {
                if NevikeyCore.frontAppIsExcluded() {
                    Text("\(app): đã loại trừ").foregroundStyle(.secondary)
                    Button("Bỏ loại trừ \(app)") {
                        ExcludedApps.removeMatchingFrontApp()
                        state.frontAppChanged()
                    }
                } else {
                    Button("Loại trừ \(app)") {
                        ExcludedApps.add(appID)
                        state.frontAppChanged()
                    }
                }
            }
        }

        Divider()
        Button("Mở Nevikey…") { Windows.main.show() }
            .keyboardShortcut(",")
        Divider()
        Button("Hướng dẫn…") { OnboardingWindow.show() }
        Button("Giới thiệu Nevikey") { AboutPanel.show() }
        Button("Thoát Nevikey") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}
