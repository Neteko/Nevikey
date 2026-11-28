import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Preferences.register()
        Preferences.apply()
        AppState.shared.startIfPossible()

        #if DEBUG
        if UserDefaults.standard.bool(forKey: "showOnboarding") { OnboardingWindow.show() }
        if UserDefaults.standard.bool(forKey: "showAbout") { AboutPanel.show() }
        if UserDefaults.standard.bool(forKey: "showMain") { Windows.main.show() }
        if UserDefaults.standard.bool(forKey: "forceDark") { NSApp.appearance = NSAppearance(named: .darkAqua) }
        #endif

        // Opened by the user (not at login, minutes after boot): show the main window.
        if AppState.shared.isRunning && ProcessInfo.processInfo.systemUptime > 180 && !UserDefaults.standard.bool(forKey: "noWindowAtLaunch") {
            Windows.main.show()
        }

        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { _ in
            ExcludedApps.invalidateInstalledCache()
            NevikeyCore.frontmostAppChanged()
            MainActor.assumeIsolated { AppState.shared.frontAppChanged() }
        }
        ws.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { _ in
            ExcludedApps.clearCache()
        }
        ws.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { note in
            ExcludedApps.clearCache()
            let termApp = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            NevikeyCore.applicationDidTerminate(termApp)
            MainActor.assumeIsolated { AppState.shared.frontAppChanged() }
        }
        ws.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { _ in
            NevikeyCore.activeSpaceChanged()
        }
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppState.shared.handleWillSleep() }
        }
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppState.shared.startIfPossible() }
        }
    }

    /// Opening Nevikey again while it runs (Finder, Spotlight, Dock) shows the main window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if AppState.shared.needsOnboarding { OnboardingWindow.show() } else { Windows.main.show() }
        return false
    }
}
