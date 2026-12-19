import Foundation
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

    public init(url: URL, category: AppFileCategory, size: Int64, isProtected: Bool = false) {
        self.url = url
        self.category = category
        self.size = size
        self.isProtected = isProtected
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
        isRestricted: Bool = false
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
    }
}

public enum AppScanner {
    /// Scans configured application folders and returns alphabetically sorted apps.
    public static func scanApps(folders: [String]? = nil) async -> [AppInfo] {
        let targetFolders = folders ?? ConfigStore.shared.current.expandedAppFolders
        let caskTable = buildCaskLookupTable()

        let appURLs: [URL] = await Task.detached(priority: .userInitiated) {
            var urls: [URL] = []
            var seenPaths = Set<String>()
            let fm = FileManager.default

            for folder in targetFolders {
                let expanded = expandTilde(folder)
                guard fm.fileExists(atPath: expanded) else { continue }
                collectApps(in: expanded, depth: 0, maxDepth: 2, into: &urls, seen: &seenPaths)
            }
            return urls
        }.value

        let inspected = await parallelMap(appURLs, maxConcurrency: 8) { url -> AppInfo? in
            if Task.isCancelled { return nil }
            return inspectApp(at: url, caskTable: caskTable)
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

            if entry.hasSuffix(".app") {
                if isExcludedSystemApp(url) || url.isSymlink {
                    continue
                }
                if seen.insert(url.path).inserted {
                    results.append(url)
                }
            } else if depth < maxDepth {
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: fullPath, isDirectory: &isDir), isDir.boolValue, !url.isSymlink {
                    // Don't recurse inside bundles or Utilities system folders unless configured
                    if !entry.hasSuffix(".bundle") && !entry.hasSuffix(".framework") && entry != "Utilities" {
                        collectApps(in: fullPath, depth: depth + 1, maxDepth: maxDepth, into: &results, seen: &seen)
                    }
                }
            }
        }
    }

    private static func isExcludedSystemApp(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return path == "/Applications/Safari.app"
            || path.hasPrefix("/Applications/Safari.app/")
            || path.hasPrefix("/Applications/Utilities/")
            || path.hasPrefix("/System/")
    }

    public static func inspectApp(at url: URL, caskTable: [String: String] = [:]) -> AppInfo? {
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

        let rawName = (infoDict["CFBundleDisplayName"] as? String)
            ?? (infoDict["CFBundleName"] as? String)
            ?? url.deletingPathExtension().lastPathComponent
        let appName = rawName.replacingOccurrences(of: ".app", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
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
        let entitlements = extractEntitlements(for: bundleURL.path)
        let teamId = extractTeamIdentifier(for: bundleURL.path)

        let caskName = caskTable[url.lastPathComponent.lowercased()]
            ?? caskTable[appName.lowercased()]
            ?? (!bundleId.isEmpty ? caskTable[bundleId.lowercased()] : nil)

        let restricted = url.path.hasPrefix("/System/")
            || url.path.contains("/Applications/Safari.app")
            || SelfProtection.shared.isProtectedPath(url.path)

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
            isRestricted: restricted
        )
    }

    /// Fast lookup of installed Homebrew Casks -> app bundle names from `/opt/homebrew/Caskroom` (Apple Silicon).
    public static func buildCaskLookupTable() -> [String: String] {
        var map: [String: String] = [:]
        let fm = FileManager.default
        let caskroomPaths = ["/opt/homebrew/Caskroom", "/usr/local/Caskroom"]

        for root in caskroomPaths {
            guard let casks = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for cask in casks where !cask.hasPrefix(".") {
                let caskDir = "\(root)/\(cask)"
                map[cask.lowercased()] = cask
                guard let versions = try? fm.contentsOfDirectory(atPath: caskDir) else { continue }
                for ver in versions where !ver.hasPrefix(".") {
                    let verDir = "\(caskDir)/\(ver)"
                    guard let items = try? fm.contentsOfDirectory(atPath: verDir) else { continue }
                    for item in items where item.hasSuffix(".app") {
                        map[item.lowercased()] = cask
                        let stripped = String(item.dropLast(4)).lowercased()
                        map[stripped] = cask
                    }
                }
            }
        }
        return map
    }

    public static func extractEntitlements(for appPath: String) -> [String] {
        autoreleasepool {
            let appURL = URL(fileURLWithPath: appPath) as CFURL
            var staticCode: SecStaticCode?
            guard SecStaticCodeCreateWithPath(appURL, [], &staticCode) == errSecSuccess,
                  let code = staticCode else {
                return []
            }

            var info: CFDictionary?
            guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: 1 << 2), &info) == errSecSuccess,
                  let dict = info as? [String: Any],
                  let entitlements = dict[kSecCodeInfoEntitlementsDict as String] as? [String: Any] else {
                return []
            }

            var results: [String] = []
            if let groups = entitlements["com.apple.security.application-groups"] as? [String] {
                results.append(contentsOf: groups)
            }
            if let icloud = entitlements["com.apple.developer.icloud-container-identifiers"] as? [String] {
                results.append(contentsOf: icloud)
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
            return results
        }
    }

    public static func extractTeamIdentifier(for appPath: String) -> String? {
        autoreleasepool {
            let appURL = URL(fileURLWithPath: appPath) as CFURL
            var staticCode: SecStaticCode?
            guard SecStaticCodeCreateWithPath(appURL, [], &staticCode) == errSecSuccess,
                  let code = staticCode else {
                return nil
            }
            var info: CFDictionary?
            guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
                  let dict = info as? [String: Any],
                  let team = dict[kSecCodeInfoTeamIdentifier as String] as? String else {
                return nil
            }
            return team
        }
    }
}
