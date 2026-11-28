import AppKit
import Combine
import Darwin
import SwiftUI

/// App-wide state the menu bar and windows observe.
@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    @Published private(set) var language: Int = 1
    @Published private(set) var isRunning = false
    @Published var needsOnboarding = false
    @Published private(set) var otherInputLanguage = false
    /// Bumped when the app in front changes, so the menu bar re-reads exclusion state.
    @Published private(set) var frontAppTick = 0
    @Published private(set) var secureInputBlocker: SecureInputBlocker? = nil

    func frontAppChanged() {
        DispatchQueue.main.async {
            self.frontAppTick &+= 1
            self.syncInputSourceState()
            self.scheduleSecureInputEvaluation()
        }
    }

    private var isObservingPermission = false
    private let permissionDistTarget = DistributedPermissionTarget()
    private var permissionActiveObserver: NSObjectProtocol?
    private var secureInputSettleTask: Task<Void, Never>?
    private var isSleeping = false

    private init() {
        Preferences.register()
        syncLanguageFromCoreOrDefaults()
        syncInputSourceState()
        NotificationCenter.default.addObserver(forName: .NevikeyLanguageDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let newLang = Int(NevikeyCore.language())
                if self.language != newLang { self.language = newLang }
                self.syncInputSourceState()
            }
        }
        NotificationCenter.default.addObserver(forName: .NevikeyRunningDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.syncRunningState()
            }
        }
        NotificationCenter.default.addObserver(forName: .NevikeySecureInputDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.scheduleSecureInputEvaluation()
            }
        }
    }

    /// Starts the keyboard core when Accessibility is granted; otherwise shows onboarding and waits.
    func startIfPossible() {
        isSleeping = false
        evaluateSecureInputNow()
        startPermissionObserversIfNeeded()
        if tryStart() { return }
        isRunning = false
        needsOnboarding = true
        syncLanguageFromCoreOrDefaults()
        OnboardingWindow.show()
    }

    func handleWillSleep() {
        isSleeping = true
        stopPermissionObservers()
        clearBlockerState()
        NevikeyCore.stop()
        isRunning = NevikeyCore.isRunning()
    }

    private static let tccDarwinCallback: CFNotificationCallback = { _, _, _, _, _ in
        Task { @MainActor in AppState.shared.handlePermissionStatusChanged() }
    }

    private func startPermissionObserversIfNeeded() {
        guard !isObservingPermission else { return }
        isObservingPermission = true

        // Verified against macOS tccd: TCCDServer::publishAccessChangedEvent posts these Darwin notifications.
        let darwin = CFNotificationCenterGetDarwinNotifyCenter()
        let observerPtr = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterAddObserver(
            darwin,
            observerPtr,
            Self.tccDarwinCallback,
            "com.apple.TCC.kTCCServiceAccessibility.authorization.changed" as CFString,
            nil,
            .deliverImmediately
        )
        CFNotificationCenterAddObserver(
            darwin,
            observerPtr,
            Self.tccDarwinCallback,
            "com.apple.tcc.access.changed" as CFString,
            nil,
            .deliverImmediately
        )
        DistributedNotificationCenter.default().addObserver(
            permissionDistTarget,
            selector: #selector(DistributedPermissionTarget.fired(_:)),
            name: Notification.Name("com.apple.accessibility.api"),
            object: nil,
            suspensionBehavior: .deliverImmediately
        )
        permissionActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated { AppState.shared.handlePermissionStatusChanged() }
        }
    }

    private func stopPermissionObservers() {
        guard isObservingPermission else { return }
        isObservingPermission = false
        CFNotificationCenterRemoveEveryObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque()
        )
        DistributedNotificationCenter.default().removeObserver(permissionDistTarget)
        if let permissionActiveObserver {
            NotificationCenter.default.removeObserver(permissionActiveObserver)
            self.permissionActiveObserver = nil
        }
    }

    private func clearBlockerState() {
        secureInputSettleTask?.cancel()
        secureInputSettleTask = nil
        if secureInputBlocker != nil {
            secureInputBlocker = nil
        }
    }

    func evaluateSecureInputNow() {
        secureInputSettleTask?.cancel()
        secureInputSettleTask = nil
        let blocker = SecureInputMonitor.currentBlocker()
        if secureInputBlocker != blocker {
            secureInputBlocker = blocker
        }
    }

    func scheduleSecureInputEvaluation(delayMs: UInt64 = 350) {
        secureInputSettleTask?.cancel()
        secureInputSettleTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delayMs * 1_000_000)
            guard !Task.isCancelled else { return }
            self?.evaluateSecureInputNow()
        }
    }

    func openBlockerApp() {
        guard let blocker = secureInputBlocker,
              let app = NSRunningApplication(processIdentifier: blocker.pid) else { return }
        app.activate()
    }

    func terminateBlockerApp() {
        guard let blocker = secureInputBlocker else {
            clearBlockerState()
            return
        }
        if let app = NSRunningApplication(processIdentifier: blocker.pid) {
            if !app.terminate() {
                app.forceTerminate()
            }
        } else if blocker.pid > 0 {
            kill(blocker.pid, SIGTERM)
        }
        clearBlockerState()
        scheduleSecureInputEvaluation(delayMs: 600)
    }

    private func syncInputSourceState() {
        let other = NevikeyCore.isOtherInputLanguage()
        if otherInputLanguage != other { otherInputLanguage = other }
    }

    private func syncLanguageFromCoreOrDefaults() {
        let current: Int
        if NevikeyCore.isRunning() {
            current = Int(NevikeyCore.language())
        } else if let saved = UserDefaults.standard.object(forKey: PrefKey.language) as? NSNumber {
            current = saved.intValue == 0 ? 0 : 1
        } else {
            current = Int(NevikeyCore.language())
        }
        if language != current { language = current }
    }

    private func syncRunningState() {
        let running = NevikeyCore.isRunning()
        if isRunning != running { isRunning = running }
        let trusted = NevikeyCore.isAccessibilityTrusted()
        let shouldOnboard = !running || !trusted
        if needsOnboarding != shouldOnboard { needsOnboarding = shouldOnboard }
        if running {
            syncLanguageFromCoreOrDefaults()
            syncInputSourceState()
        } else if !isSleeping {
            startPermissionObserversIfNeeded()
        }
    }

    fileprivate func handlePermissionStatusChanged() {
        guard !isSleeping else { return }
        if NevikeyCore.isAccessibilityTrusted() {
            if !NevikeyCore.isRunning() {
                _ = tryStart()
            }
        } else {
            if NevikeyCore.isRunning() {
                NevikeyCore.stop()
            }
            if isRunning { isRunning = false }
            if !needsOnboarding { needsOnboarding = true }
        }
    }

    fileprivate func tryStart() -> Bool {
        guard NevikeyCore.isAccessibilityTrusted(), NevikeyCore.start() else { return false }
        isRunning = true
        needsOnboarding = false
        language = Int(NevikeyCore.language())
        syncInputSourceState()
        return true
    }

    func setLanguage(_ value: Int) {
        guard isRunning, NevikeyCore.isAccessibilityTrusted(),
              !otherInputLanguage, !NevikeyCore.isOtherInputLanguage() else { return }
        guard value != Int(NevikeyCore.language()) else { return }
        NevikeyCore.setLanguageByUser(Int32(value))
    }

    func toggleLanguage() { setLanguage(language == 1 ? 0 : 1) }
}

private final class DistributedPermissionTarget: NSObject {
    @objc func fired(_ note: Notification) {
        Task { @MainActor in AppState.shared.handlePermissionStatusChanged() }
    }
}
