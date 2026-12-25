import Foundation
import Darwin

public enum LaunchServiceType: String, CaseIterable, Sendable {
    case agent = "Agent"
    case daemon = "Daemon"
    case service = "XPC"
    case loginItem = "Login"
}

public enum LaunchServiceLoadState: String, Hashable, Sendable {
    case loaded
    case unloaded
    case disabled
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
    public let isSelfProtected: Bool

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
        self.isSelfProtected = SelfProtection.shared.isProtectedPath(path)
            || SelfProtection.shared.isProtectedIdentifier(label)
        if let loadState {
            self.loadState = loadState
        } else if status == "Disabled" {
            self.loadState = .disabled
        } else if status == "Not Loaded" {
            self.loadState = .unloaded
        } else if status.lowercased().hasPrefix("unknown") {
            self.loadState = .unknown
        } else {
            self.loadState = .loaded
        }
    }

    public var isLoaded: Bool { loadState == .loaded }
    public var isDisabled: Bool { loadState == .disabled }
    public var isLoadStatusUnknown: Bool { loadState == .unknown }
    public var isRunning: Bool { pid != nil }
    public var isSystemProtected: Bool { path.hasPrefix("/System/") || (bundlePath?.hasPrefix("/System/") ?? false) }
    public var isInsideAppBundle: Bool { path.contains(".app/Contents/") }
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
        case .disabled:
            return "DISABLED"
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
        var userDisabled: Set<String> = []
        var systemDisabled: Set<String> = []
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

    /// Toggles a service whose load state was `.unknown` (e.g. root LaunchDaemon when non-interactive sudo failed):
    /// probes actual runtime state via `launchctl list <label>` under sudo, then unloads if loaded or loads if unloaded.
    public static func toggleUnknownService(_ item: LaunchServiceItem) async -> (success: Bool, actionLabel: String, message: String) {
        await Task.detached(priority: .userInitiated) {
            let needsRoot = item.launchctlNeedsRoot
            let domain = needsRoot ? "system" : "gui/\(getuid())"
            let hasFile = !item.path.isEmpty && item.path != "Runtime Only"
            let qPath = shellQuote(item.path)
            let qLabel = shellQuote(item.label)

            let unloadCmd = hasFile
                ? "/bin/launchctl bootout \(domain) \(qPath) 2>&1 || /bin/launchctl unload \(qPath) 2>&1"
                : "/bin/launchctl disable \(domain)/\(qLabel) 2>&1"
            let loadCmd = hasFile
                ? "/bin/launchctl enable \(domain)/\(qLabel) >/dev/null 2>&1 ; (/bin/launchctl bootstrap \(domain) \(qPath) 2>&1 || /bin/launchctl load \(qPath) 2>&1)"
                : "/bin/launchctl enable \(domain)/\(qLabel) 2>&1"

            let combined = """
            if /bin/launchctl list \(qLabel) >/dev/null 2>&1; then
                echo "__MCL_ACTION=Unloading__"
                \(unloadCmd)
            else
                echo "__MCL_ACTION=Loading__"
                \(loadCmd)
            fi
            """
            let res = executeLaunchctl(combined, needsSudo: needsRoot, reason: "Toggle service \(item.label)")
            var actionLabel = "Toggling"
            var cleanLines: [String] = []
            for line in res.1.components(separatedBy: .newlines) {
                if line.hasPrefix("__MCL_ACTION=") && line.hasSuffix("__") {
                    actionLabel = String(line.dropFirst("__MCL_ACTION=".count).dropLast(2))
                } else if !line.isEmpty {
                    cleanLines.append(line)
                }
            }
            return (res.0, actionLabel, cleanLines.joined(separator: "\n"))
        }.value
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
                if item.type == .loginItem {
                    cmd = "/bin/launchctl enable \(domain)/\(qLabel) 2>&1"
                } else if hasFile {
                    let enablePrefix = item.isDisabled ? "/bin/launchctl enable \(domain)/\(qLabel) >/dev/null 2>&1 ; " : ""
                    cmd = "\(enablePrefix)/bin/launchctl bootstrap \(domain) \(qPath) 2>&1 || /bin/launchctl load \(qPath) 2>&1"
                } else {
                    cmd = "/bin/launchctl enable \(domain)/\(qLabel) 2>&1"
                }
            case "unload":
                if item.type == .loginItem {
                    cmd = "/bin/launchctl disable \(domain)/\(qLabel) 2>&1"
                } else if hasFile {
                    cmd = "/bin/launchctl bootout \(domain) \(qPath) 2>&1 || /bin/launchctl unload \(qPath) 2>&1"
                } else {
                    cmd = "/bin/launchctl disable \(domain)/\(qLabel) 2>&1"
                }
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
            let sysDisabledRes = ProcessRunner.runSync(
                executable: "/bin/launchctl",
                arguments: ["print-disabled", "system"],
                environment: ProcessRunner.systemEnvironment
            )
            if sysDisabledRes.succeeded {
                snapshot.systemDisabled = parseLaunchctlDisabledLabels(sysDisabledRes.stdout)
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
        } else {
            // Non-root fallback: `launchctl print system` reports loaded system daemons & PIDs without sudo on macOS
            let printSys = ProcessRunner.runSync(
                executable: "/bin/launchctl",
                arguments: ["print", "system"],
                environment: ProcessRunner.systemEnvironment
            )
            if printSys.succeeded && parseLaunchctlPrintSystem(printSys.stdout, into: &snapshot.system) {
                snapshot.systemQuerySucceeded = true
            }
        }
        let userDisabledRes = ProcessRunner.runSync(
            executable: "/bin/launchctl",
            arguments: ["print-disabled", "gui/\(getuid())"],
            environment: ProcessRunner.systemEnvironment
        )
        if userDisabledRes.succeeded {
            snapshot.userDisabled = parseLaunchctlDisabledLabels(userDisabledRes.stdout)
        }

        let sysDisabledRes = ProcessRunner.runSync(
            executable: "/bin/launchctl",
            arguments: ["print-disabled", "system"],
            environment: ProcessRunner.systemEnvironment
        )
        if sysDisabledRes.succeeded {
            snapshot.systemDisabled = parseLaunchctlDisabledLabels(sysDisabledRes.stdout)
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
            if runtime.systemDisabled.contains(label) {
                return ("Disabled", nil, .disabled)
            }
            if !runtime.systemQuerySucceeded {
                return ("Unknown (sudo)", nil, .unknown)
            }
            return ("Not Loaded", nil, .unloaded)
        } else {
            if let rt = runtime.user[label] ?? runtime.system[label] {
                return (rt.status, rt.pid, .loaded)
            }
            if runtime.userDisabled.contains(label) || runtime.systemDisabled.contains(label) {
                return ("Disabled", nil, .disabled)
            }
            if !runtime.userQuerySucceeded {
                return ("Unknown", nil, .unknown)
            }
            return ("Not Loaded", nil, .unloaded)
        }
    }

    /// Parses `launchctl print-disabled <domain>` output (`"com.example.foo" => disabled` / `=> true`).
    internal static func parseLaunchctlDisabledLabels(_ output: String) -> Set<String> {
        var disabled = Set<String>()
        for rawLine in output.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let arrowRange = trimmed.range(of: "=>") else { continue }
            let rawKey = trimmed[..<arrowRange.lowerBound]
                .trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            let value = trimmed[arrowRange.upperBound...]
                .trimmingCharacters(in: .whitespaces)
                .lowercased()
            guard !rawKey.isEmpty else { continue }
            if value == "disabled" || value == "true" {
                disabled.insert(rawKey)
            }
        }
        return disabled
    }

    internal static func parseLaunchctlListEntries(_ output: String) -> [(label: String, pid: String?, status: String)] {
        var entries: [(label: String, pid: String?, status: String)] = []
        for rawLine in output.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("PID") { continue }

            // `launchctl list` separates columns with tabs (`PID\tStatus\tLabel`), preserving spaces inside Label
            let tabCols = trimmed.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            if tabCols.count == 3 {
                let rawPid = tabCols[0].trimmingCharacters(in: .whitespaces)
                let rawStatus = tabCols[1].trimmingCharacters(in: .whitespaces)
                let label = tabCols[2].trimmingCharacters(in: .whitespaces)
                guard !label.isEmpty else { continue }
                entries.append((label: label, pid: rawPid == "-" ? nil : rawPid, status: rawStatus))
                continue
            }

            // Fallback for space-separated test/mock output: split first two columns, keep remainder as Label
            let parts = trimmed.split(maxSplits: 2, omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count == 3 else { continue }
            let rawPid = String(parts[0])
            let rawStatus = String(parts[1])
            let label = String(parts[2]).trimmingCharacters(in: .whitespaces)
            guard !label.isEmpty else { continue }
            entries.append((label: label, pid: rawPid == "-" ? nil : rawPid, status: rawStatus))
        }
        return entries
    }

    private static func parseLaunchctlList(_ output: String, context: String, into map: inout [String: RuntimeEntry]) {
        for entry in parseLaunchctlListEntries(output) {
            map[entry.label] = RuntimeEntry(pid: entry.pid, status: entry.status, context: context)
        }
    }

    /// Parses the `services = { ... }` section from `launchctl print system` (works without sudo on macOS).
    /// Format per line: `<pid_or_0> <last_exit_or_->\t<label>`
    @discardableResult
    internal static func parseLaunchctlPrintSystemEntries(_ output: String) -> [(label: String, pid: String?, status: String)] {
        var entries: [(label: String, pid: String?, status: String)] = []
        var inServicesBlock = false

        for rawLine in output.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if !inServicesBlock {
                if trimmed == "services = {" {
                    inServicesBlock = true
                }
                continue
            }
            if trimmed == "}" {
                break
            }
            guard !trimmed.isEmpty else { continue }
            // Split on first tab when present to preserve spaces in labels
            if let tabIdx = trimmed.firstIndex(of: "\t") {
                let left = trimmed[..<tabIdx].split(omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
                let label = trimmed[trimmed.index(after: tabIdx)...].trimmingCharacters(in: .whitespaces)
                guard left.count >= 2, !label.isEmpty else { continue }
                let pidToken = String(left[0])
                let statusToken = String(left[1])
                let pid = (pidToken == "0" || pidToken == "-") ? nil : pidToken
                let status = statusToken == "-" ? "0" : statusToken
                entries.append((label: label, pid: pid, status: status))
            } else {
                let parts = trimmed.split(maxSplits: 2, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
                guard parts.count == 3 else { continue }
                let pidToken = String(parts[0])
                let statusToken = String(parts[1])
                let label = String(parts[2]).trimmingCharacters(in: .whitespaces)
                guard !label.isEmpty else { continue }
                let pid = (pidToken == "0" || pidToken == "-") ? nil : pidToken
                let status = statusToken == "-" ? "0" : statusToken
                entries.append((label: label, pid: pid, status: status))
            }
        }
        return entries
    }

    private static func parseLaunchctlPrintSystem(_ output: String, into map: inout [String: RuntimeEntry]) -> Bool {
        let parsed = parseLaunchctlPrintSystemEntries(output)
        guard !parsed.isEmpty else { return false }
        for entry in parsed {
            map[entry.label] = RuntimeEntry(pid: entry.pid, status: entry.status, context: "system")
        }
        return true
    }

    private static func collectSystemLabels() -> Set<String> {
        var labels = Set<String>()
        let fm = FileManager.default
        for dir in ["/System/Library/LaunchAgents", "/System/Library/LaunchDaemons"] {
            guard let files = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for f in files where f.hasSuffix(".plist") {
                let stem = String(f.dropLast(6))
                labels.insert(stem)
                // `com.apple.*` is already skipped unconditionally; avoid parsing hundreds of Apple plists on every scan
                if !f.lowercased().hasPrefix("com.apple.") {
                    let full = "\(dir)/\(f)"
                    if let label = readLabel(at: full) { labels.insert(label) }
                }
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

    private static func collectEmbeddedAppPaths(
        in dirPath: String,
        depth: Int,
        maxDepth: Int,
        into results: inout [String],
        seenPaths: inout Set<String>
    ) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: dirPath) else { return }
        for entry in entries where !entry.hasPrefix(".") {
            let fullPath = (dirPath as NSString).appendingPathComponent(entry)
            let url = URL(fileURLWithPath: fullPath).standardizedFileURL
            if url.isSymlink || url.path.hasPrefix("/System/") { continue }

            let lowerEntry = entry.lowercased()
            if lowerEntry.hasSuffix(".app") {
                if seenPaths.insert(url.path.lowercased()).inserted {
                    results.append(url.path)
                }
            } else if depth < maxDepth {
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: fullPath, isDirectory: &isDir), isDir.boolValue,
                   !lowerEntry.hasSuffix(".bundle"), !lowerEntry.hasSuffix(".framework") {
                    collectEmbeddedAppPaths(in: fullPath, depth: depth + 1, maxDepth: maxDepth, into: &results, seenPaths: &seenPaths)
                }
            }
        }
    }

    private static func scanEmbeddedAppPlists(runtime: RuntimeSnapshot, existingLabels: Set<String>) -> [LaunchServiceItem] {
        let fm = FileManager.default
        var items: [LaunchServiceItem] = []
        var seenLabels = existingLabels
        var appPaths: [String] = []
        var seenAppPaths = Set<String>()

        for base in ConfigStore.shared.current.expandedAppFolders {
            collectEmbeddedAppPaths(in: base, depth: 0, maxDepth: 2, into: &appPaths, seenPaths: &seenAppPaths)
        }

        for appPath in appPaths {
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
                    guard seenLabels.insert(label).inserted else { continue }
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
            // Modern macOS Login Items (`Contents/Library/LoginItems/*.app`)
            let loginItemsDir = "\(appPath)/Contents/Library/LoginItems"
            if let loginApps = try? fm.contentsOfDirectory(atPath: loginItemsDir) {
                for entry in loginApps where !entry.hasPrefix(".") && entry.lowercased().hasSuffix(".app") {
                    let itemPath = "\(loginItemsDir)/\(entry)"
                    guard !isSymlinkAtPath(itemPath) else { continue }
                    let plistPath = "\(itemPath)/Contents/Info.plist"
                    let label = readBundleIdentifier(at: plistPath) ?? String(entry.dropLast(4))
                    guard !label.isEmpty, seenLabels.insert(label).inserted else { continue }
                    let loadInfo = resolveLoadInfo(label: label, type: .loginItem, runtime: runtime)
                    items.append(LaunchServiceItem(
                        label: label,
                        path: itemPath,
                        domain: "user",
                        status: loadInfo.status,
                        pid: loadInfo.pid,
                        type: .loginItem,
                        bundlePath: appPath,
                        loadState: loadInfo.loadState
                    ))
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

    private static func readBundleIdentifier(at plistPath: String) -> String? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: plistPath)),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let bid = (plist["CFBundleIdentifier"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !bid.isEmpty else {
            return nil
        }
        return bid
    }
}
