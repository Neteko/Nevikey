import SwiftUI

/// Hosts the onboarding in its own window so it can be shown from anywhere (before the menu bar is used).
@MainActor
enum OnboardingWindow {
    private static var window: NSWindow?

    static func show() {
        if window?.isVisible != true { window = nil }
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: OnboardingView().environmentObject(AppState.shared)))
            w.title = "Nevikey"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            window = w
        }
        window?.layoutIfNeeded()
        window?.centerExactly()
        window?.makeKeyAndOrderFront(nil)
        WindowFocus.bringForward()
    }

    static func close() {
        window?.close()
    }
}

/// First run: Telex only → Accessibility (if needed) → type a few real sentences → the switch hotkey.
struct OnboardingView: View {
    enum Step: Int, CaseIterable { case welcome, permission, practice, hotkey }

    @EnvironmentObject var state: AppState
    @AppStorage(PrefKey.hotkey) private var hotkeyRaw = Hotkey.defaultValue
    @State private var step: Step = {
        #if DEBUG
        if let s = UserDefaults.standard.string(forKey: "onboardingStep"), let i = Int(s), let st = Step(rawValue: i) { return st }
        #endif
        return .welcome
    }()
    private var previewPermission: Bool {
        #if DEBUG
        return UserDefaults.standard.bool(forKey: "previewPermissionStep")
        #else
        return false
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Wordmark(size: 24)
                    Text("Gõ tiếng Việt song ngữ, mượt và gọn.").foregroundStyle(.secondary)
                }
                Spacer()
                dots
            }
            .padding(.bottom, 22)
            Group {
                switch step {
                case .welcome: welcome
                case .permission: permission
                case .practice: PracticeStep(hotkey: Hotkey(raw: hotkeyRaw).display, vietnamese: state.language == 1)
                case .hotkey: hotkeyStep
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 20)
            footer
        }
        .padding(28)
        .frame(width: 540, height: 470)
        .onChange(of: state.isRunning) { _, running in if running && step == .permission { step = .practice } }
    }

    private var dots: some View {
        HStack(spacing: 6) {
            ForEach(Step.allCases, id: \.self) { s in
                Circle().fill(s == step ? Color.brand : Color.secondary.opacity(0.3)).frame(width: 7, height: 7)
            }
        }
    }

    private var footer: some View {
        HStack {
            if step != .welcome {
                Button("Quay lại") {
                    if step == .practice && state.isRunning && !previewPermission {
                        go(.welcome)
                    } else if let prev = Step(rawValue: step.rawValue - 1) {
                        go(prev)
                    }
                }.controlSize(.large)
            }
            Spacer()
            switch step {
            case .welcome:
                Button("Bắt đầu") { go(state.isRunning && !previewPermission ? .practice : .permission) }
                    .buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
            case .permission:
                if !state.isRunning || previewPermission {
                    ProgressView().controlSize(.small)
                    Text("Đang chờ quyền…").foregroundStyle(.secondary).padding(.trailing, 6)
                }
                Button("Tiếp tục") { go(.practice) }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(!state.isRunning || previewPermission)
            case .practice:
                Button("Tiếp tục") { go(.hotkey) }
                    .buttonStyle(.borderedProminent).controlSize(.large)
            case .hotkey:
                Button("Xong") { OnboardingWindow.close() }
                    .buttonStyle(.borderedProminent).controlSize(.large)
            }
        }
    }

    private func go(_ s: Step) { withAnimation(.easeInOut(duration: 0.15)) { step = s } }

    // MARK: steps

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("Nevikey dùng kiểu gõ Telex").font(.title2.weight(.semibold))
            Text("Chế độ V gõ tiếng Việt và tự trả từ tiếng Anh; phím w và [ ] luôn giữ nguyên. Chế độ E giữ thuần tiếng Anh 100%, không tự nhảy ngược sang V.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 7) {
                GridRow { telex("aa", "â"); telex("aw", "ă"); telex("ee", "ê"); telex("oo", "ô") }
                GridRow { telex("ow", "ơ"); telex("uw", "ư"); telex("dd", "đ"); Color.clear.frame(width: 1, height: 1) }
                GridRow { telex("s", "sắc"); telex("f", "huyền"); telex("r", "hỏi"); telex("x", "ngã") }
                GridRow { telex("j", "nặng"); telex("z", "xoá dấu"); Color.clear.frame(width: 1, height: 1); Color.clear.frame(width: 1, height: 1) }
            }
            .padding(12)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "magnifyingglass.circle.fill")
                    .font(.title3)
                    .foregroundStyle(Color.brand)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Hỗ trợ Spotlight thông minh (macOS & Siri AI)")
                        .font(.callout.weight(.semibold))
                    Text("Tự đồng bộ chế độ Anh/Việt riêng khi mở Spotlight, tương thích mượt với thanh gợi ý trực tiếp và tự trả về ngôn ngữ cũ ngay khi đóng.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private func telex(_ keys: String, _ result: String) -> some View {
        HStack(spacing: 6) {
            Text(keys).font(.system(.body, design: .monospaced).weight(.semibold))
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(.background, in: RoundedRectangle(cornerRadius: 5))
            Image(systemName: "arrow.right").font(.caption).foregroundStyle(.tertiary)
            Text(result)
        }
    }

    private var permission: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Cho phép Nevikey đọc phím gõ").font(.title2.weight(.semibold))
            Text("Nevikey cần quyền Trợ năng (Accessibility) để biến phím bạn gõ thành chữ tiếng Việt. Mọi thứ xử lý ngay trên máy, không gửi đi đâu.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 8) {
                Label("Bấm nút bên dưới để mở Cài đặt hệ thống", systemImage: "1.circle.fill")
                Label("Bật Nevikey trong danh sách Trợ năng", systemImage: "2.circle.fill")
                Label("Quay lại đây, Nevikey sẽ tự bắt đầu", systemImage: "3.circle.fill")
            }
            .foregroundStyle(.secondary)
            HStack {
                Button("Mở Cài đặt hệ thống") {
                    NevikeyCore.requestAccessibility()
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                Spacer()
            }
        }
    }

    private var hotkeyStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Phím chuyển Anh/Việt").font(.title2.weight(.semibold))
            Text("Ở chế độ V, Nevikey tự giữ từ tiếng Anh. Khi cần chuyển sang chế độ E thuần Anh (hoặc ngược lại), chọn phím bổ trợ (⌃ ⌥ ⌘ ⇧) hay đặt phím ở ô bên phải.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                SwitchKeyBar(raw: HotkeyBindings.switchKey(raw: $hotkeyRaw))
                Text(state.language == 1 ? "Đang gõ: Tiếng Việt" : "Đang gõ: English").foregroundStyle(.secondary)
            }
            Toggle(isOn: HotkeyBindings.beep(raw: $hotkeyRaw)) {
                Text("Âm báo khi chuyển")
            }
            .toggleStyle(.switch)
        }
    }
}

