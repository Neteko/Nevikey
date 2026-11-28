import SwiftUI

/// Nevikey's main window: the language switch on top, optional Secure Input warning, then tabbed settings.
struct MainView: View {
    @EnvironmentObject var state: AppState
    @AppStorage(PrefKey.hotkey) private var hotkeyRaw = Hotkey.defaultValue
    @AppStorage(PrefKey.modernOrthography) private var modern = 1
    @AppStorage(PrefKey.spelling) private var spelling = 1
    @AppStorage(PrefKey.restoreIfInvalid) private var restore = 1
    @AppStorage(PrefKey.teencode) private var teencode = 1
    @AppStorage(PrefKey.mainTab) private var tab = "general"
    @AppStorage(PrefKey.autoSwitch) private var autoSwitch = 1
    @AppStorage(PrefKey.smartSwitch) private var smartSwitch = 1
    @AppStorage(PrefKey.spotlightMode) private var spotlightMode = 0
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @State private var launchAtLoginNeedsApproval = LaunchAtLogin.needsApproval
    @State private var loginItemAlert = false
    @State private var loginItemAlertTitle = ""
    @State private var loginItemAlertMessage = ""
    @State private var excluded = ExcludedApps.all
    @State private var runningApps: [(id: String, name: String)] = []
    @State private var runningAppsTask: Task<Void, Never>?
    @State private var lastContentHeight: CGFloat = 0
    @State private var needsScroll = false

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                header
                if let blocker = state.secureInputBlocker {
                    secureInputBanner(blocker)
                }
                tabBar
            }
            .background(
                GeometryReader { geo in
                    Color.clear.preference(key: ContentHeightPreferenceKey.self, value: MainLayoutHeights(top: geo.size.height, form: 0))
                }
            )
            ScrollView {
                Form {
                    switch tab {
                    case "auto":
                        Section { autoRows }
                        Section("Tính năng đặc biệt") { spotlightRows }
                    case "viet": Section { vietRows }
                    case "excluded": Section { excludedRows }
                    default:
                        Section { hotkeyRows }
                        Section { generalRows }
                    }
                }
                .formStyle(.grouped)
                .scrollDisabled(true)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 8)
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(key: ContentHeightPreferenceKey.self, value: MainLayoutHeights(top: 0, form: geo.size.height))
                    }
                )
            }
            .fixedSize(horizontal: false, vertical: !needsScroll)
        }
        .frame(width: 460)
        .onPreferenceChange(ContentHeightPreferenceKey.self) { heights in
            guard heights.top > 0, heights.form > 0 else { return }
            let newHeight = heights.total
            let shouldScroll = newHeight > Windows.main.maxContentHeight
            if needsScroll != shouldScroll { needsScroll = shouldScroll }
            guard abs(newHeight - lastContentHeight) > 1 else { return }
            lastContentHeight = newHeight
            DispatchQueue.main.async {
                guard abs(newHeight - lastContentHeight) <= 1 else { return }
                Windows.main.fitToContent(height: newHeight)
            }
        }
        .onAppear {
            excluded = ExcludedApps.all
            refreshLaunchAtLoginState()
            refreshRunningAppsIfNeeded()
            state.evaluateSecureInputNow()
        }
        .onDisappear {
            runningAppsTask?.cancel()
            runningAppsTask = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshLaunchAtLoginState()
            refreshRunningAppsIfNeeded()
            state.evaluateSecureInputNow()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            guard Windows.main.owns(note.object as? NSWindow) else { return }
            refreshRunningAppsIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
            guard Windows.main.owns(note.object as? NSWindow) else { return }
            runningAppsTask?.cancel()
            runningAppsTask = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeScreenNotification)) { note in
            guard Windows.main.owns(note.object as? NSWindow) else { return }
            guard lastContentHeight > 0 else { return }
            let shouldScroll = lastContentHeight > Windows.main.maxContentHeight
            if needsScroll != shouldScroll { needsScroll = shouldScroll }
            Windows.main.fitToContent(height: lastContentHeight)
        }
        .onChange(of: state.frontAppTick) {
            excluded = ExcludedApps.all
            refreshRunningAppsIfNeeded()
        }
        .onChange(of: tab) {
            refreshRunningAppsIfNeeded()
        }
        .alert(loginItemAlertTitle, isPresented: $loginItemAlert) {
            Button("Mở Cài đặt hệ thống") {
                LaunchAtLogin.openSystemSettingsLoginItems()
            }
            Button("Đóng", role: .cancel) {}
        } message: {
            Text(loginItemAlertMessage)
        }
    }

    // MARK: tabs

    private static let tabs: [(id: String, title: String, icon: String)] = [
        ("general", "Chung", "gearshape"),
        ("auto", "Tự chuyển", "arrow.left.arrow.right"),
        ("viet", "Gõ tiếng Việt", "character.cursor.ibeam"),
        ("excluded", "Loại trừ", "nosign"),
    ]

    private func select(_ id: String) {
        tab = id
    }

    private var tabBar: some View {
        HStack(spacing: 2) {
            ForEach(Self.tabs, id: \.id) { t in
                let on = tab == t.id
                Button { select(t.id) } label: {
                    VStack(spacing: 3) {
                        Image(systemName: t.icon).font(.system(size: 18)).frame(height: 22)
                        Text(t.title).font(.system(size: 11))
                    }
                    .frame(width: 96, height: 50)
                    .foregroundStyle(on ? Color.accentColor : Color.secondary)
                    .background(RoundedRectangle(cornerRadius: 8).fill(on ? Color.primary.opacity(0.08) : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(t.title)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(.top, 12)
    }

    // MARK: rows of each tab

    @ViewBuilder private var hotkeyRows: some View {
        LabeledContent {
            SwitchKeyBar(raw: HotkeyBindings.switchKey(raw: $hotkeyRaw))
        } label: {
            Tip("Phím chuyển Anh/Việt", "Chọn các phím bổ trợ (⌃ ⌥ ⌘ ⇧) và/hoặc bấm vào ô bên phải để đặt phím đơn hay tổ hợp phím chuyển Anh/Việt.")
        }
        Toggle(isOn: HotkeyBindings.beep(raw: $hotkeyRaw)) {
            Tip("Âm báo khi chuyển", "Phát một âm ngắn mỗi lần bạn bấm phím chuyển Anh/Việt: lên giọng khi sang tiếng Việt, xuống giọng khi sang tiếng Anh.")
        }
    }

    @ViewBuilder private var autoRows: some View {
        Toggle(isOn: flag($autoSwitch)) {
            Tip("Tự trả từ tiếng Anh (chế độ V)", "Khi đang ở chế độ V, gõ từ tiếng Anh sẽ tự trả về tiếng Anh và vẫn giữ chế độ V. Chế độ E luôn giữ thuần tiếng Anh, không tự chuyển ngược sang V.")
        }
        Toggle(isOn: flag($smartSwitch)) {
            Tip("Nhớ theo ứng dụng", "Nevikey nhớ bạn dùng tiếng Anh hay tiếng Việt ở mỗi ứng dụng và tự chuyển lại khi bạn quay về ứng dụng đó.")
        }
    }

    @ViewBuilder private var spotlightRows: some View {
        Picker(selection: Binding(get: { spotlightMode }, set: { spotlightMode = $0; Preferences.apply() })) {
            Text("Theo ngôn ngữ hệ thống").tag(0)
            Text("Luôn tiếng Anh (E)").tag(1)
            Text("Luôn tiếng Việt (V)").tag(2)
        } label: {
            Tip("Spotlight thông minh", "Mặc định tự chuyển sang tiếng Anh (E) hoặc tiếng Việt (V) theo ngôn ngữ hệ thống của máy Mac mỗi khi mở Spotlight (⌘Space, chụm 4 ngón hay kính lúp), hoặc bạn có thể chọn cố định E / V. Đóng Spotlight sẽ tự trả về chế độ của ứng dụng bên dưới.")
        }
    }

    @ViewBuilder private var vietRows: some View {
        Picker(selection: Binding(get: { modern }, set: { modern = $0; Preferences.apply() })) {
            Text("hoà, thuý").tag(1)
            Text("hòa, thúy").tag(0)
        } label: {
            Tip("Đặt dấu", "Vị trí dấu thanh với oa, oe, uy: kiểu mới (hoà, thuý) hoặc kiểu cũ (hòa, thúy).")
        }
        Toggle(isOn: flag($spelling)) {
            Tip("Kiểm tra chính tả", "Chỉ bỏ dấu khi từ đang gõ đúng quy tắc chính tả tiếng Việt.")
        }
        Toggle(isOn: flag($restore)) {
            Tip("Trả lại phím khi sai", "Khi gõ xong một từ sai chính tả tiếng Việt, Nevikey trả lại đúng các phím bạn đã gõ.")
        }
        .disabled(spelling == 0)
        Toggle(isOn: flag($teencode)) {
            Tip("Chính tả teencode", "Giữ các từ kiểu chat như zui zẻ, zậy, dzô, gòy, thík, bíe thay vì trả lại phím. Phím w đơn lẻ và [ ] luôn giữ nguyên.")
        }
    }

    @ViewBuilder private var excludedRows: some View {
        let _ = state.frontAppTick
        Text("Trong các ứng dụng này Nevikey hoàn toàn tắt gõ tiếng Việt và phím tắt chuyển ngôn ngữ (hợp với game, giả lập và phần mềm điều khiển máy từ xa).")
            .font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        ForEach(excluded.filter(ExcludedApps.isVisibleInList), id: \.self) { id in
            let info = ExcludedApps.info(id)
            HStack(spacing: 8) {
                if let icon = info.icon { Image(nsImage: icon).resizable().frame(width: 18, height: 18) }
                else { Image(systemName: "app").frame(width: 18, height: 18).foregroundStyle(.secondary) }
                Text(info.name)
                if !ExcludedApps.isInstalled(id) {
                    Text("Không tìm thấy")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button { ExcludedApps.remove(id); excluded = ExcludedApps.all } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .accessibilityLabel("Bỏ \(info.name)")
                    .help(id)
            }
        }
        HStack {
            Menu("Thêm ứng dụng") {
                ForEach(runningApps.filter { !ExcludedApps.isExcluded($0, in: excluded) }, id: \.id) { app in
                    Button(app.name) { ExcludedApps.add(app.id); excluded = ExcludedApps.all }
                }
                Divider()
                Button("Chọn ứng dụng / .exe…") { ExcludedApps.pickAndAdd(); excluded = ExcludedApps.all }
            }
            .fixedSize()
            Spacer()
            Button("Mặc định") { ExcludedApps.resetToDefaults(); excluded = ExcludedApps.all }
        }
    }

    @ViewBuilder private var generalRows: some View {
        Toggle(isOn: Binding(
            get: { launchAtLogin },
            set: { newValue in
                let result = LaunchAtLogin.set(newValue)
                refreshLaunchAtLoginState()
                if result.status == .requiresApproval {
                    loginItemAlertTitle = "Cần phê duyệt Mục đăng nhập"
                    loginItemAlertMessage = "macOS yêu cầu bạn cho phép Nevikey tự mở trong Cài đặt hệ thống › Cài đặt chung › Mục đăng nhập."
                    loginItemAlert = true
                } else if !result.ok {
                    let detail = result.errorMessage.map { " (\($0))" } ?? ""
                    loginItemAlertTitle = "Không thể thay đổi Mục đăng nhập"
                    loginItemAlertMessage = "Hệ thống không thể cập nhật trạng thái tự mở khi đăng nhập\(detail). Bạn có thể kiểm tra trong Cài đặt hệ thống › Cài đặt chung › Mục đăng nhập."
                    loginItemAlert = true
                }
            }
        )) {
            Tip("Mở Nevikey khi đăng nhập", "Tự mở Nevikey mỗi khi bạn đăng nhập vào máy Mac.")
        }
        if launchAtLoginNeedsApproval {
            HStack(spacing: 8) {
                Text("Đang chờ bạn phê duyệt trong Cài đặt hệ thống › Mục đăng nhập.")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Mở Cài đặt hệ thống") {
                    LaunchAtLogin.openSystemSettingsLoginItems()
                }
                .controlSize(.small)
            }
        }
    }

    private func refreshLaunchAtLoginState() {
        launchAtLogin = LaunchAtLogin.isEnabled
        launchAtLoginNeedsApproval = LaunchAtLogin.needsApproval
    }

    private func refreshRunningAppsIfNeeded() {
        guard tab == "excluded", Windows.main.isVisible else {
            runningAppsTask?.cancel()
            runningAppsTask = nil
            return
        }
        runningAppsTask?.cancel()
        runningAppsTask = Task {
            let apps = await Task.detached(priority: .userInitiated) {
                ExcludedApps.runningApps()
            }.value
            guard !Task.isCancelled, tab == "excluded" else { return }
            runningApps = apps
        }
    }

    private func secureInputBanner(_ blocker: SecureInputBlocker) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.trianglebadge.exclamationmark.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text("Đang bị chặn bởi \(blocker.name)")
                    .font(.caption.weight(.semibold))
                Text("Ứng dụng nền đang giữ Secure Input khiến macOS chặn bộ gõ.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("Mở") { state.openBlockerApp() }
                .controlSize(.small)
            Button("Tắt") { state.terminateBlockerApp() }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.14)))
        .padding(.horizontal, 20)
        .padding(.top, 6)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Wordmark(size: 22)
                if state.isRunning {
                    Text(state.otherInputLanguage
                         ? "Tạm tắt khi dùng bàn phím khác tiếng Anh"
                         : "Bấm \(Hotkey(raw: hotkeyRaw).display) để chuyển")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Button("Cấp quyền Trợ năng…") { OnboardingWindow.show() }
                        .buttonStyle(.link)
                }
            }
            Spacer()
            Picker("", selection: Binding(get: { state.language }, set: { state.setLanguage($0) })) {
                Text("Tiếng Việt").tag(1)
                Text("English").tag(0)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .disabled(!state.isRunning || state.otherInputLanguage)
        }
        .padding(.horizontal, 20)
        .padding(.top, 6)
        .padding(.bottom, 4)
    }
}

