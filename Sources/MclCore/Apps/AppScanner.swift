import Foundation
import Darwin
import Security

public enum AppFileCategory: String, CaseIterable, Sendable {
    case application = "Application Bundle"
    case preferences = "Preferences"
    case caches = "Caches"
    case applicationSupport = "Application Support"
    case containers = "Containers"
    case logs = "Logs"
    case launchAgents = "Launch Agents & Daemons"
    case savedState = "Saved Application State"
    case internetPlugins = "Internet Plug-Ins"
    case applicationScripts = "Application Scripts"
    case systemFiles = "System Files"
    case userFiles = "User Files"
    case other = "Other"

    public var shortTag: String {
        switch self {
        case .application: return "APP"
        case .preferences: return "PREF"
        case .caches: return "CACHE"
        case .applicationSupport: return "SUPP"
        case .containers: return "CONT"
        case .logs: return "LOG"
        case .launchAgents: return "LAUN"
        case .savedState: return "STAT"
        case .internetPlugins: return "PLUG"
        case .applicationScripts: return "SCRP"
        case .systemFiles: return "SYS"
        case .userFiles: return "USER"
        case .other: return "FILE"
        }
    }

    public var sortOrder: Int {
        Self.allCases.firstIndex(of: self) ?? 100
    }

    public static func categorize(_ url: URL) -> AppFileCategory {
        let path = url.path
        if url.pathExtension == "app" { return .application }
        if path.contains("/Library/Preferences") { return .preferences }
        if path.contains("/Library/Caches") { return .caches }
        if path.contains("/Library/Application Support") { return .applicationSupport }
        if path.contains("/Library/Containers") || path.contains("/Library/Group Containers") { return .containers }
        if path.contains("/Library/Logs") { return .logs }
        if path.contains("/LaunchAgents") || path.contains("/LaunchDaemons") { return .launchAgents }
        if path.contains("/Saved Application State") { return .savedState }
        if path.contains("/Internet Plug-Ins") { return .internetPlugins }
        if path.contains("/Library/Application Scripts") { return .applicationScripts }
        if path.contains("/Library/Extensions") ||
           path.contains("/Library/PrivilegedHelperTools") ||
           path.contains("/private/var/db/receipts") ||
           path.contains("/HTTPStorages") ||
           path.contains("/Library/WebKit") {
            return .systemFiles
        }
        if path.hasPrefix(homePath) && !path.contains("\(homePath)/Applications") {
            return .userFiles
        }
        return .other
    }
}

public struct AppRelatedFile: Identifiable, Hashable, Sendable {
    public var id: String { url.path }
    public let url: URL
    public let category: AppFileCategory
    public let size: Int64
    public let isProtected: Bool
    public let isSelfProtected: Bool
    public let matchReason: String?

    public init(
        url: URL,
        category: AppFileCategory,
        size: Int64,
        isProtected: Bool = false,
        isSelfProtected: Bool = false,
        matchReason: String? = nil
    ) {
        self.url = url
        self.category = category
        self.size = size
        self.isProtected = isProtected
        self.isSelfProtected = isSelfProtected
        self.matchReason = matchReason
    }
}

public struct AppInfo: Identifiable, Hashable, Sendable {
    public var id: String { path.path }
    public let path: URL
    public let bundleIdentifier: String
    public let appName: String
    public let appVersion: String
    public let webApp: Bool
    public let wrapped: Bool
    public let isSystemFolder: Bool
    public let cask: String?
    public let isAppStore: Bool
    public let steam: Bool
    public let bundleSize: Int64
    public let entitlements: [String]
    public let teamIdentifier: String?
    public let isRestricted: Bool
    public let isRunning: Bool

    public init(
        path: URL,
        bundleIdentifier: String,
        appName: String,
        appVersion: String,
        webApp: Bool = false,
        wrapped: Bool = false,
        isSystemFolder: Bool = false,
        cask: String? = nil,
        isAppStore: Bool = false,
        steam: Bool = false,
        bundleSize: Int64 = 0,
        entitlements: [String] = [],
        teamIdentifier: String? = nil,
        isRestricted: Bool = false,
        isRunning: Bool = false
    ) {
        self.path = path
        self.bundleIdentifier = bundleIdentifier
        self.appName = appName
        self.appVersion = appVersion
        self.webApp = webApp
        self.wrapped = wrapped
        self.isSystemFolder = isSystemFolder
        self.cask = cask
        self.isAppStore = isAppStore
        self.steam = steam
        self.bundleSize = bundleSize
        self.entitlements = entitlements
        self.teamIdentifier = teamIdentifier
        self.isRestricted = isRestricted
        self.isRunning = isRunning
    }
}

public enum AppScanner {
    /// Scans configured application folders and returns alphabetically sorted apps.
    public static func scanApps(folders: [String]? = nil) async -> [AppInfo] {
        let targetFolders = folders ?? ConfigStore.shared.current.expandedAppFolders

        let (appURLs, runningSnapshot, caskTable): ([URL], [String], [String: String]) = await Task.detached(priority: .userInitiated) {
            var urls: [URL] = []
            var seenPaths = Set<String>()
            let fm = FileManager.default

            for folder in targetFolders {
                let expanded = expandTilde(folder)
                guard fm.fileExists(atPath: expanded) else { continue }
                collectApps(in: expanded, depth: 0, maxDepth: 2, into: &urls, seen: &seenPaths)
            }
            let running = runningExecutablePaths()
            let casks = buildCaskLookupTable()
            return (urls, running, casks)
        }.value

        let inspected = await parallelMap(appURLs, maxConcurrency: 8) { url -> AppInfo? in
            if Task.isCancelled { return nil }
            return inspectApp(at: url, caskTable: caskTable, runningExecutables: runningSnapshot)
        }

        return inspected
            .compactMap { $0 }
            .sorted { $0.appName.localizedCaseInsensitiveCompare($1.appName) == .orderedAscending }
    }

