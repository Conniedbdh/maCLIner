import Foundation

public struct OrphanItem: Identifiable, Hashable, Sendable {
    public var id: String { url.path }
    public let url: URL
    public let name: String
    public let category: AppFileCategory
    public let size: Int64
    public let isProtected: Bool

    public init(url: URL, size: Int64, isProtected: Bool = false) {
        self.url = url
        self.name = url.lastPathComponent
        self.category = AppFileCategory.categorize(url)
        self.size = size
        self.isProtected = isProtected
    }
}

/// Pure Foundation port of Pearcleaner's hardened `ReversePathsSearcher` (`cbb7044` guardrails).
public final class OrphanScanner: Sendable {
    private static let systemExactNames: Set<String> = [
        ".ds_store", ".localized", "nsmb.conf", "tokenbucketratelimiter.plist",
        "tokenbucketratelimiter", "softwareupdate", "softwareupdate.plist",
        "appanalytics", "appanalytics.plist", "pbs.plist", ".globalpreferences.plist",
        "globalpreferences.plist", "loginwindow.plist", "byhost", "managed preferences",
        "printers.conf", "cupsd.conf", "cups", "ssu", "localizationswitcherd",
        "localizationswitcherd.plist", "jetpackresourcebundles"
    ]

    private static let systemPrefixes: [String] = [
        "com.apple.", "group.com.apple.", "system.apple.", "apple.", "org.cups.",
        "nsmb.", "softwareupdate.", "appanalytics.", "tokenbucketratelimiter.",
        "com.openssh.", "com.darwin.", "org.darwin.", "group.is.workflow.", "is.workflow."
    ]

    private static let systemSubsystemStems: Set<String> = [
        "softwareupdate", "softwareupdated", "appanalytics", "tokenbucketratelimiter",
        "osanalytics", "coreanalytics", "coreservices", "launchservices", "iconservices",
        "notificationcenter", "universalaccess", "windowserver", "networkextension",
        "systemconfiguration", "opendirectory", "directoryservice", "powerlog",
        "sysdiagnose", "syspolicyd", "timemachine", "backupd", "mdworker", "mdsync",
        "mdnsresponder", "runningboardd", "biomed", "cloudd", "accountsd", "authkit",
        "calaccessd", "chronod", "commerced", "ctkd", "dataaccess", "duetexpertd",
        "familycircled", "findmy", "helpd", "locationd", "mediaremoted", "mlhostd",
        "nehelper", "nesessionmanager", "nsurlsessiond", "nsurlstoraged", "parsec",
        "passd", "photolibraryd", "rapportd", "routined", "sandboxd", "searchpartyd",
        "securityd", "securityagent", "sharingd", "siriknowledged", "suggestd",
        "symptomsd", "tccd", "thermald", "triald", "trustd", "usernoted", "weatherd",
        "apsd", "bluetoothd", "configd", "corebrightnessd", "coreduetd", "distnoted",
        "fontd", "fontworker", "hidd", "installd", "kextd", "launchd", "logd",
        "notifyd", "opendirectoryd", "powerd", "syslogd", "usbd", "watchdogd",
        "nsmb", "cups", "cfnetwork", "cfpreferences", "screensharing", "systempolicy",
        "ssu", "localizationswitcherd", "jetpackresourcebundles"
    ]

    private static let googleSharedSDKNames: Set<String> = [
        "cctclearcutlogger", "gippseudonymousid", "phtphenotype", "gnpdatastore", "gippersistentcache"
    ]

    private static let swiftDataDefaultStoreFiles: Set<String> = [
        "default.store", "default.store-shm", "default.store-wal"
    ]

    private static let devRuntimePrefixes: [String] = [
        "net.java.", "com.oracle.java.", "org.qt-project.", "com.qtproject.", "org.llvm.",
        "org.python.", "org.nodejs.", "org.freedesktop.", "org.gnu.", "org.gnome.",
        "org.gtk.", "org.xquartz.", "com.xquartz.", "io.modelcontextprotocol.", "com.modelcontextprotocol."
    ]

