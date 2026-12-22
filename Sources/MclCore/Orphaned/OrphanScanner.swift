import Foundation

public struct OrphanItem: Identifiable, Hashable, Sendable {
    public var id: String { url.path }
    public let url: URL
    public let name: String
    public let category: AppFileCategory
    public let size: Int64
    public let isProtected: Bool
    public let isSelfProtected: Bool
    public let matchReason: String?

    public init(
        url: URL,
        size: Int64,
        isProtected: Bool = false,
        isSelfProtected: Bool = false,
        displayName: String? = nil,
        matchReason: String? = nil
    ) {
        self.url = url
        self.name = displayName ?? url.lastPathComponent
        self.category = AppFileCategory.categorize(url)
        self.size = size
        self.isProtected = isProtected
        self.isSelfProtected = isSelfProtected
        self.matchReason = matchReason
    }
}

public struct InstalledCLIIndex: Sendable {
    public let exactNames: Set<String>
    public let longFormattedNames: Set<String>

    public init(exactNames: Set<String>, longFormattedNames: Set<String>) {
        self.exactNames = exactNames
        self.longFormattedNames = longFormattedNames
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

    private static let companySuffixWords: Set<String> = [
        "studio", "studios", "game", "games", "interactive", "entertainment",
        "software", "digital", "works", "labs", "lab", "inc", "llc", "ltd",
        "corp", "corporation", "co", "company", "team", "productions", "publishing"
    ]

    private struct CachedAppId: Sendable {
        let rawBundleId: String
        let formattedBundleId: String
        let formattedAppName: String
        let formattedPathName: String
        let formattedTeamId: String?
        let formattedEntitlements: [String]
    }

    private struct CachedSteamGame: Sendable {
        let rawBundleIds: [String]
        let formattedBundleIds: [String]
        let formattedNames: [String]
        let formattedCompanies: [String]
        let companyVendorTokens: [String]
    }

    private let sensitivity: SearchSensitivityLevel
    private let locations: Locations
    private let cachedApps: [CachedAppId]
    private let installedTeamIds: Set<String>
    private let installedGroupEntitlements: Set<String>
    private let cachedSteamGames: [CachedSteamGame]
    private let systemNames: Set<String>
    private let cliIndex: InstalledCLIIndex
    private let hasGoogleInstalled: Bool
    private let activeConditions: [AppCondition]

    public init(
        installedApps: [AppInfo],
        locations: Locations = Locations(),
        sensitivity: SearchSensitivityLevel? = nil,
        utilitiesApps: [AppInfo]? = nil,
        steamGames: [SteamGameInfo]? = nil,
        mdfindAppPaths: [String]? = nil,
        systemNames: Set<String>? = nil,
        cliIndex: InstalledCLIIndex? = nil
    ) {
        self.sensitivity = sensitivity ?? ConfigStore.shared.current.searchSensitivity
        self.locations = locations

        let referenceUtilities = utilitiesApps ?? AppScanner.scanReferenceApps()
        let discoveredMDfindPaths = mdfindAppPaths ?? AppScanner.discoverMDfindAppPaths()

        var seenAppPaths = Set<String>()
        for app in installedApps {
            seenAppPaths.insert(app.path.standardizedFileURL.path.lowercased())
        }
        for app in referenceUtilities {
            seenAppPaths.insert(app.path.standardizedFileURL.path.lowercased())
        }

        var mdfindApps: [AppInfo] = []
        for rawPath in discoveredMDfindPaths {
            let url = URL(fileURLWithPath: rawPath).standardizedFileURL
            let lowerPath = url.path.lowercased()
            if lowerPath.hasPrefix("/system/") { continue }
            guard seenAppPaths.insert(lowerPath).inserted else { continue }
            if let refApp = AppScanner.inspectReferenceApp(at: url) {
                mdfindApps.append(refApp)
            }
        }

        let referencePathSet = Set(
            (referenceUtilities + mdfindApps).map { $0.path.standardizedFileURL.path.lowercased() }
        )
        let allKnownApps = installedApps + referenceUtilities + mdfindApps

        let builtCachedApps: [CachedAppId] = allKnownApps.map { app in
            let rawBundle = app.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            var rawEntitlements = app.entitlements
            let appPathLower = app.path.standardizedFileURL.path.lowercased()
            if !referencePathSet.contains(appPathLower) {
                let embeddedIds = AppScanner.extractEmbeddedBundleIdentifiers(in: app.path)
                if !embeddedIds.isEmpty {
                    rawEntitlements.append(contentsOf: embeddedIds)
                }
            }
            var seenEnts = Set<String>()
            let formattedEnts = rawEntitlements.compactMap { raw -> String? in
                let f = raw.pearFormat()
                guard !f.isEmpty, seenEnts.insert(f).inserted else { return nil }
                return f
            }
            return CachedAppId(
                rawBundleId: rawBundle,
                formattedBundleId: rawBundle.isEmpty ? "" : rawBundle.pearFormat(),
                formattedAppName: app.appName.pearFormat(),
                formattedPathName: app.path.deletingPathExtension().lastPathComponent.pearFormat(),
                formattedTeamId: app.teamIdentifier?.pearFormat(),
                formattedEntitlements: formattedEnts
            )
        }
        self.cachedApps = builtCachedApps
        self.activeConditions = SearchConditions.appConditions().filter { cond in
            builtCachedApps.contains { app in
                cond.matches(bundleIdentifier: app.rawBundleId, formattedBundleId: app.formattedBundleId)
            }
        }

        var teamIds = Set<String>()
        var groupEnts = Set<String>()
        for app in allKnownApps {
            if let t = app.teamIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
                teamIds.insert(t.uppercased())
            }
            for ent in app.entitlements {
                let clean = ent.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !clean.isEmpty { groupEnts.insert(clean) }
            }
        }
        self.installedTeamIds = teamIds
        self.installedGroupEntitlements = groupEnts

        let resolvedSteamGames = steamGames ?? SteamLibraryScanner.discoverInstalledGames()
        self.cachedSteamGames = resolvedSteamGames.map { Self.buildCachedSteamGame($0) }

        self.hasGoogleInstalled = allKnownApps.contains { $0.bundleIdentifier.lowercased().contains("com.google.") }
            || FileManager.default.fileExists(atPath: "\(homePath)/Library/Application Support/Google")
        self.systemNames = systemNames ?? Self.buildSystemNames()
        self.cliIndex = cliIndex ?? Self.buildCLIIndex()
    }

