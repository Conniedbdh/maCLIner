import Foundation
import Darwin

public enum LaunchServiceType: String, CaseIterable, Sendable {
    case agent = "Agent"
    case daemon = "Daemon"
    case service = "XPC"
}

public enum LaunchServiceLoadState: String, Hashable, Sendable {
    case loaded
    case unloaded
    case unknown
}

public struct LaunchServiceItem: Identifiable, Hashable, Sendable {
    public var id: String { "\(label)|\(path)" }
    public let label: String
    public let path: String
    public let domain: String // "user", "global", "system"
    public let status: String // "Not Loaded", "Unknown (sudo)", "0", error code
    public let pid: String?
    public let type: LaunchServiceType
    public let bundlePath: String?
    public let loadState: LaunchServiceLoadState

    public init(
        label: String,
        path: String,
        domain: String,
        status: String,
        pid: String?,
        type: LaunchServiceType,
        bundlePath: String?,
        loadState: LaunchServiceLoadState? = nil
    ) {
        self.label = label
        self.path = path
        self.domain = domain
        self.status = status
        self.pid = pid
        self.type = type
        self.bundlePath = bundlePath
        if let loadState {
            self.loadState = loadState
        } else if status == "Not Loaded" {
            self.loadState = .unloaded
        } else if status.lowercased().hasPrefix("unknown") {
            self.loadState = .unknown
        } else {
            self.loadState = .loaded
        }
    }

    public var isLoaded: Bool { loadState == .loaded }
    public var isLoadStatusUnknown: Bool { loadState == .unknown }
    public var isRunning: Bool { pid != nil }
    public var isSystemProtected: Bool { path.hasPrefix("/System/") || (bundlePath?.hasPrefix("/System/") ?? false) }
    public var isInsideAppBundle: Bool { path.contains(".app/Contents/") }
    public var isSelfProtected: Bool { SelfProtection.shared.isProtectedPath(path) || SelfProtection.shared.isProtectedIdentifier(label) }
    public var canRemove: Bool { !isSystemProtected && !isInsideAppBundle && !isSelfProtected }

    public var launchctlNeedsRoot: Bool {
        type == .daemon || domain == "system" || path.hasPrefix("/Library/LaunchDaemons")
    }

    public var statusSummary: String {
        if let pid { return "RUN (PID \(pid))" }
        switch loadState {
        case .loaded:
            return status == "0" ? "LOADED" : "ERR \(status)"
        case .unloaded:
            return "UNLOADED"
        case .unknown:
            return "UNKNOWN (sudo)"
        }
    }
}

public enum ServiceScanner {
    private struct RuntimeEntry: Sendable {
        let pid: String?
        let status: String
        let context: String
    }

    private struct RuntimeSnapshot: Sendable {
        var user: [String: RuntimeEntry] = [:]
        var system: [String: RuntimeEntry] = [:]
        var userQuerySucceeded: Bool = false
        var systemQuerySucceeded: Bool = false
    }

    public static func scan() async -> [LaunchServiceItem] {
        await Task.detached(priority: .userInitiated) {
            let runtime = fetchRuntimeStatus()
            let systemLabels = collectSystemLabels()

            var items: [LaunchServiceItem] = []
            items += scanPlistDirs(["\(homePath)/Library/LaunchAgents", "/Library/LaunchAgents"], type: .agent, runtime: runtime)
            items += scanPlistDirs(["/Library/LaunchDaemons"], type: .daemon, runtime: runtime)
            items += scanEmbeddedAppPlists(runtime: runtime, existingLabels: Set(items.map(\.label)))
            items += addRuntimeOnlyServices(runtime: runtime, existingLabels: Set(items.map(\.label)), systemLabels: systemLabels)

            // Filter out Apple & SIP-protected system items
            let filtered = items.filter { !$0.label.hasPrefix("com.apple.") && !$0.isSystemProtected }
            return filtered.sorted { $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending }
        }.value
    }

    public static func loadService(_ item: LaunchServiceItem) async -> (success: Bool, message: String) {
        await runServiceAction(item: item, action: "load")
    }

    public static func unloadService(_ item: LaunchServiceItem) async -> (success: Bool, message: String) {
        await runServiceAction(item: item, action: "unload")
    }

