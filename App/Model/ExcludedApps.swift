import AppKit
import UniformTypeIdentifiers

/// Apps Nevikey stays out of: while one is in front, every key passes through untouched.
enum ExcludedApps {
    static let defaults: [String] = [
        "com.apple.ScreenSharing",
    ]

    static var all: [String] {
        UserDefaults.standard.stringArray(forKey: PrefKey.excludedApps) ?? defaults
    }

    static func set(_ ids: [String]) {
        UserDefaults.standard.set(ids, forKey: PrefKey.excludedApps)
        clearCache()
        Preferences.apply()
    }

    static func add(_ id: String) {
        guard !id.isEmpty else { return }
        let normalized = (id.hasPrefix("/") ? NevikeyCore.canonicalPath(forPath: id) : id)
        guard !all.contains(normalized), !all.contains(id) else { return }
        set(all + [normalized])
    }

    static func remove(_ id: String) {
        set(all.filter { $0 != id })
    }

    static func removeMatchingFrontApp() {
        let filtered = all.filter { !NevikeyCore.frontAppMatchesIdentifier($0) }
        guard filtered.count != all.count else { return }
        set(filtered)
    }

    static func resetToDefaults() {
        set(defaults)
    }

    private final class CacheBox: @unchecked Sendable {
        let lock = NSLock()
        var info: [String: (name: String, icon: NSImage?)] = [:]
        var installed: [String: Bool] = [:]
    }
    private static let cache = CacheBox()

    static func clearCache() {
        cache.lock.lock()
        cache.info.removeAll()
        cache.installed.removeAll()
        cache.lock.unlock()
        NevikeyCore.clearAppCaches()
    }

    static func invalidateInstalledCache() {
        cache.lock.lock()
        cache.installed.removeAll()
        cache.lock.unlock()
    }

    private static func cleanAppDisplayName(_ raw: String) -> String {
        let lower = raw.lowercased()
        if lower.hasSuffix(".app") || lower.hasSuffix(".exe") {
            return String(raw.dropLast(4))
        }
        return raw
    }

    private static func steamShortcutIcon(forGame gameName: String) -> NSImage? {
        for base in ["/Applications", "\(NSHomeDirectory())/Applications"] {
            let candidate = "\(base)/\(gameName).app"
            if FileManager.default.fileExists(atPath: candidate) {
                return NSWorkspace.shared.icon(forFile: candidate)
            }
        }
        return nil
    }

    private static func resolveExecutableIcon(macPath: String?, hostAppPath: String? = nil) -> NSImage {
        if let peOrHost = NevikeyCore.icon(forExecutablePath: macPath, hostAppPath: hostAppPath) {
            return peOrHost
        }
        return NSWorkspace.shared.icon(for: .exe)
    }

    static func isInstalled(_ id: String) -> Bool {
        cache.lock.lock()
        if let cached = cache.installed[id] {
            cache.lock.unlock()
            return cached
        }
        cache.lock.unlock()

        let result: Bool
        if id.hasPrefix("wine:") {
            let rawWine = String(id.dropFirst(5)).replacingOccurrences(of: "\\", with: "/")
            if rawWine.lowercased().hasPrefix("z:/") {
                result = FileManager.default.fileExists(atPath: String(rawWine.dropFirst(2)))
            } else {
                result = true
            }
        } else if id.hasPrefix("path:") {
            result = FileManager.default.fileExists(atPath: String(id.dropFirst(5)))
        } else if id.hasPrefix("/") {
            result = FileManager.default.fileExists(atPath: id)
        } else if id.contains(".") {
            result = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) != nil
        } else {
            result = true
        }