    private static func collectApps(
        in dirPath: String,
        depth: Int,
        maxDepth: Int,
        into results: inout [URL],
        seen: inout Set<String>
    ) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: dirPath) else { return }

        for entry in entries where !entry.hasPrefix(".") {
            let fullPath = (dirPath as NSString).appendingPathComponent(entry)
            let url = URL(fileURLWithPath: fullPath).standardizedFileURL

            if entry.lowercased().hasSuffix(".app") {
                if isExcludedSystemApp(url) || url.isSymlink {
                    continue
                }
                if seen.insert(url.path).inserted {
                    results.append(url)
                }
            } else if depth < maxDepth {
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: fullPath, isDirectory: &isDir), isDir.boolValue, !url.isSymlink {
                    let lowerEntry = entry.lowercased()
                    // Don't recurse inside bundles or Utilities system folders unless configured
                    if !lowerEntry.hasSuffix(".bundle") && !lowerEntry.hasSuffix(".framework") && entry != "Utilities" {
                        collectApps(in: fullPath, depth: depth + 1, maxDepth: maxDepth, into: &results, seen: &seen)
                    }
                }
            }
        }
    }

    /// Resolves the user-facing display name for an `.app` bundle, matching Finder by preferring
    /// the `.app` bundle filename on disk (e.g. `Visual Studio Code` instead of `Info.plist`'s short `Code`),
    /// falling back to `CFBundleDisplayName` and `CFBundleName`.
    public static func resolveDisplayAppName(infoDict: [String: Any], bundleURL: URL) -> String {
        func clean(_ raw: String?) -> String? {
            guard let raw else { return nil }
            var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.lowercased().hasSuffix(".app") {
                s = String(s.dropLast(4)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return s.isEmpty ? nil : s
        }

        if let bundleFileName = clean(bundleURL.deletingPathExtension().lastPathComponent) {
            return bundleFileName
        }
        if let displayName = clean(infoDict["CFBundleDisplayName"] as? String) {
            return displayName
        }
        return clean(infoDict["CFBundleName"] as? String) ?? ""
    }

    private static func isExcludedSystemApp(_ url: URL) -> Bool {
        let lower = url.standardizedFileURL.path.lowercased()
        return lower == "/applications/safari.app"
            || lower.hasPrefix("/applications/safari.app/")
            || lower.hasPrefix("/applications/utilities/")
            || lower.hasPrefix("/system/")
    }

    public static func inspectApp(
        at url: URL,
        caskTable: [String: String] = [:],
        runningExecutables: [String]? = nil
    ) -> AppInfo? {
        let fm = FileManager.default
        let isWrapped = fm.fileExists(atPath: url.appendingPathComponent("Wrapper").path)
        let bundleURL: URL
        if isWrapped,
           let wrapperContents = try? fm.contentsOfDirectory(at: url.appendingPathComponent("Wrapper"), includingPropertiesForKeys: nil),
           let innerApp = wrapperContents.first(where: { $0.pathExtension == "app" }) {
            bundleURL = innerApp
        } else {
            bundleURL = url
        }

        let infoPlistURL = bundleURL.appendingPathComponent("Contents/Info.plist")
        let fallbackPlistURL = bundleURL.appendingPathComponent("Info.plist")
        let infoDict = (NSDictionary(contentsOf: infoPlistURL) as? [String: Any])
            ?? (NSDictionary(contentsOf: fallbackPlistURL) as? [String: Any])
            ?? [:]

        let appName = resolveDisplayAppName(infoDict: infoDict, bundleURL: url)
        guard !appName.isEmpty else { return nil }

        let bundleId = (infoDict["CFBundleIdentifier"] as? String) ?? ""
        let shortVer = (infoDict["CFBundleShortVersionString"] as? String) ?? ""
        let buildVer = (infoDict["CFBundleVersion"] as? String) ?? ""
        let version = shortVer.isEmpty ? buildVer : shortVer

        let webApp = (infoDict["LSTemplateApplication"] as? Bool ?? false)
            || ((infoDict["CFBundleExecutable"] as? String) == "app_mode_loader")
        let isAppStore = fm.fileExists(atPath: bundleURL.appendingPathComponent("Contents/_MASReceipt/receipt").path)
            || fm.fileExists(atPath: url.appendingPathComponent("Wrapper/iTunesMetadata.plist").path)
        let isSteam = fm.fileExists(atPath: url.appendingPathComponent("Contents/MacOS/run.sh").path)

        let size = totalSizeOnDisk(for: url)
        let signing = extractSigningMetadata(for: bundleURL.path)
        let entitlements = signing.entitlements
        let teamId = signing.teamIdentifier

        let caskName = caskTable[url.lastPathComponent.lowercased()]
            ?? caskTable[appName.lowercased()]
            ?? (!bundleId.isEmpty ? caskTable[bundleId.lowercased()] : nil)

        let restricted = url.path.hasPrefix("/System/")
            || url.path.contains("/Applications/Safari.app")
            || SelfProtection.shared.isProtectedPath(url.path)
        let running = runningExecutables.map {
            isAppRunning(bundlePath: url.path, runningExecutables: $0)
        } ?? false

        return AppInfo(
            path: url,
            bundleIdentifier: bundleId,
            appName: appName,
            appVersion: version,
            webApp: webApp,
            wrapped: isWrapped,
            isSystemFolder: !url.path.hasPrefix(homePath),
            cask: caskName,
            isAppStore: isAppStore,
            steam: isSteam,
            bundleSize: size,
            entitlements: entitlements,
            teamIdentifier: teamId,
            isRestricted: restricted,
            isRunning: running
        )
    }

    /// Fast lookup of installed Homebrew Casks -> app bundle names from `/opt/homebrew/Caskroom` (Apple Silicon)
    /// and `/usr/local/Caskroom`, reading both direct `.app` bundles and `.metadata` cask manifests.
    public static func buildCaskLookupTable() -> [String: String] {
        var map: [String: String] = [:]
        let fm = FileManager.default
        let caskroomPaths = ["/opt/homebrew/Caskroom", "/usr/local/Caskroom"]

        func registerAppName(_ rawAppName: String, for cask: String) {
            let trimmed = rawAppName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let leaf = (trimmed as NSString).lastPathComponent
            guard leaf.lowercased().hasSuffix(".app") else { return }
            map[leaf.lowercased()] = cask
            let stripped = String(leaf.dropLast(4)).lowercased()
            if !stripped.isEmpty {
                map[stripped] = cask
            }
        }

        for root in caskroomPaths {
            guard let casks = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for cask in casks where !cask.hasPrefix(".") {
                let caskDir = "\(root)/\(cask)"
                map[cask.lowercased()] = cask

                // 1. Direct `.app` bundles still inside version dirs (e.g. symlinked or unmoved casks)
                if let versions = try? fm.contentsOfDirectory(atPath: caskDir) {
                    for ver in versions where !ver.hasPrefix(".") {
                        let verDir = "\(caskDir)/\(ver)"
                        guard let items = try? fm.contentsOfDirectory(atPath: verDir) else { continue }
                        for item in items where item.lowercased().hasSuffix(".app") {
                            registerAppName(item, for: cask)
                        }
                    }
                }

                // 2. `.metadata/<ver>/<ts>/Casks/<cask>.{json,rb}` manifests (Homebrew moves `.app` into /Applications)
                let metadataDir = "\(caskDir)/.metadata"
                if let metaVersions = try? fm.contentsOfDirectory(atPath: metadataDir) {
                    for ver in metaVersions where !ver.hasPrefix(".") {
                        let verMetaDir = "\(metadataDir)/\(ver)"
                        guard let timestamps = try? fm.contentsOfDirectory(atPath: verMetaDir) else { continue }
                        for ts in timestamps.sorted().reversed() where !ts.hasPrefix(".") {
                            let casksMetaDir = "\(verMetaDir)/\(ts)/Casks"
                            guard let manifestFiles = try? fm.contentsOfDirectory(atPath: casksMetaDir) else { continue }
                            for mf in manifestFiles where !mf.hasPrefix(".") {
                                let mfPath = "\(casksMetaDir)/\(mf)"
                                let lowerMF = mf.lowercased()
                                if lowerMF.hasSuffix(".json") {
                                    for appArtifact in parseCaskMetadataJSONApps(atPath: mfPath) {
                                        registerAppName(appArtifact, for: cask)
                                    }
                                } else if lowerMF.hasSuffix(".rb") {
                                    for appArtifact in parseCaskMetadataRubyApps(atPath: mfPath) {
                                        registerAppName(appArtifact, for: cask)
                                    }
                                }
                            }
                            break
                        }
                    }
                }
            }
        }
        return map
    }

    /// Extracts `.app` artifact filenames (e.g. `"Visual Studio Code.app"`) from a Homebrew Cask `.json` metadata file.
    public static func parseCaskMetadataJSONApps(atPath path: String) -> [String] {
        guard isNonDatalessRegularFile(atPath: path),
              let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let artifacts = root["artifacts"] as? [Any] else {
            return []
        }
        return extractAppArtifactsFromJSON(artifacts)
    }

    /// Parses Homebrew Cask JSON `artifacts` arrays into `.app` target names.
    public static func extractAppArtifactsFromJSON(_ artifacts: [Any]) -> [String] {
        var apps: [String] = []
        for entry in artifacts {
            guard let dict = entry as? [String: Any], let appEntries = dict["app"] as? [Any] else { continue }
            var primary: String? = nil
            var target: String? = nil
            for item in appEntries {
                if let str = item as? String, str.lowercased().hasSuffix(".app") {
                    if primary == nil { primary = str }
                } else if let opts = item as? [String: Any], let tgt = opts["target"] as? String {
                    target = tgt
                }
            }
            if let t = target, t.lowercased().hasSuffix(".app") {
                apps.append(t)
            }
            if let p = primary {
                apps.append(p)
            }
        }
        return apps
    }

    /// Extracts `.app` artifact filenames from a Homebrew Cask `.rb` metadata file (e.g. `app "Google Chrome.app"`).
    public static func parseCaskMetadataRubyApps(atPath path: String) -> [String] {
        guard isNonDatalessRegularFile(atPath: path),
              let text = try? String(contentsOfFile: path, encoding: .utf8) else {
            return []
        }
        return extractAppArtifactsFromRuby(text)
    }

    private static let rubyCaskAppRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?:^|\s)app\s+["']([^"']+\.app)["'](?:\s*,\s*target:\s*["']([^"']+\.app)["'])?"#,
        options: [.anchorsMatchLines, .caseInsensitive]
    )

    public static func extractAppArtifactsFromRuby(_ content: String) -> [String] {
        var apps: [String] = []
        guard let regex = rubyCaskAppRegex else {
            return []
        }
        let ns = content as NSString
        let matches = regex.matches(in: content, range: NSRange(location: 0, length: ns.length))
        for match in matches {
            if match.range(at: 2).location != NSNotFound {
                apps.append(ns.substring(with: match.range(at: 2)))
            }
            if match.range(at: 1).location != NSNotFound {
                apps.append(ns.substring(with: match.range(at: 1)))
            }
        }
        return apps
    }

    /// Single-pass Security signing extraction returning both entitlements (plus `Contents/MacOS` executables)
    /// and `TeamIdentifier` without invoking `SecCodeCopySigningInformation` twice.
    public static func extractSigningMetadata(for appPath: String) -> (entitlements: [String], teamIdentifier: String?) {
        autoreleasepool {
            var results: [String] = []
            var teamId: String? = nil

            let appURL = URL(fileURLWithPath: appPath) as CFURL
            var staticCode: SecStaticCode?
            if SecStaticCodeCreateWithPath(appURL, [], &staticCode) == errSecSuccess,
               let code = staticCode {
                var info: CFDictionary?
                if SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
                   let dict = info as? [String: Any] {
                    if let team = dict[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty {
                        teamId = team
                    }
                    if let entitlements = dict[kSecCodeInfoEntitlementsDict as String] as? [String: Any] {
                        if let groups = entitlements["com.apple.security.application-groups"] as? [String] {
                            results.append(contentsOf: groups)
                        }
                        if let icloud = entitlements["com.apple.developer.icloud-container-identifiers"] as? [String] {
                            results.append(contentsOf: icloud)
                        }
                    }
                }
            }

            let excludedNames: Set<String> = [
                "crashhandler", "crash handler", "electron", "applet", "droplet",
                "helper", "agent", "daemon", "service", "launcher", "updater",
                "installer", "uninstaller", "runner", "worker", "server", "client",
                "python", "python3", "node", "nodejs", "ruby", "perl", "java",
                "swift", "bash", "zsh", "ffmpeg", "ffprobe", "curl", "rsync",
                "git", "ssh", "scp", "sqlite3", "openssl", "chrome", "chromium",
                "cefhelper", "plugin", "extension", "monitor", "watchdog", "main",
                "login", "loginhelper", "autoupdate", "sparkle", "sentry"
            ]
            let excludedExtensions: Set<String> = [
                "sh", "py", "dylib", "so", "node", "plist", "json", "txt",
                "dat", "pak", "nib", "icns", "png", "svg", "xml", "conf"
            ]
            let macosPath = URL(fileURLWithPath: appPath).appendingPathComponent("Contents/MacOS")
            if let files = try? FileManager.default.contentsOfDirectory(atPath: macosPath.path) {
                for file in files where !file.hasPrefix(".") && file.count >= 5 {
                    let lower = file.lowercased()
                    let ext = (lower as NSString).pathExtension
                    if !ext.isEmpty && excludedExtensions.contains(ext) { continue }
                    if !excludedNames.contains(lower) && !excludedNames.contains(file.pearFormat()) && !results.contains(file) {
                        results.append(file)
                    }
                }
            }
            return (results, teamId)
        }
    }

    public static func extractEntitlements(for appPath: String) -> [String] {
        extractSigningMetadata(for: appPath).entitlements
    }

    /// Lightweight read-only inventory of `.app` bundles in reference-only folders such as
    /// `/Applications/Utilities`. Used by `OrphanScanner` so installed utility apps are never
    /// flagged as orphans, without exposing them as uninstallable apps in the `Apps` tab.
    public static func scanReferenceApps(in folders: [String] = ["/Applications/Utilities"]) -> [AppInfo] {
        let fm = FileManager.default
        var appURLs: [URL] = []
        var seenPaths = Set<String>()

        for folder in folders {
            let expanded = expandTilde(folder)
            guard fm.fileExists(atPath: expanded) else { continue }
            collectReferenceApps(in: expanded, depth: 0, maxDepth: 2, into: &appURLs, seen: &seenPaths)
        }

        return appURLs.compactMap { inspectReferenceApp(at: $0) }
    }

    private static func collectReferenceApps(
        in dirPath: String,
        depth: Int,
        maxDepth: Int,
        into results: inout [URL],
        seen: inout Set<String>
    ) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: dirPath) else { return }

        for entry in entries where !entry.hasPrefix(".") {
            let fullPath = (dirPath as NSString).appendingPathComponent(entry)
            let url = URL(fileURLWithPath: fullPath).standardizedFileURL
            if url.path.hasPrefix("/System/") || url.isSymlink {
                continue
            }

            let lowerEntry = entry.lowercased()
            if lowerEntry.hasSuffix(".app") {
                if seen.insert(url.path).inserted {
                    results.append(url)
                }
            } else if depth < maxDepth {
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: fullPath, isDirectory: &isDir), isDir.boolValue {
                    if !lowerEntry.hasSuffix(".bundle") && !lowerEntry.hasSuffix(".framework") {
                        collectReferenceApps(in: fullPath, depth: depth + 1, maxDepth: maxDepth, into: &results, seen: &seen)
                    }
                }
            }
        }
    }

    public static func inspectReferenceApp(at url: URL) -> AppInfo? {
        let fm = FileManager.default
        let isWrapped = fm.fileExists(atPath: url.appendingPathComponent("Wrapper").path)
        let bundleURL: URL
        if isWrapped,
           let wrapperContents = try? fm.contentsOfDirectory(at: url.appendingPathComponent("Wrapper"), includingPropertiesForKeys: nil),
           let innerApp = wrapperContents.first(where: { $0.pathExtension == "app" }) {
            bundleURL = innerApp
        } else {
            bundleURL = url
        }

        let infoPlistURL = bundleURL.appendingPathComponent("Contents/Info.plist")
        let fallbackPlistURL = bundleURL.appendingPathComponent("Info.plist")
        let infoDict = (NSDictionary(contentsOf: infoPlistURL) as? [String: Any])
            ?? (NSDictionary(contentsOf: fallbackPlistURL) as? [String: Any])
            ?? [:]

        let appName = resolveDisplayAppName(infoDict: infoDict, bundleURL: url)
        guard !appName.isEmpty else { return nil }

        let bundleId = (infoDict["CFBundleIdentifier"] as? String) ?? ""
        let shortVer = (infoDict["CFBundleShortVersionString"] as? String) ?? ""
        let buildVer = (infoDict["CFBundleVersion"] as? String) ?? ""
        let version = shortVer.isEmpty ? buildVer : shortVer

        let signing = extractSigningMetadata(for: bundleURL.path)
        var extraIdentifiers: [String] = []
        var seenExtra = Set<String>()
        for ent in signing.entitlements {
            if seenExtra.insert(ent.lowercased()).inserted {
                extraIdentifiers.append(ent)
            }
        }
        if let executable = infoDict["CFBundleExecutable"] as? String,
           executable.count >= 5,
           seenExtra.insert(executable.lowercased()).inserted {
            extraIdentifiers.append(executable)
        }
        for embeddedId in extractEmbeddedBundleIdentifiers(in: url) {
            if seenExtra.insert(embeddedId.lowercased()).inserted {
                extraIdentifiers.append(embeddedId)
            }
        }

        return AppInfo(
            path: url,
            bundleIdentifier: bundleId,
            appName: appName,
            appVersion: version,
            wrapped: isWrapped,
            isSystemFolder: !url.path.hasPrefix(homePath),
            bundleSize: 0,
            entitlements: extraIdentifiers,
            teamIdentifier: signing.teamIdentifier,
            isRestricted: true
        )
    }

    // MARK: - Running Process Detection, Graceful Termination & LaunchService Bootout

    /// Returns a snapshot of all currently running executable paths via `/bin/ps -axo comm=`.
    /// Single-column output avoids macOS 120-character column truncation.
    public static func runningExecutablePaths() -> [String] {
        let result = ProcessRunner.runSync(
            executable: "/bin/ps",
            arguments: ["-axo", "comm="],
            environment: ProcessRunner.systemEnvironment
        )
        guard result.succeeded else { return [] }
        return result.stdout
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Returns `true` if any running executable belongs to `bundlePath` (case-insensitive for APFS).
    public static func isAppRunning(bundlePath: String, runningExecutables: [String]? = nil) -> Bool {
        let prefixes = normalizedBundlePrefixes(for: bundlePath)
        guard !prefixes.isEmpty else { return false }
        let executables = runningExecutables ?? runningExecutablePaths()
        for exec in executables {
            if matchesBundlePrefixes(exec, prefixes: prefixes) {
                return true
            }
        }
        return false
    }

    /// Sends `SIGTERM` to all running processes inside `bundlePath` and waits (polling `kill(pid, 0)`)
    /// up to `timeout` seconds so apps cleanly flush SQLite/plist state before trashing.
    public static func terminateRunningAppAndWait(bundlePath: String, timeout: TimeInterval = 2.5) {
        let trimmed = bundlePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let expanded = expandTilde(trimmed)
        let normalized = normalizeAbsolutePath(expanded)
            ?? URL(fileURLWithPath: expanded).standardizedFileURL.path
        guard !normalized.isEmpty, normalized != "/", normalized.lowercased().hasSuffix(".app") else {
            return
        }

        let prefixes = macOSPathVariantsLowercased(normalized).map { $0 + "/" }
        let selfPid = getpid()
        var matchingPids = Set<pid_t>()

        // 1. Primary discovery via Darwin proc_listallpids + proc_pidpath
        let bufferSize = proc_listallpids(nil, 0)
        if bufferSize > 0 {
            var pids = [pid_t](repeating: 0, count: Int(bufferSize) + 64)
            let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
            if count > 0 {
                let limit = min(Int(count), pids.count)
                var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
                for i in 0..<limit {
                    let pid = pids[i]
                    guard pid > 1, pid != selfPid else { continue }
                    let len = proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count))
                    if len > 0 {
                        let bytes = pathBuf.prefix(Int(len)).map { UInt8(bitPattern: $0) }
                        if let execPath = String(bytes: bytes, encoding: .utf8),
                           matchesBundlePrefixes(execPath, prefixes: prefixes) {
                            matchingPids.insert(pid)
                        }
                    }
                }
            }
        }

        // 2. Cross-check via /bin/ps -axww -o pid=,comm= for any processes missed by proc_pidpath
        let psResult = ProcessRunner.runSync(
            executable: "/bin/ps",
            arguments: ["-axww", "-o", "pid=,comm="],
            environment: ProcessRunner.systemEnvironment
        )
        if psResult.succeeded {
            for rawLine in psResult.stdout.split(whereSeparator: \.isNewline) {
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                guard let splitIdx = line.firstIndex(where: { $0 == " " || $0 == "\t" }) else { continue }
                guard let pid = pid_t(line[..<splitIdx]), pid > 1, pid != selfPid else { continue }
                let execPath = line[splitIdx...].trimmingCharacters(in: .whitespaces)
                if matchesBundlePrefixes(execPath, prefixes: prefixes) {
                    matchingPids.insert(pid)
                }
            }
        }

        var sentPids: [pid_t] = []
        for pid in matchingPids where pid > 1 && pid != selfPid {
            if kill(pid, SIGTERM) == 0 {
                sentPids.append(pid)
            }
        }
        guard !sentPids.isEmpty else { return }

        let deadline = Date().addingTimeInterval(max(0, timeout))
        while Date() < deadline {
            let anyAlive = sentPids.contains { kill($0, 0) == 0 }
            if !anyAlive {
                return
            }
            usleep(75_000)
        }
    }

    // MARK: - Embedded App Extensions & Hard-Timeout Spotlight Inventory

    /// Extracts `CFBundleIdentifier` values from embedded `.appex`, `.xpc`, `.systemextension`,
    /// and login-item `.app` bundles inside an application bundle.
    public static func extractEmbeddedBundleIdentifiers(in appURL: URL) -> [String] {
        let fm = FileManager.default
        let bundleURL: URL
        let wrapperDir = appURL.appendingPathComponent("Wrapper")
        if fm.fileExists(atPath: wrapperDir.path),
           let wrapperContents = try? fm.contentsOfDirectory(at: wrapperDir, includingPropertiesForKeys: nil),
           let innerApp = wrapperContents.first(where: { $0.pathExtension.lowercased() == "app" }) {
            bundleURL = innerApp
        } else {
            bundleURL = appURL
        }

        let slots: [(subpath: String, extensions: Set<String>)] = [
            ("Contents/PlugIns", ["appex", "xpc", "app"]),
            ("Contents/XPCServices", ["xpc"]),
            ("Contents/Library/SystemExtensions", ["systemextension"]),
            ("Contents/Library/LoginItems", ["app", "appex"]),
            ("PlugIns", ["appex"])
        ]

        var ids: [String] = []
        var seen = Set<String>()

        for slot in slots {
            let dirURL = bundleURL.appendingPathComponent(slot.subpath)
            guard let entries = try? fm.contentsOfDirectory(atPath: dirURL.path) else { continue }
            for entry in entries where !entry.hasPrefix(".") {
                let ext = (entry as NSString).pathExtension.lowercased()
                guard slot.extensions.contains(ext) else { continue }
                let itemURL = dirURL.appendingPathComponent(entry)
                if itemURL.isSymlink { continue }
                let plistCandidates = [
                    itemURL.appendingPathComponent("Contents/Info.plist"),
                    itemURL.appendingPathComponent("Info.plist")
                ]
                for plistURL in plistCandidates {
                    guard isNonDatalessRegularFile(atPath: plistURL.path),
                          let dict = NSDictionary(contentsOf: plistURL) as? [String: Any],
                          let rawBid = (dict["CFBundleIdentifier"] as? String)?
                              .trimmingCharacters(in: .whitespacesAndNewlines),
                          !rawBid.isEmpty else {
                        continue
                    }
                    if seen.insert(rawBid.lowercased()).inserted {
                        ids.append(rawBid)
                    }
                    break
                }
            }
        }
        return ids
    }

    private final class LockedDataBox: @unchecked Sendable {
        private let lock = NSLock()
        private var storage = Data()

        func set(_ data: Data) {
            lock.lock()
            storage = data
            lock.unlock()
        }

        func get() -> Data {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
    }

    /// Discovers `.app` bundles via Spotlight `mdfind` with a strict hard timeout.
    /// Terminates (`SIGTERM` + `SIGKILL` fallback) and returns `[]` immediately on timeout.
    public static func discoverMDfindAppPaths(
        timeoutSeconds: Double = 2.0,
        executable: String = "/usr/bin/mdfind",
        arguments: [String] = ["kMDItemContentTypeTree == 'com.apple.application-bundle'"]
    ) -> [String] {
        let effectiveTimeout = max(0.05, timeoutSeconds)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = ProcessRunner.systemEnvironment

        let outPipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice

        let exitSemaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            exitSemaphore.signal()
        }

        do {
            try process.run()
        } catch {
            return []
        }

        let pid = process.processIdentifier
        let outBox = LockedDataBox()
        let readGroup = DispatchGroup()

        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            outBox.set((try? outPipe.fileHandleForReading.readToEnd()) ?? Data())
            readGroup.leave()
        }

        let waitResult = exitSemaphore.wait(timeout: .now() + effectiveTimeout)
        if waitResult == .timedOut {
            if process.isRunning {
                process.terminate()
                if exitSemaphore.wait(timeout: .now() + 0.1) == .timedOut,
                   process.isRunning,
                   pid > 1, pid != getpid() {
                    kill(pid, SIGKILL)
                }
            }
            return []
        }

        _ = readGroup.wait(timeout: .now() + 0.5)
        guard process.terminationStatus == 0,
              let output = String(data: outBox.get(), encoding: .utf8) else {
            return []
        }

        return filterMDfindAppPaths(output)
    }

    /// Filters newline-delimited `mdfind` output to existing non-symlink `.app` bundles,
    /// excluding Trash (`/.Trash/`, `/.Trashes/`) and Time Machine (`/Volumes/*/Backups.backupdb`) paths.
    public static func filterMDfindAppPaths(_ rawOutput: String) -> [String] {
        let fm = FileManager.default
        var results: [String] = []
        var seen = Set<String>()

        for rawLine in rawOutput.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let normalized = normalizeAbsolutePath(trimmed) else {
                continue
            }
            let lower = normalized.lowercased()
            guard lower.hasSuffix(".app") else { continue }
            if lower.contains("/.trash/") || lower.hasSuffix("/.trash")
                || lower.contains("/.trashes/") || lower.hasSuffix("/.trashes")
                || lower.contains("/backups.backupdb/") || lower.hasSuffix("/backups.backupdb") {
                continue
            }
            guard !isSymlinkAtPath(normalized) else { continue }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: normalized, isDirectory: &isDir), isDir.boolValue else {
                continue
            }
            if seen.insert(lower).inserted {
                results.append(normalized)
            }
        }
        return results
    }

    private static func normalizedBundlePrefixes(for bundlePath: String) -> [String] {
        let trimmed = bundlePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let expanded = expandTilde(trimmed)
        let normalized = normalizeAbsolutePath(expanded)
            ?? URL(fileURLWithPath: expanded).standardizedFileURL.path
        guard !normalized.isEmpty, normalized != "/" else { return [] }
        return macOSPathVariantsLowercased(normalized).map { $0 + "/" }
    }

    private static func matchesBundlePrefixes(_ rawExecPath: String, prefixes: [String]) -> Bool {
        let trimmed = rawExecPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let lower = trimmed.lowercased()
        if prefixes.contains(where: { lower.hasPrefix($0) }) {
            return true
        }
        if lower.hasPrefix("/system/volumes/data/") || lower.hasPrefix("/private/") {
            let variants = macOSPathVariantsLowercased(trimmed)
            return variants.contains { variant in
                prefixes.contains { variant.hasPrefix($0) }
            }
        }
        return false
    }
}

