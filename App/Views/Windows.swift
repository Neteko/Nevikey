import SwiftUI

/// Nevikey's windows are plain NSWindows hosting SwiftUI, so they can be opened from anywhere
/// (menu bar, reopening the app from Finder, onboarding) and always come to the front.
@MainActor
final class HostedWindow<Content: View> {
    private var window: NSWindow?
    private var host: NSHostingController<AnyView>?
    private let title: String
    private let size: NSSize?
    private let resizable: Bool
    var hideTitle = false
    private let content: () -> Content

    /// size: nil = fit the SwiftUI content exactly.
    init(title: String, size: NSSize?, resizable: Bool, content: @escaping () -> Content) {
        self.title = title
        self.size = size
        self.resizable = resizable
        self.content = content
    }

    func show() {
        if window == nil {
            let host = NSHostingController(rootView: AnyView(content().environmentObject(AppState.shared)))
            host.sizingOptions = []   // size is set once below; live content-size tracking loops in AppKit's constraint pass
            self.host = host
            let w = NSWindow(contentViewController: host)
            w.title = title
            w.styleMask = resizable ? [.titled, .closable, .miniaturizable, .resizable] : [.titled, .closable, .miniaturizable]
            w.isReleasedWhenClosed = false
            if hideTitle {
                w.titleVisibility = .hidden
                w.titlebarAppearsTransparent = true
            }
            // Unbounded proposal measures natural content width; works because current content-sized views
            // (MainView at 460pt, AcknowledgementsView at 520pt) declare explicit fixed frame widths.
            let fit = clampedTargetSize(for: w, host: host, explicitHeight: nil)
            w.setContentSize(fit)
            window = w
            w.centerExactly()
        }
        if window?.isMiniaturized == true {
            window?.deminiaturize(nil)
        }
        let first = window?.isVisible == false && !centered
        window?.makeKeyAndOrderFront(nil)
        WindowFocus.bringForward()
        if first, let w = window, let host = self.host {
            // SwiftUI settles the content size after the window is on screen; measure and center again then
            centered = true
            DispatchQueue.main.async {
                if self.size == nil {
                    let fit = self.clampedTargetSize(for: w, host: host, explicitHeight: self.lastExplicitHeight)
                    let current = w.contentLayoutRect.size
                    if abs(fit.width - current.width) > 1 || abs(fit.height - current.height) > 1 {
                        w.setContentSize(fit)
                    }
                }
                w.centerExactly()
            }
        }
    }
    private var centered = false
    private var lastExplicitHeight: CGFloat?

    var isVisible: Bool { window?.isVisible == true }

    func owns(_ candidate: NSWindow?) -> Bool { candidate != nil && candidate === window }

    var maxContentHeight: CGFloat {
        ((window?.screen ?? NSScreen.main)?.visibleFrame.height ?? 800) * 0.82
    }

    /// After the content changed height (a card folded, tab switched): resize, keeping the top edge in place.
    func fitToContent(height: CGFloat? = nil) {
        if let height { lastExplicitHeight = height }
        guard let w = window, let host = self.host else { return }
        let target = clampedTargetSize(for: w, host: host, explicitHeight: height)
        guard abs(target.height - w.contentLayoutRect.height) > 1 else { return }
        var frame = w.frame
        let newSize = w.frameRect(forContentRect: NSRect(origin: .zero, size: target)).size
        frame.origin.y += frame.height - newSize.height
        frame.size = newSize
        if let visible = (w.screen ?? NSScreen.main)?.visibleFrame {
            if frame.minY < visible.minY {
                frame.origin.y = visible.minY
            }
            if frame.maxY > visible.maxY {
                frame.origin.y = visible.maxY - frame.height
            }
        }
        w.setFrame(frame, display: true, animate: true)
    }

    private func clampedTargetSize(for w: NSWindow, host: NSHostingController<AnyView>, explicitHeight: CGFloat?) -> NSSize {
        let measured = host.sizeThatFits(in: NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
        let targetWidth = size?.width ?? (measured.width > 0 ? measured.width : 460)
        let naturalHeight = explicitHeight ?? host.sizeThatFits(in: NSSize(width: targetWidth, height: CGFloat.greatestFiniteMagnitude)).height
        let screenMax = ((w.screen ?? NSScreen.main)?.visibleFrame.height ?? 800) * 0.82
        let targetHeight = min(max(naturalHeight > 0 ? naturalHeight : 440, 200), screenMax)
        return size ?? NSSize(width: targetWidth, height: targetHeight)
    }
}

@MainActor
enum Windows {
    static let main: HostedWindow<MainView> = {
        let w = HostedWindow(title: "Nevikey", size: nil, resizable: false) { MainView() }
        w.hideTitle = true
        return w
    }()
    static let acknowledgements = HostedWindow(title: "Ghi nhận", size: nil, resizable: false) { AcknowledgementsView() }
}

extension NSWindow {
    /// NSWindow.center() puts a window a third of the way down; this is the true middle of the screen it's on.
    func centerExactly() {
        // the screen with the mouse (where the user is looking), then the window's own, then the main one
        let mouse = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
        guard let screen = mouse ?? screen ?? NSScreen.main else { center(); return }
        let v = screen.visibleFrame, f = frame
        setFrameOrigin(NSPoint(x: (v.midX - f.width / 2).rounded(), y: (v.midY - f.height / 2).rounded()))
    }
}

/// A menu bar app has no Dock icon, so its windows can open behind others. While a window is
/// open, Nevikey becomes a regular app (Dock icon, ⌘Tab) and goes back to menu-bar-only when the last one closes.
@MainActor
enum WindowFocus {
    private static var observer: Any?

    static func bringForward() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if observer == nil {
            observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
                let closingId = (note.object as AnyObject?).map(ObjectIdentifier.init)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        // panels count too: the About panel can't become main, and closing the menu bar menu must not
                        // turn Nevikey back into a menu-bar-only app under it (it vanished right after opening)
                        let open = NSApp.windows.contains { ($0.isVisible || $0.isMiniaturized) && ObjectIdentifier($0) != closingId &&
                            ($0.canBecomeMain || ($0 is NSPanel && $0.styleMask.contains(.titled))) }
                        if !open { NSApp.setActivationPolicy(.accessory) }
                    }
                }
            }
        }
    }
}

/// The standard macOS About window, with the author and the OpenKey credit.
enum AboutPanel {
    @MainActor static func show() {
        WindowFocus.bringForward()
        let credits = NSMutableAttributedString()
        let center = NSMutableParagraphStyle()
        center.alignment = .center
        let base: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: center]
        func add(_ text: String, link: String? = nil) {
            var attrs = base
            if let link { attrs[.link] = URL(string: link) }
            credits.append(NSAttributedString(string: text, attributes: attrs))
        }
        add("Nevikey\n")
        add("Bộ gõ tiếng Việt song ngữ & Spotlight thông minh cho macOS\n")
        add("Fork từ ")
        add("Vikey", link: "https://github.com/tonyminibot/Vikey")
        add(" (Tony Dinh) · Dựa trên ")
        add("OpenKey", link: "https://github.com/tuyenvm/OpenKey")
        add(" (Tuyen Mai)\nMã nguồn mở theo giấy phép GPL-3.0")
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits, .applicationName: "Nevikey"])
    }
}
