import AppKit
import Carbon
import Darwin
import IOKit

struct SecureInputBlocker: Equatable {
    let pid: pid_t
    let bundleId: String?
    let name: String
}

/// Detects when macOS Secure Input is held by a stuck background application so Nevikey can alert
/// the user with 1-click Open / Quit actions instead of silently failing to intercept keystrokes.
enum SecureInputMonitor {
    private static let ignoredBundles: Set<String> = [
        "com.apple.loginwindow",
        "com.apple.SecurityAgent",
    ]

    static func classifyBlocker(
        secureEnabled: Bool,
        holderPID: pid_t?,
        selfPID: pid_t,
        frontmostPID: pid_t?,
        bundleID: String?,
        displayName: String?
    ) -> SecureInputBlocker? {
        guard secureEnabled, let pid = holderPID, pid > 0 else { return nil }
        if pid == selfPID || pid == frontmostPID { return nil }
        if let bundleID, ignoredBundles.contains(bundleID) { return nil }

        let resolvedName: String
        if let displayName, !displayName.isEmpty {
            resolvedName = displayName
        } else if let bundleID, !bundleID.isEmpty {
            resolvedName = bundleID
        } else {
            resolvedName = "PID \(pid)"
        }
        return SecureInputBlocker(pid: pid, bundleId: bundleID, name: resolvedName)
    }

    static func readSecureInputPIDFromIOKit() -> pid_t? {
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        guard root != MACH_PORT_NULL else { return nil }
        defer { IOObjectRelease(root) }

        guard let rawUsers = IORegistryEntryCreateCFProperty(root, "IOConsoleUsers" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
              let users = rawUsers as? [[String: Any]] else {
            return nil
        }

        for entry in users {
            if let onConsole = entry["kCGSSessionOnConsoleKey"] as? Bool, onConsole,
               let num = entry["kCGSSessionSecureInputPID"] as? NSNumber {
                let pid = num.int32Value
                if pid > 0 { return pid }
            }
        }
        for entry in users {
            if let num = entry["kCGSSessionSecureInputPID"] as? NSNumber {
                let pid = num.int32Value
                if pid > 0 { return pid }
            }
        }
        return nil
    }

    private static func processName(pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 256)
        let len = proc_name(pid, &buffer, UInt32(buffer.count - 1))
        guard len > 0 else { return nil }
        buffer[buffer.count - 1] = 0
        return String(cString: buffer)
    }

    static func currentBlocker() -> SecureInputBlocker? {
        let enabled = IsSecureEventInputEnabled()
        guard enabled, let holderPID = readSecureInputPIDFromIOKit() else { return nil }

        let app = NSRunningApplication(processIdentifier: holderPID)
        let bundleID = app?.bundleIdentifier
        let name = app?.localizedName ?? processName(pid: holderPID)
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        return classifyBlocker(
            secureEnabled: enabled,
            holderPID: holderPID,
            selfPID: getpid(),
            frontmostPID: frontPID,
            bundleID: bundleID,
            displayName: name
        )
    }
}
