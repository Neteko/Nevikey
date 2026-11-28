import SwiftUI

@main
struct NevikeyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var state: AppState

    init() {
        _state = StateObject(wrappedValue: AppState.shared)
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarContent()
                .environmentObject(state)
        } label: {
            Image(nsImage: MenuBarIcon.image(
                vietnamese: state.language == 1,
                excluded: !state.isRunning || state.otherInputLanguage || (state.frontAppTick >= 0 && NevikeyCore.frontAppIsExcluded()),
                blocked: state.secureInputBlocker != nil
            ))
        }
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("Giới thiệu về Nevikey") { AboutPanel.show() }
                Button("Ghi nhận…") { Windows.acknowledgements.show() }
            }
            CommandGroup(replacing: .appSettings) {
                Button("Mở Nevikey…") { Windows.main.show() }
                    .keyboardShortcut(",")
            }
        }
    }
}
