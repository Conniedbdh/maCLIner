import Foundation

public struct BrewPackage: Identifiable, Hashable, Sendable {
    public var id: String { "\(isCask ? "cask" : "formula"):\(name)" }
    public let name: String
    public let displayName: String
    public let description: String
    public let homepage: String
    public let installedVersion: String
    public let latestVersion: String
    public let isCask: Bool
    public let isOutdated: Bool
    public let isPinned: Bool
    public let tap: String
    public let dependencies: [String]
    public let caveats: String?
    public let isInstalled: Bool
    public let isSelfProtected: Bool

    public init(
        name: String,
        displayName: String? = nil,
        description: String = "",
        homepage: String = "",
        installedVersion: String = "",
        latestVersion: String = "",
        isCask: Bool,
        isOutdated: Bool = false,
        isPinned: Bool = false,
        tap: String = "",
        dependencies: [String] = [],
        caveats: String? = nil,
        isInstalled: Bool = true
    ) {
        self.name = name
        self.displayName = (displayName?.isEmpty == false) ? displayName! : name
        self.description = description
        self.homepage = homepage
        self.installedVersion = installedVersion
        self.latestVersion = latestVersion
        self.isCask = isCask
        self.isOutdated = isOutdated
        self.isPinned = isPinned
        self.tap = tap
        self.dependencies = dependencies
        self.caveats = caveats
        self.isInstalled = isInstalled
        self.isSelfProtected = SelfProtection.shared.isProtectedBrewPackage(name)
    }
}

public struct BrewTap: Identifiable, Hashable, Sendable {
    public var id: String { name }
    public let name: String
    public let isOfficial: Bool
    public let isSelfProtected: Bool

    public init(name: String) {
        self.name = name
        self.isOfficial = name.hasPrefix("homebrew/")
        self.isSelfProtected = name.lowercased().contains("maccliner")
    }
}

public struct BrewMaintenanceStatus: Sendable {
    public let brewVersion: String
    public let cacheSize: Int64
    public let analyticsEnabled: Bool
    public let outdatedCount: Int
    public let installedFormulaCount: Int
    public let installedCaskCount: Int

    public static let empty = BrewMaintenanceStatus(
        brewVersion: "Unknown",
        cacheSize: 0,
        analyticsEnabled: false,
        outdatedCount: 0,
        installedFormulaCount: 0,
        installedCaskCount: 0
    )
}

