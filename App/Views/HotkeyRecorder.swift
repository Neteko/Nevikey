import SwiftUI

/// Owns a single local NSEvent monitor and focus-loss observers, guaranteeing cleanup before installing a new one.
@MainActor
final class HotkeyMonitorController: ObservableObject {
    private final class Storage: @unchecked Sendable {
        let lock = NSLock()
        var monitor: Any?
        var observers: [NSObjectProtocol] = []

        func removeAll() {
            lock.lock()
            let m = monitor
            let obs = observers
            monitor = nil
            observers = []
            lock.unlock()
            if let m {
                NSEvent.removeMonitor(m)
                NevikeyCore.setRecordingHotkey(false)
            }
            for o in obs { NotificationCenter.default.removeObserver(o) }
        }
    }

    private let storage = Storage()
    @Published private(set) var isRecording = false
    var pendingModifiers: NSEvent.ModifierFlags = []
    private(set) var activeCount = 0

    func start(
        matching mask: NSEvent.EventTypeMask = [.keyDown, .flagsChanged],
        observeFocusLoss: Bool = true,
        window: NSWindow? = nil,
        handler: @escaping (NSEvent) -> NSEvent?
    ) {
        stop()
        if observeFocusLoss {
            let nc = NotificationCenter.default
            let resignApp = nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.stop() }
            }
            let resignWin = nc.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.stop() }
            }
            storage.lock.lock()
            storage.observers = [resignApp, resignWin]
            storage.lock.unlock()
        }
        let m = NSEvent.addLocalMonitorForEvents(matching: mask, handler: handler)
        storage.lock.lock()
        storage.monitor = m
        storage.lock.unlock()
        if m != nil {
            NevikeyCore.setRecordingHotkey(true)
            activeCount += 1
            isRecording = true
        } else {
            storage.removeAll()
        }
    }

    func stop() {
        storage.removeAll()
        activeCount = 0
        isRecording = false
        pendingModifiers = []
    }

    deinit {
        storage.removeAll()
    }
}

/// Shared SwiftUI bindings for the switch hotkey across MainView and OnboardingView.
@MainActor
enum HotkeyBindings {
    static func switchKey(raw: Binding<Int>) -> Binding<Int> {
        Binding(
            get: { raw.wrappedValue },
            set: { k in
                raw.wrappedValue = k
                Preferences.apply()
            }
        )
    }

    static func beep(raw: Binding<Int>) -> Binding<Bool> {
        Binding(
            get: { Hotkey(raw: raw.wrappedValue).beep },
            set: { on in
                var h = Hotkey(raw: raw.wrappedValue)
                h.beep = on
                raw.wrappedValue = h.raw
                Preferences.apply()
            }
        )
    }
}

/// Bar of modifier pills (⌃ ⌥ ⌘ ⇧) + a key box: click any modifier (single or combo) or pick a key/shortcut.
struct SwitchKeyBar: View {
    @Binding var raw: Int
    @StateObject private var controller = HotkeyMonitorController()

    private var hotkey: Hotkey { Hotkey(raw: raw) }
    private var recording: Bool { controller.isRecording }

    var body: some View {
        HStack(spacing: 5) {
            modPill("⌃", isOn: hotkey.control) { toggleMod { $0.control.toggle() } }
            modPill("⌥", isOn: hotkey.option) { toggleMod { $0.option.toggle() } }
            modPill("⌘", isOn: hotkey.command) { toggleMod { $0.command.toggle() } }
            modPill("⇧", isOn: hotkey.shift) { toggleMod { $0.shift.toggle() } }
            keyBox
        }
        .onDisappear { stop() }
    }

    static func validated(_ candidate: Hotkey) -> Hotkey? {
        Hotkey.isValidSwitchHotkey(candidate.raw) ? candidate : nil
    }

    private func toggleMod(_ mutate: (inout Hotkey) -> Void) {
        var h = hotkey
        mutate(&h)
        if !h.hasModifiers && h.keyCode != Hotkey.noKey && !Hotkey.allowsSingleKey(h.keyCode) {
            h.keyCode = Hotkey.noKey
        }
        guard let valid = Self.validated(h) else { return }
        raw = valid.raw
    }

    private func modPill(_ label: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button {
            stop()
            action()
        } label: {
            Text(label)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isOn ? Color.white : Color.primary)
                .frame(width: 34, height: 24)
                .background(
                    Capsule()
                        .fill(isOn ? Color.accentColor : Color.primary.opacity(0.06))
                )
                .overlay(
                    Capsule()
                        .strokeBorder(isOn ? Color.clear : Color.primary.opacity(0.16), lineWidth: 1)
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var keyBox: some View {
        let code = hotkey.keyCode
        let label = recording ? "…" : (code != Hotkey.noKey ? Hotkey.keyName(code) : "")
        return Button {
            if recording {
                var h = hotkey
                h.keyCode = Hotkey.noKey
                if let valid = Self.validated(h) { raw = valid.raw }
                stop()
            } else {
                start()
            }
        } label: {
            Text(label)
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(recording ? Color.accentColor : Color.primary)
                .frame(minWidth: 46, minHeight: 24)
                .padding(.horizontal, 6)
                .background(
                    Capsule()
                        .fill(Color(nsColor: .controlBackgroundColor))
                )
                .overlay(
                    Capsule()
                        .strokeBorder(recording ? Color.accentColor : Color.primary.opacity(0.22), lineWidth: recording ? 1.5 : 1)
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Bấm để chọn phím (bấm Xoá hoặc bấm lại lần nữa để để trống, chỉ dùng phím bổ trợ)")
    }

    private func start() {
        let rawBinding = _raw
        controller.start(window: NSApp.keyWindow) { [weak controller] event in
            guard let controller else { return event }
            let mods = event.modifierFlags.intersection([.control, .option, .command, .shift])
            var h = Hotkey(raw: rawBinding.wrappedValue)
            if event.type == .keyDown {
                if event.keyCode == 51 || event.keyCode == 117 || (event.keyCode == 53 && mods.isEmpty) {
                    if event.keyCode != 53 {
                        h.keyCode = Hotkey.noKey
                        if let valid = Self.validated(h) { rawBinding.wrappedValue = valid.raw }
                    }
                    controller.stop()
                    return nil
                }
                let code = Int(NevikeyCore.hotkeyKeyCode(for: event))
                if !mods.isEmpty {
                    h = Hotkey(keyCode: code, modifiers: mods, beep: h.beep)
                } else if Hotkey.allowsSingleKey(code) {
                    h = Hotkey(keyCode: code, modifiers: [], beep: h.beep)
                } else {
                    h.keyCode = code
                    if !h.hasModifiers { h.option = true }
                }
                rawBinding.wrappedValue = h.raw
                controller.stop()
                return nil
            }
            if mods.isEmpty {
                if !controller.pendingModifiers.isEmpty {
                    h = Hotkey(keyCode: Hotkey.noKey, modifiers: controller.pendingModifiers, beep: h.beep)
                    rawBinding.wrappedValue = h.raw
                    controller.stop()
                }
                controller.pendingModifiers = []
            } else {
                controller.pendingModifiers = controller.pendingModifiers.union(mods)
            }
            return nil
        }
    }

    private func stop() {
        controller.stop()
    }
}
