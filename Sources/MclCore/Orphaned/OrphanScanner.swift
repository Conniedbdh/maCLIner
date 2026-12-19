import Foundation

public struct OrphanItem: Identifiable, Hashable, Sendable {
    public var id: String { url.path }
    public let url: URL
    public let name: String
    public let category: AppFileCategory
    public let size: Int64
    public let isProtected: Bool

    public init(url: URL, size: Int64, isProtected: Bool = false, displayName: String? = nil) {
        self.url = url
        self.name = displayName ?? url.lastPathComponent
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
        let formattedPathName: String
        let formattedTeamId: String?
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
                formattedPathName: app.path.deletingPathExtension().lastPathComponent.pearFormat(),
                formattedTeamId: app.teamIdentifier?.pearFormat(),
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
        let candidates: [(url: URL, displayName: String?)] = await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var found: [(url: URL, displayName: String?)] = []

            for loc in self.locations.reverse.paths where fm.fileExists(atPath: loc) {
                if Task.isCancelled { break }
                guard let entries = try? fm.contentsOfDirectory(atPath: loc) else { continue }
                for entry in entries {
                    if Task.isCancelled { break }
                    let url = URL(fileURLWithPath: loc).appendingPathComponent(entry).standardizedFileURL
                    if self.shouldSkipCandidate(name: entry, url: url) { continue }
                    let displayName = self.resolvedDisplayName(entry: entry, url: url)
                    found.append((url: url, displayName: displayName))
                }
            }
            return found
        }.value

        let sized = await parallelMap(candidates, maxConcurrency: 8) { candidate -> OrphanItem? in
            if Task.isCancelled { return nil }
            let size = totalSizeOnDisk(for: candidate.url)
            let prot = !TrashManager.shared.isSafeToDelete(candidate.url.path)
            return OrphanItem(url: candidate.url, size: size, isProtected: prot, displayName: candidate.displayName)
        }

        return sized.compactMap { $0 }.sorted { $0.size > $1.size }
    }

    private func resolvedDisplayName(entry: String, url: URL) -> String? {
        guard url.deletingLastPathComponent().lastPathComponent == "Containers",
              isUUIDFormatted(entry.pearFormat()) else {
            return nil
        }
        let resolved = url.containerNameByUUID()
        return resolved != entry ? "\(resolved) [UUID]" : nil
    }

    public func shouldSkipCandidate(name: String, url: URL) -> Bool {
        let normPath = url.standardizedFileURL.path.pearFormat()
        if normPath.contains("dsstore") || normPath.contains("daemonnameoridentifierhere") {
            return true
        }
        if SelfProtection.shared.isProtectedPath(url.path) { return true }
        if isSwiftDataDefaultStore(name: name, url: url) { return true }

        // Resolve UUID-named macOS Containers via `.com.apple.containermanagerd.metadata.plist`
        let effectiveName: String
        let rawNormName = name.pearFormat()
        if isUUIDFormatted(rawNormName) {
            if url.deletingLastPathComponent().lastPathComponent == "Containers" {
                let resolvedId = url.containerNameByUUID()
                if resolvedId == name || resolvedId.isEmpty {
                    return true
                }
                effectiveName = resolvedId
            } else {
                return true
            }
        } else {
            effectiveName = name
        }

        if SelfProtection.shared.isProtectedIdentifier(effectiveName) { return true }
        if isSystemOrNativeMacOS(name: effectiveName) { return true }

        let normName = effectiveName.pearFormat()
        if SearchConditions.skipReverse.contains(where: { normName.contains($0) })
            || isRelatedToInstalledApp(name: effectiveName, url: url)
            || isExcludedByConditions(normalizedPath: normPath, normalizedName: normName)
            || isRelatedToInstalledCLIOrBrew(name: effectiveName) {
            return true
        }

        if sensitivity == .strict && isCommonDevRuntime(name: effectiveName) {
            return true
        }

        if sensitivity != .deep && hasGoogleInstalled && isGoogleSharedSDK(name: effectiveName) {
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
        let stem = itemStem(for: name)
        let fStem = stem.pearFormat()
        let normName = name.pearFormat()
        var tokens = Set(itemTokens(for: stem))
        tokens.formUnion(AppPathsFetcher.extractBoundaryTokens(from: name))

        func matchesCandidateName(_ appIdent: String) -> Bool {
            guard !appIdent.isEmpty else { return false }
            if appIdent.count >= 5 {
                return fStem.contains(appIdent) || normName.contains(appIdent)
            }
            if appIdent.count >= 3 {
                return fStem == appIdent || tokens.contains(appIdent)
            }
            return false
        }

        for app in cachedApps {
            if app.formattedBundleId.count >= 5
                && (fStem.contains(app.formattedBundleId) || normName.contains(app.formattedBundleId)) {
                return true
            }
            if matchesCandidateName(app.formattedAppName) {
                return true
            }
            if app.formattedPathName != app.formattedAppName && matchesCandidateName(app.formattedPathName) {
                return true
            }
            if let teamId = app.formattedTeamId, teamId.count >= 5,
               (fStem.contains(teamId) || normName.contains(teamId)) {
                return true
            }
            for ent in app.formattedEntitlements where matchesCandidateName(ent) {
                return true
            }
        }
        return false
    }

    private func isExcludedByConditions(normalizedPath: String, normalizedName: String) -> Bool {
        for cond in conditions {
            guard cachedApps.contains(where: { $0.formattedBundleId == cond.bundleId || $0.formattedBundleId.contains(cond.bundleId) }) else {
                continue
            }
            if cond.include.contains(where: { normalizedName.contains($0) }) { return true }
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