public struct SteamAppManifest: Hashable, Sendable {
    public let appId: String
    public let name: String
    public let installDir: String

    public init(appId: String, name: String, installDir: String) {
        self.appId = appId
        self.name = name
        self.installDir = installDir
    }
}

public struct SteamGameInfo: Hashable, Sendable {
    public let appId: String?
    public let name: String
    public let installDir: String
    public let installPath: URL
    public let bundleIdentifiers: [String]
    public let bundleNames: [String]
    public let executableNames: [String]
    public let companies: [String]

    public init(
        appId: String? = nil,
        name: String,
        installDir: String,
        installPath: URL,
        bundleIdentifiers: [String] = [],
        bundleNames: [String] = [],
        executableNames: [String] = [],
        companies: [String] = []
    ) {
        self.appId = appId
        self.name = name
        self.installDir = installDir
        self.installPath = installPath
        self.bundleIdentifiers = bundleIdentifiers
        self.bundleNames = bundleNames
        self.executableNames = executableNames
        self.companies = companies
    }
}

/// Discovers installed Steam games across the default macOS Steam library and all mounted
/// external libraries configured in `libraryfolders.vdf`, including `.app` bundle metadata
/// inside `steamapps/common/` and Unity/studio naming patterns.
public enum SteamLibraryScanner {
    public static var defaultSteamLibraryPath: String {
        "\(homePath)/Library/Application Support/Steam"
    }