    private static let devRuntimeTokens: Set<String> = [
        "openjdk", "java", "adoptium", "temurin", "zulu", "corretto", "graalvm",
        "gradle", "maven", "kotlin", "sbt", "qtproject", "gtk", "glib", "freedesktop",
        "fontconfig", "cairo", "pango", "xquartz", "x11", "dbus", "mesa", "vulkan",
        "moltenvk", "zenity", "llvm", "clang", "lldb", "swift", "swiftpm", "rust",
        "rustup", "cargo", "golang", "gopls", "golangci", "cmake", "ninja", "meson",
        "bazel", "nodejs", "node", "npm", "npx", "pnpm", "yarn", "bun", "deno", "nvm",
        "fnm", "volta", "typescript", "tsserver", "eslint", "prettier", "biome", "webpack",
        "vite", "esbuild", "turbo", "playwright", "puppeteer", "electron", "python",
        "python3", "pypi", "pip", "poetry", "pyenv", "conda", "anaconda", "miniconda",
        "uv", "ruff", "mypy", "pytest", "ruby", "rbenv", "rvm", "bundler", "cocoapods",
        "composer", "php", "dotnet", "nuget", "mono", "docker", "podman", "colima",
        "lima", "qemu", "vagrant", "kubectl", "helm", "terraform", "aws", "gcloud",
        "azure", "homebrew", "macports", "nix", "mise", "asdf", "direnv", "starship",
        "tmux", "neovim", "nvim", "git", "gh", "glab", "gpg", "gnupg", "openssh",
        "ffmpeg", "gstreamer", "graphviz", "imagemagick", "modelcontextprotocol", "mcp"
    ]

    private static let genericTokens: Set<String> = [
        "com", "org", "net", "io", "co", "me", "dev", "app", "mac", "osx", "macos",
        "inc", "ltd", "llc", "cli", "gui", "ui", "sdk", "api", "web", "www",
        "helper", "agent", "daemon", "client", "server", "service", "services",
        "plist", "cache", "caches", "data", "logs", "log", "user", "users",
        "main", "core", "base", "kit", "lib", "pro", "lite", "free", "beta",
        "test", "demo", "tmp", "temp", "bin", "run", "conf", "config", "settings",
        "preferences", "support", "application", "savedstate", "default", "store"
    ]

    private struct CachedAppId: Sendable {
        let formattedBundleId: String
        let formattedAppName: String
        let formattedEntitlements: [String]
    }

    private struct InstalledCLIIndex: Sendable {
        let exactNames: Set<String>
        let longFormattedNames: Set<String>
    }

    private let sensitivity: SearchSensitivityLevel
    private let locations: Locations
    private let cachedApps: [CachedAppId]
    private let systemNames: Set<String>
    private let cliIndex: InstalledCLIIndex
    private let hasGoogleInstalled: Bool
    private let conditions: [AppCondition]

    public init(
        installedApps: [AppInfo],
        locations: Locations = Locations(),
        sensitivity: SearchSensitivityLevel? = nil
    ) {
        self.sensitivity = sensitivity ?? ConfigStore.shared.current.searchSensitivity
        self.locations = locations
        self.conditions = SearchConditions.appConditions()
        self.cachedApps = installedApps.map { app in
            CachedAppId(
                formattedBundleId: app.bundleIdentifier.pearFormat(),
                formattedAppName: app.appName.pearFormat(),
                formattedEntitlements: app.entitlements.compactMap {
                    let f = $0.pearFormat()
                    return f.isEmpty ? nil : f
                }
            )
        }
        self.hasGoogleInstalled = installedApps.contains { $0.bundleIdentifier.lowercased().contains("com.google.") }
            || FileManager.default.fileExists(atPath: "\(homePath)/Library/Application Support/Google")
        self.systemNames = Self.buildSystemNames()
        self.cliIndex = Self.buildCLIIndex()
    }