/// A setting's title with a (?) that explains it: a tooltip on hover, a popover on click.
struct Tip: View {
    let title: String, tip: String
    @State private var shown = false
    init(_ title: String, _ tip: String) { self.title = title; self.tip = tip }
    var body: some View {
        HStack(spacing: 5) {
            Text(title)
            Button { shown.toggle() } label: {
                Image(systemName: "questionmark.circle").foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Giải thích \(title)")
            .help(tip)
            .popover(isPresented: $shown, arrowEdge: .bottom) {
                Text(tip)
                    .frame(width: 260, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12)
            }
        }
    }
}

/// Binds an Int (0/1) preference used by the C core to a Toggle, applying it on change.
func flag(_ value: Binding<Int>) -> Binding<Bool> {
    Binding(get: { value.wrappedValue != 0 }, set: { value.wrappedValue = $0 ? 1 : 0; Preferences.apply() })
}

private struct MainLayoutHeights: Equatable {
    var top: CGFloat = 0
    var form: CGFloat = 0
    var total: CGFloat { top + form }
}

/// Reports the natural layout height of MainView's header+tabBar and Form to HostedWindow.
private struct ContentHeightPreferenceKey: PreferenceKey {
    static let defaultValue = MainLayoutHeights()
    static func reduce(value: inout MainLayoutHeights, nextValue: () -> MainLayoutHeights) {
        let next = nextValue()
        value.top = max(value.top, next.top)
        value.form = max(value.form, next.form)
    }
}