    public static func removeService(_ item: LaunchServiceItem) async -> (success: Bool, message: String) {
        guard item.canRemove else {
            return (false, item.isInsideAppBundle ? "Embedded in .app bundle — uninstall the app instead" : "Protected system service")
        }

        return await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let needsRoot = item.launchctlNeedsRoot
            let domain = needsRoot ? "system" : "gui/\(getuid())"
            let hasFile = !item.path.isEmpty && item.path != "Runtime Only" && fm.fileExists(atPath: item.path)
            let qPath = shellQuote(item.path)
            let qLabel = shellQuote(item.label)

            if !hasFile {
                let cmd = "/bin/launchctl bootout \(domain)/\(qLabel) 2>&1 || /bin/launchctl remove \(qLabel) 2>&1"
                return executeLaunchctl(cmd, needsSudo: needsRoot, reason: "Remove service \(item.label)")
            }

            let plistURL = URL(fileURLWithPath: item.path)
            let deleteNeedsRoot = needsRoot || item.domain == "global" || plistURL.isProtected

            // Always attempt bootout/unload for LaunchAgents before trashing the plist
            if !needsRoot {
                _ = executeLaunchctl(
                    "/bin/launchctl bootout \(domain) \(qPath) >/dev/null 2>&1 || /bin/launchctl unload \(qPath) >/dev/null 2>&1 || true",
                    needsSudo: false,
                    reason: nil
                )
            }

            // For root-level LaunchDaemons, ALWAYS attempt bootout inside the privileged preCommand
            // (regardless of whether `sudo -n /bin/launchctl list` succeeded during scan).
            let preCmd: String? = needsRoot
                ? "(/bin/launchctl bootout \(domain) \(qPath) >/dev/null 2>&1 || /bin/launchctl unload \(qPath) >/dev/null 2>&1 || true)"
                : nil

            let res = TrashManager.shared.moveToTrash(
                urls: [plistURL],
                bundleName: "Service-\(item.label)",
                preCommand: preCmd,
                forcePrivileged: deleteNeedsRoot
            )
            if res.success {
                return (true, "Removed \(item.label)")
            }
            return (false, res.error ?? "Failed to remove \(item.label)")
        }.value
    }

    private static func runServiceAction(item: LaunchServiceItem, action: String) async -> (success: Bool, message: String) {
        await Task.detached(priority: .userInitiated) {
            let needsRoot = item.launchctlNeedsRoot
            let domain = needsRoot ? "system" : "gui/\(getuid())"
            let hasFile = !item.path.isEmpty && item.path != "Runtime Only"
            let qPath = shellQuote(item.path)
            let qLabel = shellQuote(item.label)

            let cmd: String
            switch action {
            case "load":
                cmd = hasFile
                    ? "/bin/launchctl bootstrap \(domain) \(qPath) 2>&1 || /bin/launchctl load \(qPath) 2>&1"
                    : "/bin/launchctl enable \(domain)/\(qLabel) 2>&1"
            case "unload":
                cmd = hasFile
                    ? "/bin/launchctl bootout \(domain) \(qPath) 2>&1 || /bin/launchctl unload \(qPath) 2>&1"
                    : "/bin/launchctl disable \(domain)/\(qLabel) 2>&1"
            default:
                return (false, "Unknown action")
            }

            return executeLaunchctl(cmd, needsSudo: needsRoot, reason: "\(action.capitalized) service \(item.label)")
        }.value
    }

    private static func executeLaunchctl(_ command: String, needsSudo: Bool, reason: String?) -> (Bool, String) {
        if needsSudo {
            let res = SudoRunner.shared.runPrivilegedShell(command, reason: reason)
            return (res.success, res.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let res = ProcessRunner.runShellSync(command, environment: ProcessRunner.systemEnvironment)
        return (res.succeeded, res.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: - Scanners

    private static func fetchRuntimeStatus() -> RuntimeSnapshot {
        var snapshot = RuntimeSnapshot()
        if geteuid() == 0 {
            let sys = ProcessRunner.runSync(
                executable: "/bin/launchctl",
                arguments: ["list"],
                environment: ProcessRunner.systemEnvironment
            )
            if sys.succeeded {
                snapshot.systemQuerySucceeded = true
                parseLaunchctlList(sys.stdout, context: "system", into: &snapshot.system)
            }
            return snapshot
        }

        let user = ProcessRunner.runSync(
            executable: "/bin/launchctl",
            arguments: ["list"],
            environment: ProcessRunner.systemEnvironment
        )
        if user.succeeded {
            snapshot.userQuerySucceeded = true
            parseLaunchctlList(user.stdout, context: "user", into: &snapshot.user)
        }

        let sys = ProcessRunner.runSync(
            executable: "/usr/bin/sudo",
            arguments: ["-n", "/bin/launchctl", "list"],
            environment: ProcessRunner.systemEnvironment
        )
        if sys.succeeded {
            snapshot.systemQuerySucceeded = true
            parseLaunchctlList(sys.stdout, context: "system", into: &snapshot.system)
        }
        return snapshot
    }

    private static func resolveLoadInfo(
        label: String,
        type: LaunchServiceType,
        runtime: RuntimeSnapshot
    ) -> (status: String, pid: String?, loadState: LaunchServiceLoadState) {
        if type == .daemon {
            if let rt = runtime.system[label] ?? runtime.user[label] {
                return (rt.status, rt.pid, .loaded)
            }
            if !runtime.systemQuerySucceeded {
                return ("Unknown (sudo)", nil, .unknown)
            }
            return ("Not Loaded", nil, .unloaded)
        } else {
            if let rt = runtime.user[label] ?? runtime.system[label] {
                return (rt.status, rt.pid, .loaded)
            }
            if !runtime.userQuerySucceeded {
                return ("Unknown", nil, .unknown)
            }
            return ("Not Loaded", nil, .unloaded)
        }
    }

    private static func parseLaunchctlList(_ output: String, context: String, into map: inout [String: RuntimeEntry]) {
        for line in output.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("PID") { continue }
            let cols = trimmed.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
            guard cols.count >= 3 else { continue }
            let pid = cols[0] == "-" ? nil : cols[0]
            map[cols[2]] = RuntimeEntry(pid: pid, status: cols[1], context: context)
        }
    }

    private static func collectSystemLabels() -> Set<String> {
        var labels = Set<String>()
        let fm = FileManager.default
        for dir in ["/System/Library/LaunchAgents", "/System/Library/LaunchDaemons"] {
            guard let files = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for f in files where f.hasSuffix(".plist") {
                let full = "\(dir)/\(f)"
                if let label = readLabel(at: full) { labels.insert(label) }
                labels.insert(String(f.dropLast(6)))
            }
        }
        return labels
    }

    private static func scanPlistDirs(_ paths: [String], type: LaunchServiceType, runtime: RuntimeSnapshot) -> [LaunchServiceItem] {
        let fm = FileManager.default
        var items: [LaunchServiceItem] = []

        for dir in paths {
            guard let files = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for f in files where f.hasSuffix(".plist") {
                let full = "\(dir)/\(f)"
                let label = readLabel(at: full) ?? String(f.dropLast(6))
                let loadInfo = resolveLoadInfo(label: label, type: type, runtime: runtime)
                let domain = dir.hasPrefix(homePath) ? "user" : "global"
                items.append(LaunchServiceItem(
                    label: label,
                    path: full,
                    domain: domain,
                    status: loadInfo.status,
                    pid: loadInfo.pid,
                    type: type,
                    bundlePath: nil,
                    loadState: loadInfo.loadState
                ))
            }
        }
        return items
    }

    private static func scanEmbeddedAppPlists(runtime: RuntimeSnapshot, existingLabels: Set<String>) -> [LaunchServiceItem] {
        let fm = FileManager.default
        var items: [LaunchServiceItem] = []

        for base in ConfigStore.shared.current.expandedAppFolders {
            guard let apps = try? fm.contentsOfDirectory(atPath: base) else { continue }
            for app in apps where app.hasSuffix(".app") {
                let appPath = "\(base)/\(app)"
                let subdirs = [
                    "\(appPath)/Contents/Library/LaunchAgents",
                    "\(appPath)/Contents/Library/LaunchDaemons",
                    "\(appPath)/Contents/Resources/LaunchAgents",
                    "\(appPath)/Contents/Resources/LaunchDaemons"
                ]
                for sub in subdirs {
                    guard let files = try? fm.contentsOfDirectory(atPath: sub) else { continue }
                    for f in files where f.hasSuffix(".plist") {
                        let full = "\(sub)/\(f)"
                        let label = readLabel(at: full) ?? String(f.dropLast(6))
                        if existingLabels.contains(label) { continue }
                        let type: LaunchServiceType = sub.contains("LaunchDaemons") ? .daemon : .agent
                        let loadInfo = resolveLoadInfo(label: label, type: type, runtime: runtime)
                        items.append(LaunchServiceItem(
                            label: label,
                            path: full,
                            domain: type == .daemon ? "global" : "user",
                            status: loadInfo.status,
                            pid: loadInfo.pid,
                            type: type,
                            bundlePath: appPath,
                            loadState: loadInfo.loadState
                        ))
                    }
                }
            }
        }
        return items
    }

    private static func addRuntimeOnlyServices(
        runtime: RuntimeSnapshot,
        existingLabels: Set<String>,
        systemLabels: Set<String>
    ) -> [LaunchServiceItem] {
        let skipPrefixes = [
            "com.apple.", "application.", "com.openssh.", "com.vix.cron",
            "org.apache.httpd", "org.cups.", "org.net-snmp.", "org.openldap."
        ]
        var combined = runtime.user
        for (label, entry) in runtime.system {
            combined[label] = entry
        }

        var items: [LaunchServiceItem] = []
        for (label, rt) in combined {
            if existingLabels.contains(label) || systemLabels.contains(label) { continue }
            if skipPrefixes.contains(where: { label.hasPrefix($0) }) { continue }
            let type: LaunchServiceType
            if rt.context == "system" { type = .daemon }
            else if label.contains(".xpc") || label.contains("Service") || label.contains(".helper") { type = .service }
            else { type = .agent }
            items.append(LaunchServiceItem(
                label: label,
                path: "Runtime Only",
                domain: rt.context,
                status: rt.status,
                pid: rt.pid,
                type: type,
                bundlePath: nil,
                loadState: .loaded
            ))
        }
        return items
    }

    private static func readLabel(at path: String) -> String? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let label = plist["Label"] as? String, !label.isEmpty else {
            return nil
        }
        return label
    }
}
