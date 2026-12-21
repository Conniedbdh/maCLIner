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

    /// Loads all installed formulae and casks in a single fast `brew info --json=v2 --installed` call.
    public static func loadInstalledPackages() async -> [BrewPackage] {
        let res = await runBrew(["info", "--json=v2", "--installed"])
        guard res.succeeded, let data = res.stdout.data(using: .utf8) else {
            return []
        }

        return await Task.detached(priority: .userInitiated) {
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return []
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
    }

    /// Searches remote/local Homebrew catalog via `brew search`.
    public static func searchCatalog(query: String, installedNames: Set<String>) async -> [BrewPackage] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        async let formulaRes = runBrew(["search", "--formula", "--", trimmed])
        async let caskRes = runBrew(["search", "--cask", "--", trimmed])
        let (fRes, cRes) = await (formulaRes, caskRes)

        var results: [BrewPackage] = []
        if fRes.succeeded {
            for line in fRes.stdout.components(separatedBy: .newlines) {
                let name = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, !name.hasPrefix("==>") else { continue }
                results.append(BrewPackage(
                    name: name,
                    isCask: false,
                    isInstalled: installedNames.contains("formula:\(name)")
                ))
            }
        }
        if cRes.succeeded {
            for line in cRes.stdout.components(separatedBy: .newlines) {
                let name = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, !name.hasPrefix("==>") else { continue }
                results.append(BrewPackage(
                    name: name,
                    isCask: true,
                    isInstalled: installedNames.contains("cask:\(name)")
                ))
            }
        }
        return results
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
        let res = await runBrew(["upgrade"])
        return (res.succeeded, res.succeeded ? "All Homebrew packages upgraded" : (firstMeaningfulLine(res.combinedOutput) ?? "Upgrade failed"))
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

    public static func loadMaintenanceStatus(installed: [BrewPackage]) async -> BrewMaintenanceStatus {
        async let verRes = runBrew(["--version"])
        async let cacheRes = runBrew(["--cache"])
        async let analyticsRes = runBrew(["analytics", "state"])

        let (v, c, a) = await (verRes, cacheRes, analyticsRes)
        let versionLine = v.stdout.components(separatedBy: .newlines).first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Unknown"
        let cachePath = c.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let cacheSize = cachePath.isEmpty ? 0 : totalSizeOnDisk(for: URL(fileURLWithPath: cachePath))
        let analyticsOn = a.stdout.lowercased().contains("enabled")

        return BrewMaintenanceStatus(
            brewVersion: versionLine,
            cacheSize: cacheSize,
            analyticsEnabled: analyticsOn,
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