    public static var defaultLibraryFoldersVDFPath: String {
        "\(defaultSteamLibraryPath)/steamapps/libraryfolders.vdf"
    }

    private enum VDFToken {
        case string(String)
        case openBrace
        case closeBrace
    }

    private static let ignoredCompanyNames: Set<String> = [
        "defaultcompany", "company", "mycompany", "developer", "publisher",
        "studio", "studios", "games", "game", "interactive", "entertainment",
        "software", "digital", "inc", "llc", "ltd", "corp"
    ]

    private static let reverseDNSTLDs: Set<String> = [
        "com", "org", "net", "io", "co", "me", "dev", "app", "gg", "tv",
        "games", "studio", "eu", "uk", "de", "fr", "jp", "se", "pl",
        "ca", "au", "ch", "nl", "fi", "no", "ru", "cn", "kr", "tw", "us"
    ]

    /// Parses Valve KeyValues `libraryfolders.vdf` content and extracts all library root paths
    /// (supporting both modern nested `"path"` entries and legacy numeric-key entries, as well as
    /// escaped characters and spaces).
    public static func parseLibraryFoldersVDF(_ content: String) -> [String] {
        let tokens = tokenizeVDF(content)
        var paths: [String] = []
        var seen = Set<String>()
        var depth = 0
        var i = 0

        while i < tokens.count {
            switch tokens[i] {
            case .openBrace:
                depth += 1
                i += 1
            case .closeBrace:
                depth = max(0, depth - 1)
                i += 1
            case .string(let key):
                if i + 1 < tokens.count {
                    switch tokens[i + 1] {
                    case .openBrace:
                        i += 1
                    case .string(let value):
                        let lowerKey = key.lowercased()
                        let isPathEntry = (depth >= 1 && lowerKey == "path")
                            || (depth == 1 && !key.isEmpty && key.allSatisfy(\.isNumber) && (value.hasPrefix("/") || value.hasPrefix("~/")))
                        if isPathEntry {
                            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                            if trimmed.hasPrefix("/") || trimmed.hasPrefix("~/") {
                                let expanded = expandTilde(trimmed)
                                let standardized = URL(fileURLWithPath: expanded).standardizedFileURL.path
                                if !standardized.isEmpty && seen.insert(standardized.lowercased()).inserted {
                                    paths.append(standardized)
                                }
                            }
                        }
                        i += 2
                    case .closeBrace:
                        i += 1
                    }
                } else {
                    i += 1
                }
            }
        }
        return paths
    }