    public func scan() async -> [OrphanItem] {
        let candidates: [(url: URL, displayName: String?, reason: String)] = await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var found: [(url: URL, displayName: String?, reason: String)] = []

            for loc in self.locations.reverse.paths where fm.fileExists(atPath: loc) {
                if Task.isCancelled { break }
                guard let entries = try? fm.contentsOfDirectory(atPath: loc) else { continue }
                for entry in entries {
                    if Task.isCancelled { break }
                    let url = URL(fileURLWithPath: loc).appendingPathComponent(entry).standardizedFileURL
                    let resolvedUUID = self.resolveUUIDContainerId(entry: entry, url: url)
                    guard let reason = self.orphanMatchReason(name: entry, url: url, preResolvedUUIDId: resolvedUUID) else { continue }
                    let displayName = resolvedUUID.map { "\($0) [UUID]" }
                    found.append((url: url, displayName: displayName, reason: reason))
                }
            }
            return found
        }.value

        let sized = await parallelMap(candidates, maxConcurrency: 8) { candidate -> OrphanItem? in
            if Task.isCancelled { return nil }
            let size = totalSizeOnDisk(for: candidate.url)
            let prot = !TrashManager.shared.isSafeToDelete(candidate.url.path)
            let selfProt = prot && SelfProtection.shared.isProtectedPath(candidate.url.path)
            return OrphanItem(
                url: candidate.url,
                size: size,
                isProtected: prot,
                isSelfProtected: selfProt,
                displayName: candidate.displayName,
                matchReason: candidate.reason
            )
        }