public enum HomebrewService {
    /// Apple Silicon primary location first, with `/usr/local/bin/brew` fallback.
    public static var brewExecutablePath: String? {
        for path in ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"] {
            if FileManager.default.isExecutableFile(atPath: path) {
                return path
            }
        }
        return nil
    }

    public static var isInstalled: Bool {
        brewExecutablePath != nil
    }

    private static var brewEnv: [String: String] {
        var env = ProcessRunner.augmentedEnvironment
        env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        env["HOMEBREW_NO_ENV_HINTS"] = "1"
        env["HOMEBREW_NO_COLOR"] = "1"
        return env
    }

    public static func runBrew(_ args: [String]) async -> ProcessResult {
        guard let brew = brewExecutablePath else {
            return ProcessResult(exitCode: 127, stdout: "", stderr: "Homebrew is not installed")
        }
        return await ProcessRunner.run(executable: brew, arguments: args, environment: brewEnv)
    }

    /// Loads all installed formulae and casks and surfaces any Homebrew CLI error message instead of silently returning empty.
    public static func loadInstalledPackagesDetailed() async -> (packages: [BrewPackage], error: String?) {
        let res = await runBrew(["info", "--json=v2", "--installed"])
        guard res.succeeded else {
            return ([], firstMeaningfulLine(res.combinedOutput) ?? "brew info failed (exit \(res.exitCode))")
        }
        guard let data = res.stdout.data(using: .utf8) else {
            return ([], "Invalid UTF-8 output from brew info")
        }

        let parsed: [BrewPackage]? = await Task.detached(priority: .userInitiated) {
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return nil
            }

            var packages: [BrewPackage] = []

            if let formulae = json["formulae"] as? [[String: Any]] {
                for f in formulae {
                    guard let name = f["name"] as? String else { continue }
                    let desc = (f["desc"] as? String) ?? ""
                    let homepage = (f["homepage"] as? String) ?? ""
                    let tap = (f["tap"] as? String) ?? ""
                    let pinned = (f["pinned"] as? Bool) ?? false
                    let outdated = (f["outdated"] as? Bool) ?? false
                    let caveats = f["caveats"] as? String
                    let deps = (f["dependencies"] as? [String]) ?? []

                    let latest = ((f["versions"] as? [String: Any])?["stable"] as? String) ?? ""
                    let installedArr = (f["installed"] as? [[String: Any]]) ?? []
                    let installedVer = (installedArr.last?["version"] as? String) ?? latest

                    packages.append(BrewPackage(
                        name: name,
                        displayName: name,
                        description: desc,
                        homepage: homepage,
                        installedVersion: installedVer,
                        latestVersion: latest,
                        isCask: false,
                        isOutdated: outdated,
                        isPinned: pinned,
                        tap: tap,
                        dependencies: deps,
                        caveats: caveats,
                        isInstalled: true
                    ))
                }
            }

            if let casks = json["casks"] as? [[String: Any]] {
                for c in casks {
                    guard let token = c["token"] as? String else { continue }
                    let names = (c["name"] as? [String]) ?? []
                    let display = names.first ?? token
                    let desc = (c["desc"] as? String) ?? ""
                    let homepage = (c["homepage"] as? String) ?? ""
                    let tap = (c["tap"] as? String) ?? ""
                    let outdated = (c["outdated"] as? Bool) ?? false
                    let caveats = c["caveats"] as? String
                    let installedVer = (c["installed"] as? String) ?? ""
                    let latest = (c["version"] as? String) ?? installedVer

                    packages.append(BrewPackage(
                        name: token,
                        displayName: display,
                        description: desc,
                        homepage: homepage,
                        installedVersion: installedVer,
                        latestVersion: latest,
                        isCask: true,
                        isOutdated: outdated,
                        isPinned: false,
                        tap: tap,
                        dependencies: [],
                        caveats: caveats,
                        isInstalled: true
                    ))
                }
            }

            return packages.sorted { lhs, rhs in
                if lhs.isOutdated != rhs.isOutdated { return lhs.isOutdated }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
        }.value

        guard let parsed else {
            return ([], "Failed to parse Homebrew package JSON")
        }
        return (parsed, nil)
    }

    /// Searches remote/local Homebrew catalog deterministically by querying formulae and casks in parallel.
    public static func searchCatalog(query: String, installedNames: Set<String>) async -> [BrewPackage] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        async let formulaRes = runBrew(["search", "--formula", "--", trimmed])
        async let caskRes = runBrew(["search", "--cask", "--", trimmed])
        let (fRes, cRes) = await (formulaRes, caskRes)

        var results: [BrewPackage] = []
        if fRes.succeeded {
            results.append(contentsOf: parseTypedSearchOutput(fRes.stdout, isCask: false, installedNames: installedNames))
        }
        if cRes.succeeded {
            results.append(contentsOf: parseTypedSearchOutput(cRes.stdout, isCask: true, installedNames: installedNames))
        }
        return results
    }

    internal static func parseTypedSearchOutput(
        _ output: String,
        isCask: Bool,
        installedNames: Set<String>
    ) -> [BrewPackage] {
        let prefix = isCask ? "cask" : "formula"
        var results: [BrewPackage] = []
        var seen = Set<String>()
        for raw in output.components(separatedBy: .newlines) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  !trimmed.hasPrefix("==>"),
                  !trimmed.hasPrefix("Warning:"),
                  !trimmed.hasPrefix("Error:") else {
                continue
            }
            let name = trimmed.split(maxSplits: 1, whereSeparator: \.isWhitespace).first.map(String.init) ?? trimmed
            guard !name.isEmpty, seen.insert(name).inserted else { continue }
            results.append(BrewPackage(
                name: name,
                isCask: isCask,
                isInstalled: installedNames.contains("\(prefix):\(name)")
            ))
        }
        return results
    }

    internal static func parseSearchCatalogOutput(
        _ output: String,
        installedNames: Set<String>,
        knownCaskNames: Set<String>? = nil
    ) -> [BrewPackage] {
        let rawLines = output.components(separatedBy: .newlines)
        let hasExplicitHeaders = rawLines.contains { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            return t == "==> Formulae" || t == "==> Casks"
        }

        var results: [BrewPackage] = []
        if hasExplicitHeaders {
            var inCasks = false
            for raw in rawLines {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty { continue }
                if trimmed == "==> Formulae" { inCasks = false; continue }
                if trimmed == "==> Casks" { inCasks = true; continue }
                if trimmed.hasPrefix("==>") { continue }
                let name = trimmed.split(maxSplits: 1, whereSeparator: \.isWhitespace).first.map(String.init) ?? trimmed
                guard !name.isEmpty else { continue }
                results.append(BrewPackage(
                    name: name,
                    isCask: inCasks,
                    isInstalled: installedNames.contains("\(inCasks ? "cask" : "formula"):\(name)")
                ))
            }
            return results
        }

        // Piped `brew search` splits Formulae and Casks into two blank-line-separated blocks
        var blocks: [[String]] = []
        var current: [String] = []
        for raw in rawLines {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                if !current.isEmpty {
                    blocks.append(current)
                    current = []
                }
            } else if !trimmed.hasPrefix("==>") {
                current.append(trimmed)
            }
        }
        if !current.isEmpty { blocks.append(current) }

        if blocks.count >= 2 {
            for name in blocks[0] {
                results.append(BrewPackage(name: name, isCask: false, isInstalled: installedNames.contains("formula:\(name)")))
            }
            for name in blocks[1] {
                results.append(BrewPackage(name: name, isCask: true, isInstalled: installedNames.contains("cask:\(name)")))
            }
        } else if let onlyBlock = blocks.first {
            // Single block when only formulae or only casks matched: classify via local Homebrew API cask_names.txt
            let casks = knownCaskNames ?? loadLocalCaskNames()
            for name in onlyBlock {
                let isCask = casks.contains(name)
                results.append(BrewPackage(
                    name: name,
                    isCask: isCask,
                    isInstalled: installedNames.contains("\(isCask ? "cask" : "formula"):\(name)")
                ))
            }
        }
        return results
    }

    private static func loadLocalCaskNames() -> Set<String> {
        let cacheRoot = ProcessInfo.processInfo.environment["HOMEBREW_CACHE"]
            ?? "\(homePath)/Library/Caches/Homebrew"
        let caskNamesPath = "\(cacheRoot)/api/cask_names.txt"
        guard let text = try? String(contentsOfFile: caskNamesPath, encoding: .utf8) else { return [] }
        var names = Set<String>()
        for line in text.split(whereSeparator: \.isNewline) {
            if !line.isEmpty { names.insert(String(line)) }
        }
        return names
    }

    /// Returns true only when non-interactive Homebrew failure output indicates an actual
    /// `sudo`/authentication prompt failure (avoiding false positives from package names or
    /// descriptions containing "password", such as `1Password` or `KeePassXC`).
    public static func requiresInteractiveSudo(output: String) -> Bool {
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let lower = line.lowercased()

            if lower.hasPrefix("sudo:") || lower.hasPrefix("[sudo] password") {
                return true
            }
            if lower.contains("sudo: a terminal is required")
                || lower.contains("sudo: a password is required")
                || lower.contains("sudo: no tty present")
                || (lower.contains("sudo") && lower.contains("askpass"))
            {
                return true
            }
            if line == "Password:" || line.hasPrefix("Password:") || line.hasSuffix("Password:") {
                return true
            }
        }
        return false
    }

    public static func install(package: BrewPackage) async -> (success: Bool, message: String) {
        let args = package.isCask ? ["install", "--cask", "--", package.name] : ["install", "--", package.name]
        let res = await runBrew(args)
        if res.succeeded {
            return (true, "Installed \(package.name)")
        }
        // If cask requires sudo password, fall back to interactive TTY mode
        if package.isCask && requiresInteractiveSudo(output: res.combinedOutput), let brew = brewExecutablePath {
            let code = SudoRunner.shared.runInteractiveInTTY(executable: brew, arguments: args, environment: brewEnv)
            return (code == 0, code == 0 ? "Installed \(package.name)" : "Install failed (exit \(code))")
        }
        return (false, firstMeaningfulLine(res.combinedOutput) ?? "Failed to install \(package.name)")
    }

    public static func uninstall(packages: [BrewPackage]) async -> (success: Bool, message: String) {
        let safe = packages.filter { !$0.isSelfProtected }
        let skipped = packages.count - safe.count
        guard !safe.isEmpty else {
            return (false, skipped > 0 ? "Blocked: cannot uninstall [🔒 self]" : "Nothing selected")
        }

        var errors: [String] = []
        var removed = 0
        for pkg in safe {
            let args = pkg.isCask ? ["uninstall", "--cask", "--", pkg.name] : ["uninstall", "--", pkg.name]
            let res = await runBrew(args)
            if res.succeeded {
                removed += 1
            } else {
                if pkg.isCask && requiresInteractiveSudo(output: res.combinedOutput), let brew = brewExecutablePath {
                    let code = SudoRunner.shared.runInteractiveInTTY(executable: brew, arguments: args, environment: brewEnv)
                    if code == 0 {
                        removed += 1
                    } else {
                        errors.append("\(pkg.name): uninstall failed (exit \(code))")
                    }
                } else {
                    errors.append("\(pkg.name): \(firstMeaningfulLine(res.combinedOutput) ?? "failed")")
                }
            }
        }

        if errors.isEmpty {
            let note = skipped > 0 ? " (skipped \(skipped) self-protected)" : ""
            return (true, "Uninstalled \(removed) package(s)\(note)")
        }
        return (false, errors.joined(separator: "; "))
    }

    public static func upgrade(package: BrewPackage) async -> (success: Bool, message: String) {
        let args = package.isCask ? ["upgrade", "--cask", "--", package.name] : ["upgrade", "--", package.name]
        let res = await runBrew(args)
        if res.succeeded {
            return (true, "Upgraded \(package.name)")
        }
        if package.isCask && requiresInteractiveSudo(output: res.combinedOutput), let brew = brewExecutablePath {
            let code = SudoRunner.shared.runInteractiveInTTY(executable: brew, arguments: args, environment: brewEnv)
            return (code == 0, code == 0 ? "Upgraded \(package.name)" : "Upgrade failed (exit \(code))")
        }
        return (false, firstMeaningfulLine(res.combinedOutput) ?? "Upgrade failed")
    }

    public static func upgradeAll() async -> (success: Bool, message: String) {
        let args = ["upgrade"]
        let res = await runBrew(args)
        if res.succeeded {
            return (true, "All Homebrew packages upgraded")
        }
        if requiresInteractiveSudo(output: res.combinedOutput), let brew = brewExecutablePath {
            let code = SudoRunner.shared.runInteractiveInTTY(executable: brew, arguments: args, environment: brewEnv)
            return (code == 0, code == 0 ? "All Homebrew packages upgraded" : "Upgrade failed (exit \(code))")
        }
        return (false, firstMeaningfulLine(res.combinedOutput) ?? "Upgrade failed")
    }

    public static func togglePin(package: BrewPackage) async -> (success: Bool, message: String) {
        guard !package.isCask else { return (false, "Only formulae can be pinned") }
        let cmd = package.isPinned ? "unpin" : "pin"
        let res = await runBrew([cmd, "--", package.name])
        return (res.succeeded, res.succeeded ? "\(cmd.capitalized)ned \(package.name)" : (firstMeaningfulLine(res.combinedOutput) ?? "Failed"))
    }

    /// Cleans up cask metadata after an app bundle is removed from the Apps tab.
    public static func cleanupCaskMetadata(caskName: String) async {
        guard isInstalled, !SelfProtection.shared.isProtectedBrewPackage(caskName) else { return }
        _ = await runBrew(["uninstall", "--cask", "--force", "--", caskName])
    }

    // MARK: - Taps

    public static func listTaps() async -> [BrewTap] {
        let res = await runBrew(["tap"])
        guard res.succeeded else { return [] }
        return res.stdout
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .sorted()
            .map { BrewTap(name: $0) }
    }

    public static func addTap(_ name: String) async -> (success: Bool, message: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (false, "Tap name cannot be empty") }
        let res = await runBrew(["tap", "--", trimmed])
        return (res.succeeded, res.succeeded ? "Added tap \(trimmed)" : (firstMeaningfulLine(res.combinedOutput) ?? "Failed to add tap"))
    }

    public static func removeTap(_ tap: BrewTap) async -> (success: Bool, message: String) {
        guard !tap.isSelfProtected else { return (false, "Protected tap [🔒 self]") }
        let res = await runBrew(["untap", "--", tap.name])
        return (res.succeeded, res.succeeded ? "Removed tap \(tap.name)" : (firstMeaningfulLine(res.combinedOutput) ?? "Failed to untap"))
    }

    // MARK: - Maintenance (No Auto-Update)

    public struct BrewEnvironmentInfo: Sendable {
        public let brewVersion: String
        public let cacheSize: Int64
        public let analyticsEnabled: Bool

        public init(brewVersion: String, cacheSize: Int64, analyticsEnabled: Bool) {
            self.brewVersion = brewVersion
            self.cacheSize = cacheSize
            self.analyticsEnabled = analyticsEnabled
        }
    }

    public static func fetchMaintenanceEnvironment() async -> BrewEnvironmentInfo {
        async let verRes = runBrew(["--version"])
        async let cacheRes = runBrew(["--cache"])
        async let analyticsRes = runBrew(["analytics", "state"])

        let (v, c, a) = await (verRes, cacheRes, analyticsRes)
        let versionLine = v.stdout.components(separatedBy: .newlines).first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Unknown"
        let cachePath = c.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let cacheSize: Int64 = await Task.detached(priority: .userInitiated) {
            cachePath.isEmpty ? 0 : totalSizeOnDisk(for: URL(fileURLWithPath: cachePath))
        }.value
        let analyticsOn = a.stdout.lowercased().contains("enabled")

        return BrewEnvironmentInfo(
            brewVersion: versionLine,
            cacheSize: cacheSize,
            analyticsEnabled: analyticsOn
        )
    }

    public static func makeMaintenanceStatus(
        env: BrewEnvironmentInfo,
        installed: [BrewPackage]
    ) -> BrewMaintenanceStatus {
        BrewMaintenanceStatus(
            brewVersion: env.brewVersion,
            cacheSize: env.cacheSize,
            analyticsEnabled: env.analyticsEnabled,
            outdatedCount: installed.filter(\.isOutdated).count,
            installedFormulaCount: installed.filter { !$0.isCask }.count,
            installedCaskCount: installed.filter(\.isCask).count
        )
    }

    public static func runMaintenanceAction(_ action: String) async -> (success: Bool, message: String) {
        switch action {
        case "update":
            let res = await runBrew(["update"])
            return (res.succeeded, res.succeeded ? "Homebrew index updated" : (firstMeaningfulLine(res.combinedOutput) ?? "brew update failed"))
        case "cleanup":
            let res = await runBrew(["cleanup", "--prune=all"])
            return (res.succeeded, res.succeeded ? "Homebrew cache cleaned" : (firstMeaningfulLine(res.combinedOutput) ?? "brew cleanup failed"))
        case "autoremove":
            let res = await runBrew(["autoremove"])
            return (res.succeeded, res.succeeded ? "Unused dependencies removed" : (firstMeaningfulLine(res.combinedOutput) ?? "brew autoremove failed"))
        case "doctor":
            let res = await runBrew(["doctor"])
            return (res.succeeded, res.succeeded ? "Your system is ready to brew ✓" : (firstMeaningfulLine(res.combinedOutput) ?? "brew doctor reported warnings"))
        case "analytics_on":
            let res = await runBrew(["analytics", "on"])
            return (res.succeeded, res.succeeded ? "Homebrew analytics enabled" : "Failed to enable analytics")
        case "analytics_off":
            let res = await runBrew(["analytics", "off"])
            return (res.succeeded, res.succeeded ? "Homebrew analytics disabled" : "Failed to disable analytics")
        default:
            return (false, "Unknown maintenance action")
        }
    }

    private static func firstMeaningfulLine(_ output: String) -> String? {
        output
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }
}