    /// Parses a Steam `appmanifest_<appid>.acf` file and extracts top-level `appid`, `name`, and `installdir`.
    public static func parseAppManifestACF(_ content: String) -> SteamAppManifest? {
        let tokens = tokenizeVDF(content)
        var depth = 0
        var i = 0
        var appId = ""
        var name = ""
        var installDir = ""

        while i < tokens.count {
            switch tokens[i] {
            case .openBrace:
                depth += 1
                i += 1
            case .closeBrace:
                depth = max(0, depth - 1)
                i += 1
            case .string(let key):
                if i + 1 < tokens.count {
                    switch tokens[i + 1] {
                    case .openBrace:
                        i += 1
                    case .string(let value):
                        if depth == 1 {
                            switch key.lowercased() {
                            case "appid":
                                appId = value.trimmingCharacters(in: .whitespacesAndNewlines)
                            case "name":
                                name = value.trimmingCharacters(in: .whitespacesAndNewlines)
                            case "installdir":
                                installDir = value.trimmingCharacters(in: .whitespacesAndNewlines)
                            default:
                                break
                            }
                        }
                        i += 2
                    case .closeBrace:
                        i += 1
                    }
                } else {
                    i += 1
                }
            }
        }

        guard !appId.isEmpty, (!name.isEmpty || !installDir.isEmpty) else {
            return nil
        }
        return SteamAppManifest(
            appId: appId,
            name: name.isEmpty ? installDir : name,
            installDir: installDir.isEmpty ? name : installDir
        )
    }