        cache.lock.lock()
        cache.installed[id] = result
        cache.lock.unlock()
        return result
    }

    static func isVisibleInList(_ id: String) -> Bool {
        !defaults.contains(id) || isInstalled(id)
    }

    static func info(_ id: String) -> (name: String, icon: NSImage?) {
        cache.lock.lock()
        if let hit = cache.info[id] {
            cache.lock.unlock()
            return hit
        }
        cache.lock.unlock()

        let val = uncachedInfo(id)
        cache.lock.lock()
        cache.info[id] = val
        cache.lock.unlock()
        return val
    }

    private static func uncachedInfo(_ id: String) -> (name: String, icon: NSImage?) {
        if id.hasPrefix("wine:") {
            let raw = String(id.dropFirst(5)).replacingOccurrences(of: "\\", with: "/")
            let fileName = (raw as NSString).lastPathComponent
            let stem = (fileName as NSString).deletingPathExtension
            let display = stem.isEmpty ? (fileName.isEmpty ? id : fileName) : stem
            let macPath = NevikeyCore.resolveMacPath(forWineExe: raw)
            return (display, resolveExecutableIcon(macPath: macPath))
        }
        if id.hasPrefix("path:") || id.hasPrefix("/") {
            let path = id.hasPrefix("path:") ? String(id.dropFirst(5)) : id
            if path.lowercased().hasSuffix(".exe") {
                let stem = cleanAppDisplayName((path as NSString).lastPathComponent)
                let display = stem.isEmpty ? id : stem
                let icon = resolveExecutableIcon(macPath: FileManager.default.fileExists(atPath: path) ? path : nil)
                return (display, icon)
            }
            if let steamGame = NevikeyCore.steamGameName(forPath: path),
               NevikeyCore.resolveHostBundleIdentifier(forPath: path, resolvedPath: nil) == nil {
                let icon = steamShortcutIcon(forGame: steamGame)
                    ?? (FileManager.default.fileExists(atPath: path) ? NSWorkspace.shared.icon(forFile: path) : nil)
                return (steamGame, icon)
            }
            let rawName = cleanAppDisplayName(FileManager.default.displayName(atPath: path))
            let fallback = cleanAppDisplayName((path as NSString).lastPathComponent)
            let name = rawName.isEmpty ? (fallback.isEmpty ? id : fallback) : rawName
            let icon = FileManager.default.fileExists(atPath: path) ? NSWorkspace.shared.icon(forFile: path) : nil
            return (name, icon)
        }
        if id.contains("."), let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            let name = cleanAppDisplayName(FileManager.default.displayName(atPath: url.path))
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            return (name.isEmpty ? id : name, icon)
        }
        let running = NSWorkspace.shared.runningApplications.first {
            let bid = $0.bundleIdentifier
            return (bid ?? $0.localizedName) == id
        }
        return (running?.localizedName ?? id, running?.icon)
    }

    private static let blockedSystemDirs: Set<String> = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let nsHome = NSHomeDirectory()
        var rawPaths = [
            "/", "/Applications", "/System", "/System/Applications", "/Users",
            "/Library", "/usr", "/bin", "/sbin", "/opt", "/var", "/private",
            "/tmp", "/etc", "/Volumes",
            home, "\(home)/Applications", "\(home)/Library",
            nsHome, "\(nsHome)/Applications", "\(nsHome)/Library",
        ]
        if let envHome = ProcessInfo.processInfo.environment["HOME"], !envHome.isEmpty {
            rawPaths.append(envHome)
            rawPaths.append("\(envHome)/Applications")
            rawPaths.append("\(envHome)/Library")
        }
        var set = Set<String>()
        for p in rawPaths {
            let std = URL(fileURLWithPath: p).standardizedFileURL
            set.insert(std.path)
            set.insert(std.resolvingSymlinksInPath().standardizedFileURL.path)
        }
        return set
    }()

    static func isAllowedPickedURL(_ url: URL) -> Bool {
        let stdURL = url.standardizedFileURL
        let path = stdURL.path
        guard !path.isEmpty, path != "/" else { return false }
        if let bundleID = Bundle(url: stdURL)?.bundleIdentifier, !bundleID.isEmpty {
            return true
        }
        if let wrappedID = NevikeyCore.resolveHostBundleIdentifier(forPath: path, resolvedPath: nil), !wrappedID.isEmpty {
            return true
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else {
            return false
        }
        if !isDir.boolValue {
            return true
        }
        let fm = FileManager.default
        if fm.fileExists(atPath: stdURL.appendingPathComponent("drive_c").path)
            || fm.fileExists(atPath: stdURL.appendingPathComponent("dosdevices").path) {
            return true
        }
        let resolvedPath = stdURL.resolvingSymlinksInPath().standardizedFileURL.path
        return !blockedSystemDirs.contains(path) && !blockedSystemDirs.contains(resolvedPath)
    }

    @MainActor static func pickAndAdd() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.showsHiddenFiles = true
        var types: [UTType] = [.application, .folder, .unixExecutable, .executable]
        if let exe = UTType(filenameExtension: "exe") { types.append(exe) }
        panel.allowedContentTypes = types
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.message = "Chọn ứng dụng, file .exe hoặc thư mục bình (Wine/giả lập) mà Nevikey không gõ tiếng Việt"
        panel.prompt = "Thêm"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls where isAllowedPickedURL(url) {
            let canonical = NevikeyCore.canonicalPath(forPath: url.path)
            if let id = Bundle(url: url)?.bundleIdentifier, !id.isEmpty {
                add(id)
            } else if let wrappedID = NevikeyCore.resolveHostBundleIdentifier(forPath: canonical, resolvedPath: nil), !wrappedID.isEmpty {
                add(wrappedID)
            } else {
                add(canonical)
            }
        }
    }

    static func runningApps() -> [(id: String, name: String)] {
        var seenIDs = Set<String>()
        var seenPaths = Set<String>()
        var result: [(id: String, name: String)] = []

        func register(_ dict: [String: String]) {
            guard let id = dict["id"], !id.isEmpty,
                  let name = dict["name"], !name.isEmpty else { return }
            let idKey = id.lowercased()
            let rawPath = dict["bundlePath"] ?? ""
            let pathKey = rawPath.isEmpty ? "" : NevikeyCore.canonicalPath(forPath: rawPath).lowercased()
            guard seenIDs.insert(idKey).inserted else { return }
            if !pathKey.isEmpty, !seenPaths.insert(pathKey).inserted { return }
            result.append((id, name))
        }

        // 1. Collect running Wine `.exe` targets first so single-game wrappers coalesce cleanly
        let wineApps = NevikeyCore.runningWineApps()
        let coalescedHostPaths = Set(wineApps.compactMap { dict -> String? in
            guard let host = dict["hostAppPath"], !host.isEmpty else { return nil }
            return NevikeyCore.canonicalPath(forPath: host).lowercased()
        })
        for wineApp in wineApps {
            register(wineApp)
        }

        // 2. Collect WindowServer regular apps
        for app in NSWorkspace.shared.runningApplications {
            if app.bundleIdentifier == Bundle.main.bundleIdentifier { continue }
            if let appPath = app.bundleURL?.path,
               coalescedHostPaths.contains(NevikeyCore.canonicalPath(forPath: appPath).lowercased()) {
                continue
            }
            guard app.activationPolicy == .regular,
                  let resolved = NevikeyCore.resolveRunningApp(app) else {
                continue
            }
            if let host = resolved["hostAppPath"], !host.isEmpty,
               coalescedHostPaths.contains(NevikeyCore.canonicalPath(forPath: host).lowercased()) {
                continue
            }
            register(resolved)
        }

        // 3. Collect unbundled WindowServer Steam / raw Mach-O binaries
        for rawApp in NevikeyCore.runningRawExecutableApps() {
            register(rawApp)
        }

        return result.sorted {
            let cmp = $0.name.localizedCaseInsensitiveCompare($1.name)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return $0.id < $1.id
        }
    }

    static func isExcluded(_ candidate: (id: String, name: String), in excludedList: [String]) -> Bool {
        if excludedList.contains(candidate.id) { return true }
        let canCandidate = candidate.id.hasPrefix("/")
            ? NevikeyCore.canonicalPath(forPath: candidate.id).lowercased()
            : (candidate.id.hasPrefix("path:") ? NevikeyCore.canonicalPath(forPath: String(candidate.id.dropFirst(5))).lowercased() : "")
        let candBase = (candidate.id.lowercased().hasSuffix(".exe") || !canCandidate.isEmpty)
            ? ((canCandidate.isEmpty ? candidate.id : canCandidate) as NSString).lastPathComponent.lowercased()
            : ""

        for raw in excludedList {
            let stripped = raw.hasPrefix("path:") ? String(raw.dropFirst(5)) : (raw.hasPrefix("wine:") ? String(raw.dropFirst(5)) : raw)
            if !canCandidate.isEmpty && stripped.hasPrefix("/") {
                if NevikeyCore.canonicalPath(forPath: stripped).lowercased() == canCandidate { return true }
            }
            if !candBase.isEmpty && raw.lowercased().hasSuffix(".exe") {
                let rawNorm = stripped.replacingOccurrences(of: "\\", with: "/").lowercased()
                if !rawNorm.contains("/") && rawNorm == candBase { return true }
                if let resolved = NevikeyCore.resolveMacPath(forWineExe: rawNorm),
                   NevikeyCore.canonicalPath(forPath: resolved).lowercased() == canCandidate {
                    return true
                }
            }
        }
        return false
    }
}