    public func scan() async -> [OrphanItem] {
        await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var results: [OrphanItem] = []

            for loc in self.locations.reverse.paths where fm.fileExists(atPath: loc) {
                if Task.isCancelled { break }
                guard let entries = try? fm.contentsOfDirectory(atPath: loc) else { continue }
                for entry in entries {
                    if Task.isCancelled { break }
                    let url = URL(fileURLWithPath: loc).appendingPathComponent(entry).standardizedFileURL
                    if self.shouldSkipCandidate(name: entry, url: url) { continue }
                    let size = totalSizeOnDisk(for: url)
                    let prot = !TrashManager.shared.isSafeToDelete(url.path)
                    results.append(OrphanItem(url: url, size: size, isProtected: prot))
                }
            }

            return results.sorted { $0.size > $1.size }
        }.value
    }

    public func shouldSkipCandidate(name: String, url: URL) -> Bool {
        let normPath = url.standardizedFileURL.path.pearFormat()
        if normPath.contains("dsstore") || normPath.contains("daemonnameoridentifierhere") {
            return true
        }
        if SelfProtection.shared.isProtectedPath(url.path) { return true }
        if isSystemOrNativeMacOS(name: name) { return true }
        if isSwiftDataDefaultStore(name: name, url: url) { return true }

        let normName = name.pearFormat()
        if isUUIDFormatted(normName)
            || SearchConditions.skipReverse.contains(where: { normName.contains($0) })
            || isRelatedToInstalledApp(name: name, url: url)
            || isExcludedByConditions(normalizedPath: normPath)
            || isRelatedToInstalledCLIOrBrew(name: name) {
            return true
        }

        if sensitivity == .strict && isCommonDevRuntime(name: name) {
            return true
        }

        if sensitivity != .deep && hasGoogleInstalled && isGoogleSharedSDK(name: name) {
            return true
        }

        return false
    }

    private func itemStem(for fileName: String) -> String {
        let lower = fileName.lowercased()
        let suffixes = [
            ".plist", ".savedstate", ".binarycookies", ".conf", ".json", ".xml",
            ".log", ".db", ".sqlite", ".sqlite3", ".sfl", ".sfl2", ".sfl3",
            ".lssharedfilelist", ".lockfile", ".store", ".store-shm", ".store-wal"
        ]
        for s in suffixes where lower.hasSuffix(s) {
            return String(lower.dropLast(s.count))
        }
        return lower
    }

    private func itemTokens(for stem: String) -> [String] {
        stem.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    private func isSystemOrNativeMacOS(name: String) -> Bool {
        let lower = name.lowercased()
        if Self.systemExactNames.contains(lower) { return true }
        if Self.systemPrefixes.contains(where: { lower.hasPrefix($0) }) { return true }

        let stem = itemStem(for: name)
        let fStem = stem.pearFormat()
        if Self.systemSubsystemStems.contains(stem) { return true }
        if systemNames.contains(stem) || systemNames.contains(fStem) { return true }
        if let first = stem.split(separator: ".").first.map(String.init), Self.systemSubsystemStems.contains(first) {
            return true
        }
        return false
    }

    private func isSwiftDataDefaultStore(name: String, url: URL) -> Bool {
        guard Self.swiftDataDefaultStoreFiles.contains(name.lowercased()) else { return false }
        let parent = url.deletingLastPathComponent().standardizedFileURL.path
        return parent == "\(homePath)/Library/Application Support" || parent == "/Library/Application Support"
    }

    private func isGoogleSharedSDK(name: String) -> Bool {
        let stem = itemStem(for: name)
        return Self.googleSharedSDKNames.contains(stem) || Self.googleSharedSDKNames.contains(stem.pearFormat())
    }

    private func isRelatedToInstalledCLIOrBrew(name: String) -> Bool {
        let stem = itemStem(for: name)
        let fStem = stem.pearFormat()
        if cliIndex.exactNames.contains(stem) || cliIndex.exactNames.contains(fStem) { return true }
        for token in itemTokens(for: stem) where token.count >= 3 && !Self.genericTokens.contains(token) {
            if cliIndex.exactNames.contains(token) { return true }
        }
        if fStem.count >= 5 {
            for cliName in cliIndex.longFormattedNames where fStem.contains(cliName) {
                return true
            }
        }
        return false
    }

    private func isCommonDevRuntime(name: String) -> Bool {
        let lower = name.lowercased()
        if Self.devRuntimePrefixes.contains(where: { lower.hasPrefix($0) }) { return true }
        let stem = itemStem(for: name)
        if Self.devRuntimeTokens.contains(stem) || Self.devRuntimeTokens.contains(stem.pearFormat()) { return true }
        return itemTokens(for: stem).contains(where: { Self.devRuntimeTokens.contains($0) })
    }

    private func isRelatedToInstalledApp(name: String, url: URL) -> Bool {
        let normPath = url.path.pearFormat()
        let stem = itemStem(for: name)
        let fStem = stem.pearFormat()
        let tokens = Set(itemTokens(for: stem))

        for app in cachedApps {
            if app.formattedBundleId.count >= 5 && normPath.contains(app.formattedBundleId) {
                return true
            }
            if !app.formattedAppName.isEmpty {
                if app.formattedAppName.count >= 5 && normPath.contains(app.formattedAppName) {
                    return true
                }
                if sensitivity != .deep && app.formattedAppName.count >= 3
                    && (fStem == app.formattedAppName || tokens.contains(app.formattedAppName)) {
                    return true
                }
            }
            for ent in app.formattedEntitlements where ent.count >= 5 && normPath.contains(ent) {
                return true
            }
            if url.path.contains("/Containers/") {
                let containerName = url.containerNameByUUID().pearFormat()
                if app.formattedBundleId.count >= 5 && containerName.contains(app.formattedBundleId) {
                    return true
                }
            }
        }
        return false
    }

    private func isExcludedByConditions(normalizedPath: String) -> Bool {
        for cond in conditions {
            guard cachedApps.contains(where: { $0.formattedBundleId == cond.bundleId || $0.formattedBundleId.contains(cond.bundleId) }) else {
                continue
            }
            if cond.include.contains(where: { normalizedPath.contains($0) }) { return true }
            if cond.includeForce.contains(where: { normalizedPath.contains($0.path.pearFormat()) }) { return true }
        }
        return false
    }

    private func isUUIDFormatted(_ s: String) -> Bool {
        s.count == 32 && s.allSatisfy { $0.isHexDigit }
    }

    private static func buildSystemNames() -> Set<String> {
        var names = Set<String>()
        let fm = FileManager.default
        for dir in ["/System/Applications", "/System/Applications/Utilities"] {
            for e in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where e.hasSuffix(".app") {
                let raw = String(e.dropLast(4)).lowercased()
                if raw.count >= 2 { names.insert(raw); names.insert(raw.pearFormat()) }
            }
        }
        for dir in ["/System/Library/PrivateFrameworks", "/System/Library/Frameworks"] {
            for e in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where e.hasSuffix(".framework") {
                let raw = String(e.dropLast(10)).lowercased()
                if raw.count >= 2 { names.insert(raw); names.insert(raw.pearFormat()) }
            }
        }
        return names
    }

    private static func buildCLIIndex() -> InstalledCLIIndex {
        var exact = Set<String>()
        var long = Set<String>()
        let fm = FileManager.default
        let h = homePath

        let dirs = [
            "/opt/homebrew/Cellar", "/opt/homebrew/Caskroom",
            "/usr/local/Cellar", "/usr/local/Caskroom",
            "/opt/homebrew/bin", "/opt/homebrew/sbin",
            "/usr/local/bin", "/usr/local/sbin",
            "\(h)/.local/bin", "\(h)/.cargo/bin", "\(h)/go/bin",
            "\(h)/.bun/bin", "\(h)/.deno/bin", "\(h)/.npm-global/bin"
        ]

        for dir in dirs {
            guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for entry in entries where !entry.hasPrefix(".") {
                let lower = entry.lowercased()
                let base = lower.split(separator: "@", maxSplits: 1).first.map(String.init) ?? lower
                let fmt = base.pearFormat()
                if base.count >= 2 && !genericTokens.contains(base) { exact.insert(base) }
                if fmt.count >= 2 && !genericTokens.contains(fmt) { exact.insert(fmt) }
                if fmt.count >= 5 && !genericTokens.contains(fmt) { long.insert(fmt) }
            }
        }
        return InstalledCLIIndex(exactNames: exact, longFormattedNames: long)
    }
}