        return sized.compactMap { $0 }.sorted { $0.size > $1.size }
    }

    private func resolveUUIDContainerId(entry: String, url: URL) -> String? {
        guard url.deletingLastPathComponent().lastPathComponent == "Containers",
              isUUIDFormatted(entry.pearFormat()) else {
            return nil
        }
        let resolved = url.containerNameByUUID()
        return (resolved != entry && !resolved.isEmpty) ? resolved : nil
    }

    /// Parses a leading 10-character uppercase ASCII Apple TeamID prefix (`[A-Z0-9]{10}.<rest>`).
    public static func splitTeamIdPrefix(_ name: String) -> (teamId: String, remainder: String)? {
        guard let dotIdx = name.firstIndex(of: ".") else { return nil }
        let prefix = String(name[..<dotIdx])
        guard prefix.count == 10 else { return nil }
        let isValidTeamId = prefix.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 0x41 && scalar.value <= 0x5A) // A-Z
                || (scalar.value >= 0x30 && scalar.value <= 0x39) // 0-9
        }
        guard isValidTeamId else { return nil }
        let remainder = String(name[name.index(after: dotIdx)...])
        guard !remainder.isEmpty else { return nil }
        return (prefix, remainder)
    }

    public func shouldSkipCandidate(name: String, url: URL) -> Bool {
        orphanMatchReason(name: name, url: url, preResolvedUUIDId: nil) == nil
    }

    /// Returns a concise reason string if `url` is an orphaned candidate, or `nil` if it should be skipped.
    public func orphanMatchReason(name: String, url: URL) -> String? {
        orphanMatchReason(name: name, url: url, preResolvedUUIDId: nil)
    }

    private func orphanMatchReason(name: String, url: URL, preResolvedUUIDId: String?) -> String? {
        let lowerName = name.lowercased()
        if lowerName == ".ds_store" || lowerName.contains("daemonnameoridentifierhere") {
            return nil
        }
        if SelfProtection.shared.isProtectedPath(url.path) { return nil }
        if AppPathsFetcher.isProtectedCLIDotdirPath(url.path)
            || AppPathsFetcher.protectedCLIDotdirs.contains(lowerName) {
            return nil
        }
        if isSwiftDataDefaultStore(name: name, url: url) { return nil }

        let parentName = url.deletingLastPathComponent().lastPathComponent

        // Dedicated Group Containers handling:
        // - Hard-ignore any `*.apple.*` / `apple.*` containers
        // - For `<TeamID>.<rest>` ([A-Z0-9]{10}): require TeamID absent from installed apps AND full name absent from application-groups
        // - For non-TeamID names (e.g. `group.com.vendor.app`): check full name in application-groups AND strip `group.` for standard matching
        if parentName == "Group Containers" {
            let lower = name.lowercased()
            if lower.hasPrefix(".")
                || lower.contains(".apple.")
                || lower.hasPrefix("apple.")
                || lower.hasPrefix("com.apple.")
                || lower.hasPrefix("group.com.apple.")
                || lower.hasPrefix("systemgroup.") {
                return nil
            }
            if SelfProtection.shared.isProtectedIdentifier(name) { return nil }
            if installedGroupEntitlements.contains(lower) { return nil }

            if let split = Self.splitTeamIdPrefix(name) {
                if installedTeamIds.contains(split.teamId) { return nil }
                if isMatchesAnyKnownSource(effectiveName: split.remainder, url: url) { return nil }
                return "unmatched TeamID"
            }

            let remainder: String
            if lower.hasPrefix("group.") {
                remainder = String(name.dropFirst("group.".count))
            } else {
                remainder = name
            }
            guard !remainder.isEmpty else { return nil }
            if isMatchesAnyKnownSource(effectiveName: name, url: url)
                || (remainder != name && isMatchesAnyKnownSource(effectiveName: remainder, url: url)) {
                return nil
            }
            return "unmatched group"
        }

        // Resolve UUID-named macOS Containers via `.com.apple.containermanagerd.metadata.plist`
        let effectiveName: String
        let isUUIDContainer: Bool
        let rawNormName = name.pearFormat()
        if isUUIDFormatted(rawNormName) {
            if parentName == "Containers" {
                let resolvedId = preResolvedUUIDId ?? url.containerNameByUUID()
                if resolvedId == name || resolvedId.isEmpty {
                    return nil
                }
                effectiveName = resolvedId
                isUUIDContainer = true
            } else {
                return nil
            }
        } else {
            effectiveName = name
            isUUIDContainer = false
        }

        if SelfProtection.shared.isProtectedIdentifier(effectiveName) { return nil }
        if isMatchesAnyKnownSource(effectiveName: effectiveName, url: url) { return nil }

        return isUUIDContainer ? "unmatched UUID" : "no installed app"
    }

    private func isMatchesAnyKnownSource(effectiveName: String, url: URL) -> Bool {
        if isSystemOrNativeMacOS(name: effectiveName) { return true }

        let normName = effectiveName.pearFormat()
        let stem = itemStem(for: effectiveName)
        let fStem = stem.pearFormat()
        if SearchConditions.skipReverseExact.contains(stem)
            || SearchConditions.skipReverseExact.contains(fStem)
            || SearchConditions.skipReverse.contains(where: { normName.contains($0) })
            || isRelatedToInstalledApp(name: effectiveName, url: url)
            || isRelatedToInstalledSteamGame(name: effectiveName, url: url)
            || isExcludedByConditions(url: url, normalizedName: normName)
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

    private func isRelatedToInstalledSteamGame(name: String, url: URL) -> Bool {
        guard !cachedSteamGames.isEmpty else { return false }
        let stem = itemStem(for: name)
        let fStem = stem.pearFormat()
        let normName = name.pearFormat()
        let dotParts = stem.split(separator: ".").map(String.init)
        var tokens = Set(itemTokens(for: stem))
        tokens.formUnion(AppPathsFetcher.extractBoundaryTokens(from: name))

        let isUnityItem = stem.hasPrefix("unity.")
        let unityRestFmt = isUnityItem ? String(stem.dropFirst(6)).pearFormat() : ""
        let unityCompanyFmt = (isUnityItem && dotParts.count >= 2) ? dotParts[1].pearFormat() : ""

        func matchesGameIdent(_ ident: String) -> Bool {
            guard !ident.isEmpty else { return false }
            guard !Self.genericTokens.contains(ident),
                  !AppPathsFetcher.genericNameStopwords.contains(ident),
                  !AppPathsFetcher.sharedMultiAppVendors.contains(ident) else {
                return false
            }
            if ident.count >= 5 {
                return fStem.contains(ident) || normName.contains(ident)
                    || (isUnityItem && unityRestFmt.contains(ident))
            }
            if ident.count >= 3 {
                return fStem == ident || tokens.contains(ident)
                    || (isUnityItem && unityRestFmt == ident)
            }
            return false
        }

        for game in cachedSteamGames {
            // 1. Exact or prefix bundle identifier match (e.g. unity.Ludeon Studios.RimWorld, com.ludeon.rimworld)
            for rawBid in game.rawBundleIds where rawBid.count >= 5 {
                if stem == rawBid || stem.hasPrefix(rawBid + ".") || stem.hasPrefix(rawBid + "-") {
                    return true
                }
            }
            for fBid in game.formattedBundleIds where fBid.count >= 5 {
                if fStem == fBid || fStem.contains(fBid) || normName.contains(fBid) {
                    return true
                }
            }

            // 2. Game name / installdir / bundleName / executable / Unity product title match
            for gameName in game.formattedNames where matchesGameIdent(gameName) {
                return true
            }

            // 3. Developer / studio company match (e.g. "Ludeon Studios", "unity.Ludeon Studios.*")
            for company in game.formattedCompanies {
                if company.count >= 5 {
                    if fStem == company || fStem.contains(company) || normName.contains(company) {
                        return true
                    }
                    if isUnityItem && !unityCompanyFmt.isEmpty
                        && (unityCompanyFmt == company || unityCompanyFmt.contains(company)) {
                        return true
                    }
                } else if company.count >= 4 {
                    if fStem == company || tokens.contains(company) {
                        return true
                    }
                }
            }

            // 4. Reverse-DNS / Unity vendor token match (e.g. "ludeon" -> com.ludeon.*, unity.ludeon.*)
            for vendorToken in game.companyVendorTokens where vendorToken.count >= 4 {
                if fStem == vendorToken {
                    return true
                }
                if dotParts.count >= 2 && dotParts[1].pearFormat() == vendorToken {
                    return true
                }
                if isUnityItem && !unityCompanyFmt.isEmpty && unityCompanyFmt.contains(vendorToken) {
                    return true
                }
            }
        }
        return false
    }

    private static func buildCachedSteamGame(_ game: SteamGameInfo) -> CachedSteamGame {
        let rawBundleIds = game.bundleIdentifiers
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        let formattedBundleIds = rawBundleIds.map { $0.pearFormat() }.filter { !$0.isEmpty }

        let productNames = SteamLibraryScanner.extractProductNames(
            fromBundleIds: game.bundleIdentifiers,
            names: [game.name, game.installDir] + game.bundleNames
        )
        let rawNames = [game.name, game.installDir] + game.bundleNames + game.executableNames + productNames
        var seenNames = Set<String>()
        var formattedNames: [String] = []
        for raw in rawNames {
            let fmt = raw.pearFormat()
            guard fmt.count >= 3,
                  !genericTokens.contains(fmt),
                  !AppPathsFetcher.genericNameStopwords.contains(fmt),
                  !AppPathsFetcher.sharedMultiAppVendors.contains(fmt) else {
                continue
            }
            if seenNames.insert(fmt).inserted {
                formattedNames.append(fmt)
            }
        }

        let extractedCompanies = SteamLibraryScanner.extractCompanies(
            fromBundleIds: game.bundleIdentifiers,
            names: [game.name, game.installDir] + game.bundleNames
        )
        let allCompanies = game.companies + extractedCompanies
        var seenCompanies = Set<String>()
        var formattedCompanies: [String] = []
        var seenVendorTokens = Set<String>()
        var companyVendorTokens: [String] = []

        for company in allCompanies {
            let fmt = company.pearFormat()
            if fmt.count >= 4,
               !genericTokens.contains(fmt),
               !AppPathsFetcher.genericNameStopwords.contains(fmt),
               !AppPathsFetcher.sharedMultiAppVendors.contains(fmt),
               seenCompanies.insert(fmt).inserted {
                formattedCompanies.append(fmt)
            }

            let words = company.lowercased()
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }
            let coreWords = words.filter { !companySuffixWords.contains($0) }
            let base = coreWords.joined().pearFormat()
            if base.count >= 4,
               !genericTokens.contains(base),
               !AppPathsFetcher.genericNameStopwords.contains(base),
               !AppPathsFetcher.sharedMultiAppVendors.contains(base),
               seenVendorTokens.insert(base).inserted {
                companyVendorTokens.append(base)
            }
        }

        return CachedSteamGame(
            rawBundleIds: rawBundleIds,
            formattedBundleIds: formattedBundleIds,
            formattedNames: formattedNames,
            formattedCompanies: formattedCompanies,
            companyVendorTokens: companyVendorTokens
        )
    }

    private func isExcludedByConditions(url: URL, normalizedName: String) -> Bool {
        guard !activeConditions.isEmpty else { return false }
        let stdPath = url.standardizedFileURL.path
        for cond in activeConditions {
            if cond.include.contains(where: { normalizedName.contains($0) }) { return true }
            if cond.includeForcePaths.contains(where: { stdPath == $0 || stdPath.hasPrefix($0 + "/") }) { return true }
        }
        return false
    }

    private func isUUIDFormatted(_ s: String) -> Bool {
        s.count == 32 && s.allSatisfy { $0.isHexDigit }
    }

    public static func buildSystemNames() -> Set<String> {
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

    public static func buildCLIIndex() -> InstalledCLIIndex {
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