/// Type a few of the demo sentences; each turns green when it comes out right.
private struct PracticeStep: View {
    let hotkey: String
    let vietnamese: Bool
    private static let lines: [(keys: String, result: String)] = [
        ("order traf suwax nhes", "order trà sữa nhé"),
        ("meeting lucs ba giowf nhes", "meeting lúc ba giờ nhé"),
        ("thanks, camr own nhieeuf", "thanks, cảm ơn nhiều"),
    ]
    @State private var typed = ["", "", ""]
    @FocusState private var focus: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Gõ thử").font(.title2.weight(.semibold))
            Text(vietnamese ? "Gõ đúng các phím bên dưới, kể cả tiếng Anh. Nevikey bỏ dấu cho tiếng Việt và để nguyên tiếng Anh."
                            : "Bạn đang ở tiếng Anh: bấm \(hotkey) để sang tiếng Việt, rồi gõ các phím bên dưới.")
                .foregroundStyle(.secondary)
                .lineLimit(2, reservesSpace: true)
            ForEach(0..<Self.lines.count, id: \.self) { i in
                let ok = Self.normalize(typed[i]) == Self.normalize(Self.lines[i].result)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text("Gõ").foregroundStyle(.secondary)
                        Text(Self.lines[i].keys).font(.system(.body, design: .monospaced).weight(.semibold))
                        Image(systemName: "arrow.right").font(.caption).foregroundStyle(.tertiary)
                        Text(Self.lines[i].result)
                    }
                    .font(.callout)
                    HStack {
                        TextField("", text: $typed[i])
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 15))
                            .focused($focus, equals: i)
                            .onSubmit { NevikeyCore.resetTyping(); focus = min(i + 1, Self.lines.count - 1) }
                        Image(systemName: ok ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(ok ? Color.green : Color.secondary.opacity(0.4))
                            .font(.title3)
                    }
                }
                .onChange(of: ok) { _, done in
                    guard done && i + 1 < Self.lines.count else { return }
                    NevikeyCore.resetTyping()
                    focus = i + 1
                }
            }
        }
        .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { focus = 0 } }
    }

    private static func normalize(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespaces).precomposedStringWithCanonicalMapping.lowercased()
    }
}