    /// Extracts developer/company names from Unity bundle IDs (`unity.<Company>.<Game>`),
    /// reverse-DNS bundle IDs (`com.<company>.<game>`), and `"<Game> by <Company>"` titles.
    public static func extractCompanies(fromBundleIds bundleIds: [String], names: [String]) -> [String] {
        var companies: [String] = []
        var seen = Set<String>()

        func addCompany(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let formatted = trimmed.pearFormat()
            guard trimmed.count >= 3, formatted.count >= 3 else { return }
            guard !ignoredCompanyNames.contains(formatted),
                  !AppPathsFetcher.sharedMultiAppVendors.contains(formatted),
                  !AppPathsFetcher.genericNameStopwords.contains(formatted) else {
                return
            }
            if seen.insert(formatted).inserted {
                companies.append(trimmed)
            }
        }

        for bundleId in bundleIds {
            let trimmed = bundleId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let lower = trimmed.lowercased()
            if lower.hasPrefix("unity.") {
                let parts = trimmed.split(separator: ".", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
                if parts.count >= 3 {
                    addCompany(parts[1])
                    if let byCompany = extractCompanyFromByClause(parts[2]) {
                        addCompany(byCompany)
                    }
                } else if parts.count == 2 {
                    if let byCompany = extractCompanyFromByClause(parts[1]) {
                        addCompany(byCompany)
                    }
                }
            } else {
                let parts = trimmed.components(separatedBy: ".")
                if parts.count >= 3, reverseDNSTLDs.contains(parts[0].lowercased()), parts[1].count >= 4 {
                    addCompany(parts[1])
                }
            }
        }

        for name in names {
            if let byCompany = extractCompanyFromByClause(name) {
                addCompany(byCompany)
            }
        }

        return companies
    }

    /// Extracts extra product/game name variants from Unity bundle IDs (`unity.<Company>.<Game>`)
    /// and `"<Game> by <Company>"` strings.
    public static func extractProductNames(fromBundleIds bundleIds: [String], names: [String]) -> [String] {
        var products: [String] = []
        var seen = Set<String>()

        func addProduct(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            if seen.insert(trimmed.lowercased()).inserted {
                products.append(trimmed)
            }
        }

        for bundleId in bundleIds {
            let trimmed = bundleId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.lowercased().hasPrefix("unity.") else { continue }
            let parts = trimmed.split(separator: ".", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            if parts.count >= 3 {
                addProduct(parts[2])
                if let beforeBy = extractTitleBeforeByClause(parts[2]) {
                    addProduct(beforeBy)
                }
            } else if parts.count == 2 {
                addProduct(parts[1])
                if let beforeBy = extractTitleBeforeByClause(parts[1]) {
                    addProduct(beforeBy)
                }
            }
        }

        for name in names {
            if let beforeBy = extractTitleBeforeByClause(name) {
                addProduct(beforeBy)
            }
        }

        return products
    }

    /// Discovers all mounted Steam library root paths from `libraryfolders.vdf` plus the default
    /// Steam library path. Unmounted external volumes and non-existent paths are skipped cleanly.
    public static func discoverLibraryPaths(
        vdfPath: String? = nil,
        defaultLibraryPath: String? = nil
    ) -> [String] {
        let defaultRoot = URL(fileURLWithPath: expandTilde(defaultLibraryPath ?? defaultSteamLibraryPath))
            .standardizedFileURL.path
        let resolvedVDF = expandTilde(vdfPath ?? "\(defaultRoot)/steamapps/libraryfolders.vdf")

        var candidates: [String] = [defaultRoot]
        if let vdfContent = readSmallNonDatalessTextFile(atPath: resolvedVDF) {
            candidates.append(contentsOf: parseLibraryFoldersVDF(vdfContent))
        }

        var mounted: [String] = []
        var seen = Set<String>()
        for candidate in candidates {
            let stdPath = URL(fileURLWithPath: candidate).standardizedFileURL.path
            guard seen.insert(stdPath.lowercased()).inserted else { continue }
            if isMountedSteamLibrary(stdPath) {
                mounted.append(stdPath)
            }
        }
        return mounted
    }

    /// Scans a single Steam library root (containing `steamapps/`) and returns all installed games.
    public static func scanLibrary(at libraryPath: String) -> [SteamGameInfo] {
        let fm = FileManager.default
        let stdLib = URL(fileURLWithPath: expandTilde(libraryPath)).standardizedFileURL.path
        let steamappsPath = (stdLib as NSString).appendingPathComponent("steamapps")
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: steamappsPath, isDirectory: &isDir), isDir.boolValue else {
            return []
        }

        // 1. Parse all appmanifest_*.acf files in steamapps/
        var manifestsByInstallDir: [String: SteamAppManifest] = [:]
        var manifestOrder: [SteamAppManifest] = []
        if let entries = try? fm.contentsOfDirectory(atPath: steamappsPath) {
            for entry in entries where entry.hasPrefix("appmanifest_") && entry.hasSuffix(".acf") {
                let acfPath = (steamappsPath as NSString).appendingPathComponent(entry)
                guard let text = readSmallNonDatalessTextFile(atPath: acfPath),
                      let manifest = parseAppManifestACF(text) else {
                    continue
                }
                manifestsByInstallDir[manifest.installDir.lowercased()] = manifest
                manifestOrder.append(manifest)
            }
        }

        var games: [SteamGameInfo] = []
        var consumedManifestDirs = Set<String>()

        // 2. Scan steamapps/common/*/ and discover .app bundles up to depth 2
        let commonPath = (steamappsPath as NSString).appendingPathComponent("common")
        var commonIsDir: ObjCBool = false
        if fm.fileExists(atPath: commonPath, isDirectory: &commonIsDir), commonIsDir.boolValue,
           let commonEntries = try? fm.contentsOfDirectory(atPath: commonPath) {
            for entry in commonEntries where !entry.hasPrefix(".") {
                let entryPath = (commonPath as NSString).appendingPathComponent(entry)
                var entryIsDir: ObjCBool = false
                guard fm.fileExists(atPath: entryPath, isDirectory: &entryIsDir), entryIsDir.boolValue else {
                    continue
                }

                let installDirName = entry.hasSuffix(".app") ? String(entry.dropLast(4)) : entry
                let manifest = manifestsByInstallDir[entry.lowercased()]
                    ?? manifestsByInstallDir[installDirName.lowercased()]
                if let manifest {
                    consumedManifestDirs.insert(manifest.installDir.lowercased())
                }

                let entryURL = URL(fileURLWithPath: entryPath).standardizedFileURL
                let bundleMetadata = collectBundleMetadata(inGameDir: entryURL, maxDepth: 2)
                let gameName = manifest?.name ?? bundleMetadata.bundleNames.first ?? installDirName
                let allNames = deduplicateStrings([gameName, installDirName] + bundleMetadata.bundleNames)
                let companies = extractCompanies(fromBundleIds: bundleMetadata.bundleIds, names: allNames)

                games.append(SteamGameInfo(
                    appId: manifest?.appId,
                    name: gameName,
                    installDir: manifest?.installDir ?? installDirName,
                    installPath: entryURL,
                    bundleIdentifiers: bundleMetadata.bundleIds,
                    bundleNames: bundleMetadata.bundleNames,
                    executableNames: bundleMetadata.executableNames,
                    companies: companies
                ))
            }
        }

        // 3. Include any appmanifest_*.acf entries whose common/ folder was absent or differently named
        for manifest in manifestOrder where !consumedManifestDirs.contains(manifest.installDir.lowercased()) {
            let installURL = URL(fileURLWithPath: commonPath)
                .appendingPathComponent(manifest.installDir)
                .standardizedFileURL
            let companies = extractCompanies(fromBundleIds: [], names: [manifest.name, manifest.installDir])
            games.append(SteamGameInfo(
                appId: manifest.appId,
                name: manifest.name,
                installDir: manifest.installDir,
                installPath: installURL,
                bundleIdentifiers: [],
                bundleNames: [],
                executableNames: [],
                companies: companies
            ))
        }

        return games.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Discovers all installed Steam games across all mounted Steam libraries.
    public static func discoverInstalledGames(
        vdfPath: String? = nil,
        defaultLibraryPath: String? = nil
    ) -> [SteamGameInfo] {
        let libraries = discoverLibraryPaths(vdfPath: vdfPath, defaultLibraryPath: defaultLibraryPath)
        var allGames: [SteamGameInfo] = []
        var seenPaths = Set<String>()
        for library in libraries {
            for game in scanLibrary(at: library) {
                let key = game.installPath.standardizedFileURL.path.lowercased()
                if seenPaths.insert(key).inserted {
                    allGames.append(game)
                }
            }
        }
        return allGames
    }

    // MARK: - Private Steam Helpers

    private struct BundleMetadata {
        var bundleIds: [String] = []
        var bundleNames: [String] = []
        var executableNames: [String] = []
    }

    private static func collectBundleMetadata(inGameDir dirURL: URL, maxDepth: Int) -> BundleMetadata {
        var bundleIds: [String] = []
        var bundleNames: [String] = []
        var executableNames: [String] = []
        var visitedAppPaths = Set<String>()

        func inspectPlist(at bundleURL: URL) {
            let stdPath = bundleURL.standardizedFileURL.path
            guard visitedAppPaths.insert(stdPath).inserted else { return }

            let infoPlist = bundleURL.appendingPathComponent("Contents/Info.plist")
            let fallbackPlist = bundleURL.appendingPathComponent("Info.plist")
            let plistURL = FileManager.default.fileExists(atPath: infoPlist.path) ? infoPlist : fallbackPlist
            guard isNonDatalessRegularFile(atPath: plistURL.path),
                  let dict = NSDictionary(contentsOf: plistURL) as? [String: Any] else {
                if bundleURL.pathExtension.lowercased() == "app" {
                    let stem = bundleURL.deletingPathExtension().lastPathComponent
                    if !stem.isEmpty { bundleNames.append(stem) }
                }
                return
            }

            if let bid = (dict["CFBundleIdentifier"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !bid.isEmpty {
                bundleIds.append(bid)
            }
            for key in ["CFBundleDisplayName", "CFBundleName"] {
                if let val = (dict[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !val.isEmpty {
                    bundleNames.append(val)
                }
            }
            if bundleURL.pathExtension.lowercased() == "app" {
                let stem = bundleURL.deletingPathExtension().lastPathComponent
                if !stem.isEmpty { bundleNames.append(stem) }
            }
            if let exec = (dict["CFBundleExecutable"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !exec.isEmpty {
                executableNames.append(exec)
            }
        }

        func walk(_ currentURL: URL, depth: Int) {
            let fm = FileManager.default
            if currentURL.pathExtension.lowercased() == "app" {
                inspectPlist(at: currentURL)
                return
            }
            if fm.fileExists(atPath: currentURL.appendingPathComponent("Contents/Info.plist").path) {
                inspectPlist(at: currentURL)
            }
            guard depth < maxDepth else { return }
            guard let entries = try? fm.contentsOfDirectory(atPath: currentURL.path) else { return }
            for entry in entries where !entry.hasPrefix(".") {
                let childURL = currentURL.appendingPathComponent(entry).standardizedFileURL
                if childURL.isSymlink { continue }
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: childURL.path, isDirectory: &isDir), isDir.boolValue else {
                    continue
                }
                let lowerEntry = entry.lowercased()
                if lowerEntry.hasSuffix(".app") {
                    inspectPlist(at: childURL)
                } else if !lowerEntry.hasSuffix(".bundle") && !lowerEntry.hasSuffix(".framework") {
                    walk(childURL, depth: depth + 1)
                }
            }
        }

        walk(dirURL, depth: 0)
        return BundleMetadata(
            bundleIds: deduplicateStrings(bundleIds),
            bundleNames: deduplicateStrings(bundleNames),
            executableNames: deduplicateStrings(executableNames)
        )
    }

    private static func isMountedSteamLibrary(_ libraryPath: String) -> Bool {
        let fm = FileManager.default
        if libraryPath.hasPrefix("/Volumes/") {
            let comps = libraryPath.split(separator: "/")
            guard comps.count >= 2 else { return false }
            let volumeRoot = "/Volumes/\(comps[1])"
            var volIsDir: ObjCBool = false
            guard fm.fileExists(atPath: volumeRoot, isDirectory: &volIsDir), volIsDir.boolValue else {
                return false
            }
        }
        let steamappsPath = (libraryPath as NSString).appendingPathComponent("steamapps")
        var isDir: ObjCBool = false
        return fm.fileExists(atPath: steamappsPath, isDirectory: &isDir) && isDir.boolValue
    }

    private static func readSmallNonDatalessTextFile(atPath path: String, maxBytes: Int64 = 4 * 1024 * 1024) -> String? {
        let info = regularNonDatalessFileInfo(atPath: path, followSymlinks: true)
        guard info.isRegular, info.size > 0 && info.size <= maxBytes else { return nil }
        return try? String(contentsOfFile: path, encoding: .utf8)
    }

    private static func extractCompanyFromByClause(_ text: String) -> String? {
        guard let range = text.range(of: " by ", options: [.caseInsensitive, .backwards]) else {
            return nil
        }
        let company = String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return company.count >= 4 ? company : nil
    }

    private static func extractTitleBeforeByClause(_ text: String) -> String? {
        guard let range = text.range(of: " by ", options: [.caseInsensitive, .backwards]) else {
            return nil
        }
        let title = String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        return title.count >= 3 ? title : nil
    }

    private static func deduplicateStrings(_ items: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in items {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if seen.insert(trimmed.lowercased()).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    private static func tokenizeVDF(_ content: String) -> [VDFToken] {
        var tokens: [VDFToken] = []
        let chars = Array(content)
        var i = 0
        let count = chars.count

        while i < count {
            let ch = chars[i]
            if ch.isWhitespace {
                i += 1
                continue
            }
            if ch == "/", i + 1 < count, chars[i + 1] == "/" {
                i += 2
                while i < count && chars[i] != "\n" && chars[i] != "\r" {
                    i += 1
                }
                continue
            }
            if ch == "{" {
                tokens.append(.openBrace)
                i += 1
                continue
            }
            if ch == "}" {
                tokens.append(.closeBrace)
                i += 1
                continue
            }
            if ch == "\"" {
                i += 1
                var value = ""
                while i < count {
                    let c = chars[i]
                    if c == "\\", i + 1 < count {
                        let next = chars[i + 1]
                        switch next {
                        case "\\": value.append("\\")
                        case "\"": value.append("\"")
                        case "n": value.append("\n")
                        case "t": value.append("\t")
                        case "r": value.append("\r")
                        case "/": value.append("/")
                        default:
                            value.append("\\")
                            value.append(next)
                        }
                        i += 2
                    } else if c == "\"" {
                        i += 1
                        break
                    } else {
                        value.append(c)
                        i += 1
                    }
                }
                tokens.append(.string(value))
                continue
            }
            var unquoted = ""
            while i < count && !chars[i].isWhitespace && chars[i] != "{" && chars[i] != "}" && chars[i] != "\"" {
                unquoted.append(chars[i])
                i += 1
            }
            if !unquoted.isEmpty {
                tokens.append(.string(unquoted))
            }
        }
        return tokens
    }
}
