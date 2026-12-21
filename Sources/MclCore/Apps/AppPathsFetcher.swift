import Foundation
import Darwin

private extension String {
    func strippingTrailingDigits() -> String {
        replacingOccurrences(
            of: #"\s+\d+(\.\d+)*\s*$"#,
            with: "",
            options: .regularExpression
        ).trimmingCharacters(in: .whitespaces)
    }
}

/// Pure Foundation port of Pearcleaner's hardened `AppPathFinder` (preserving all `cbb7044` guardrails).
public final class AppPathsFetcher: Sendable {
    public static let sharedMultiAppVendors: Set<String> = [
        "apple", "google", "microsoft", "adobe", "jetbrains", "electron", "electronjs",
        "mozilla", "github", "meta", "facebook", "amazon", "oracle", "autodesk",
        "nvidia", "intel", "logitech", "logi", "razer", "corsair", "steelseries",
        "valve", "steam", "epicgames", "blizzard", "ubisoft", "unity", "unreal",
        "qtproject", "openjdk", "python", "nodejs", "apache", "gnome", "kde", "gnu",
        "freedesktop", "xquartz", "homebrew", "chromium"
    ]

    public static let genericNameStopwords: Set<String> = [
        "password", "passwords", "notes", "mail", "music", "code", "stats",
        "chrome", "zoom", "simulator", "helper", "updater", "launcher",
        "browser", "player", "editor", "viewer", "client", "server",
        "studio", "desktop", "mobile", "system", "apple", "macos",
        "drive", "cloud", "cache", "config", "settings", "library",
        "backup", "archive", "manager", "monitor", "scanner", "cleaner",
        "security", "privacy", "wallet", "vault", "store", "media",
        "video", "audio", "photo", "photos", "image", "files",
        "finder", "terminal", "shell"
    ]

    private static let genericBundleLeaves: Set<String> = [
        "app", "application", "helper", "agent", "daemon", "client", "desktop",
        "electron", "main", "mac", "macos", "osx", "launcher", "service"
    ]

    private static let protectedSystemExactNames: Set<String> = [
        ".ds_store", ".localized", "nsmb.conf", "tokenbucketratelimiter.plist",
        "tokenbucketratelimiter", "softwareupdate", "softwareupdate.plist",
        "appanalytics", "appanalytics.plist", "pbs.plist", ".globalpreferences.plist",
        "globalpreferences.plist", "loginwindow.plist", "ssu", "localizationswitcherd",
        "localizationswitcherd.plist", "jetpackresourcebundles"
    ]

    private static let protectedSystemPrefixes: [String] = [
        "org.cups.", "nsmb.", "softwareupdate.", "appanalytics.",
        "tokenbucketratelimiter.", "com.openssh.", "com.darwin.", "org.darwin.",
        "group.is.workflow.", "is.workflow."
    ]

    private static let swiftDataDefaultStoreFiles: Set<String> = [
        "default.store", "default.store-shm", "default.store-wal"
    ]

    private struct SiblingAppIdentity: Sendable {
        let standardizedPath: String
        let rawBundleIds: [String]
        let formattedBundleIds: [String]
        let knownRawFolderNames: Set<String>
        let knownFormattedFolderNames: Set<String>
        let knownForcePaths: [String]
        let formattedCompany: String?
        let formattedTeamId: String?
    }

    private struct CachedIdentifiers: Sendable {
        let rawBundleId: String
        let formattedBundleId: String
        let bundleLastTwoComponents: String
        let formattedAppName: String
        let formattedAppNameStripped: String?
        let appNameLettersOnly: String?
        let pathComponentName: String
        let useBundleIdentifier: Bool
        let formattedCompanyName: String?
        let formattedEntitlements: [String]
        let formattedTeamIdentifier: String?
        let formattedBaseBundleId: String?
        let knownRawFolderNames: Set<String>
        let knownFormattedFolderNames: Set<String>
        let knownForcePaths: [String]
    }

    private let appInfo: AppInfo
    private let locations: Locations
    private let sensitivity: SearchSensitivityLevel
    private let searchTextContent: Bool
    private let cached: CachedIdentifiers
    private let siblingApps: [SiblingAppIdentity]
    private let siblingCompanies: Set<String>
    private let isSharedVendor: Bool
    private let isSharedTeamId: Bool
    public let hasDuplicateSiblingInstall: Bool
    private let conditions: [AppCondition]
    private let skipConditions: [SkipCondition]

    public init(
        appInfo: AppInfo,
        allApps: [AppInfo],
        locations: Locations = Locations(),
        sensitivity: SearchSensitivityLevel? = nil,
        searchTextContent: Bool? = nil,
        steamGames: [SteamGameInfo]? = nil
    ) {
        self.appInfo = appInfo
        self.locations = locations
        let cfg = ConfigStore.shared.current
        self.sensitivity = sensitivity ?? cfg.searchSensitivity
        self.searchTextContent = searchTextContent ?? cfg.searchTextContent
        let appConditions = SearchConditions.appConditions()
        self.conditions = appConditions
        self.skipConditions = SearchConditions.skipConditions()

        let rawBundleId = appInfo.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let formattedBundleId = rawBundleId.isEmpty ? "" : rawBundleId.pearFormat()
        let bundleComponents = appInfo.bundleIdentifier
            .components(separatedBy: ".")
            .compactMap { $0 != "-" ? $0.lowercased() : nil }
        let bundleLastTwo = bundleComponents.suffix(2).joined()
        let formattedAppName = appInfo.appName.pearFormat()
        let appNameLettersOnly = Self.safeLettersOnlyName(formattedAppName: formattedAppName)
        let pathComponentRaw = appInfo.path.deletingPathExtension().lastPathComponent
        let pathComponentName = pathComponentRaw.pearFormat()
        let useBundleId = Self.isValidBundleIdentifier(appInfo.bundleIdentifier)

        let rawParts = appInfo.bundleIdentifier.components(separatedBy: ".")
        let formattedCompany: String? = rawParts.count >= 3
            ? (rawParts[1].pearFormat().isEmpty ? nil : rawParts[1].pearFormat())
            : nil

        let formattedEntitlements = appInfo.entitlements.compactMap { e -> String? in
            let f = e.pearFormat()
            return f.isEmpty ? nil : f
        }
        let formattedTeam = appInfo.teamIdentifier?.pearFormat()

        let commonSuffixes: Set<String> = [
            "helper", "agent", "daemon", "service", "xpc", "launcher",
            "updater", "installer", "uninstaller", "login", "extension", "plugin"
        ]
        let formattedBaseBundle: String?
        if rawParts.count >= 4, let last = rawParts.last?.lowercased(), commonSuffixes.contains(last) {
            formattedBaseBundle = rawParts.dropLast().joined(separator: ".").pearFormat()
        } else {
            formattedBaseBundle = nil
        }

        let stripped = appInfo.appName.strippingTrailingDigits().pearFormat()
        let formattedStripped = (stripped != formattedAppName && !stripped.isEmpty) ? stripped : nil

        let targetConditionPaths = Self.nonVendorForcePaths(
            forBundleId: rawBundleId,
            formattedBundleId: formattedBundleId,
            conditions: appConditions
        )
        let (targetRawFolders, targetFormattedFolders) = Self.buildKnownFolderNames(
            appName: appInfo.appName,
            pathName: pathComponentRaw,
            forcePaths: targetConditionPaths
        )

        self.cached = CachedIdentifiers(
            rawBundleId: rawBundleId,
            formattedBundleId: formattedBundleId,
            bundleLastTwoComponents: bundleLastTwo,
            formattedAppName: formattedAppName,
            formattedAppNameStripped: formattedStripped,
            appNameLettersOnly: appNameLettersOnly,
            pathComponentName: pathComponentName,
            useBundleIdentifier: useBundleId,
            formattedCompanyName: formattedCompany,
            formattedEntitlements: formattedEntitlements,
            formattedTeamIdentifier: formattedTeam,
            formattedBaseBundleId: formattedBaseBundle,
            knownRawFolderNames: targetRawFolders,
            knownFormattedFolderNames: targetFormattedFolders,
            knownForcePaths: targetConditionPaths
        )

        let targetStdPath = appInfo.path.standardizedFileURL.path
        let targetTopPath = Self.resolvedTopLevelAppURL(for: appInfo).path
        let targetStdPathLower = targetStdPath.lowercased()
        let targetTopPathLower = targetTopPath.lowercased()
        let targetAppLower = appInfo.appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var siblings: [SiblingAppIdentity] = []
        var companies = Set<String>()
        var teams = Set<String>()
        var duplicateSiblingFound = false

        for other in allApps {
            let otherPath = other.path.standardizedFileURL.path
            let otherTopPath = Self.resolvedTopLevelAppURL(for: other).path
            let otherPathLower = otherPath.lowercased()
            let otherTopPathLower = otherTopPath.lowercased()
            if otherPathLower == targetStdPathLower
                || otherPathLower == targetTopPathLower
                || otherTopPathLower == targetTopPathLower {
                continue
            }

            let otherRawBundle = other.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !rawBundleId.isEmpty && otherRawBundle == rawBundleId {
                duplicateSiblingFound = true
            }
            let otherFormattedBundle = otherRawBundle.isEmpty ? "" : otherRawBundle.pearFormat()
            let parts = other.bundleIdentifier.components(separatedBy: ".")
            let otherCompany = parts.count >= 3 ? parts[1].pearFormat() : nil
            let otherTeam = other.teamIdentifier?.pearFormat()
            if let c = otherCompany, !c.isEmpty { companies.insert(c) }
            if let t = otherTeam, !t.isEmpty { teams.insert(t) }

            let otherForcePaths = Self.nonVendorForcePaths(
                forBundleId: otherRawBundle,
                formattedBundleId: otherFormattedBundle,
                conditions: appConditions
            )
            let otherPathStem = other.path.deletingPathExtension().lastPathComponent
            let (rawFolders, fmtFolders) = Self.buildKnownFolderNames(
                appName: other.appName,
                pathName: otherPathStem,
                forcePaths: otherForcePaths
            )

            siblings.append(SiblingAppIdentity(
                standardizedPath: otherPath,
                rawBundleIds: otherRawBundle.isEmpty ? [] : [otherRawBundle],
                formattedBundleIds: otherFormattedBundle.isEmpty ? [] : [otherFormattedBundle],
                knownRawFolderNames: rawFolders,
                knownFormattedFolderNames: fmtFolders,
                knownForcePaths: otherForcePaths,
                formattedCompany: otherCompany,
                formattedTeamId: otherTeam
            ))
        }

        let resolvedSteamGames = steamGames ?? SteamLibraryScanner.discoverInstalledGames()
        for game in resolvedSteamGames {
            let gameInstallPath = game.installPath.standardizedFileURL.path
            let isSameSteamGame = targetStdPath == gameInstallPath
                || targetStdPath.hasPrefix(gameInstallPath + "/")
                || (!rawBundleId.isEmpty && game.bundleIdentifiers.contains(where: { $0.lowercased() == rawBundleId }))
                || (!targetAppLower.isEmpty && (targetAppLower == game.name.lowercased() || targetAppLower == game.installDir.lowercased()))
            if isSameSteamGame { continue }

            let gameRawBundles = game.bundleIdentifiers
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
            let gameFmtBundles = gameRawBundles.map { $0.pearFormat() }.filter { !$0.isEmpty }
            var gameRawFolders = Set<String>()
            var gameFmtFolders = Set<String>()
            let productVariants = SteamLibraryScanner.extractProductNames(
                fromBundleIds: game.bundleIdentifiers,
                names: [game.name, game.installDir] + game.bundleNames
            )
            let folderCandidates = [game.name, game.installDir] + game.bundleNames + game.companies + productVariants
            for candidate in folderCandidates {
                let lower = candidate.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let fmt = lower.pearFormat()
                if lower.count >= 3 && !Self.sharedMultiAppVendors.contains(fmt) && !Self.genericNameStopwords.contains(fmt) {
                    gameRawFolders.insert(lower)
                }
                if fmt.count >= 4 && !Self.sharedMultiAppVendors.contains(fmt) && !Self.genericNameStopwords.contains(fmt) {
                    gameFmtFolders.insert(fmt)
                }
            }
            if !gameRawBundles.isEmpty || !gameRawFolders.isEmpty {
                siblings.append(SiblingAppIdentity(
                    standardizedPath: gameInstallPath,
                    rawBundleIds: gameRawBundles,
                    formattedBundleIds: gameFmtBundles,
                    knownRawFolderNames: gameRawFolders,
                    knownFormattedFolderNames: gameFmtFolders,
                    knownForcePaths: [],
                    formattedCompany: game.companies.first?.pearFormat(),
                    formattedTeamId: nil
                ))
            }
        }

        self.siblingApps = siblings
        self.siblingCompanies = companies
        self.hasDuplicateSiblingInstall = duplicateSiblingFound
        if let company = formattedCompany, !company.isEmpty {
            self.isSharedVendor = Self.sharedMultiAppVendors.contains(company) || companies.contains(company)
        } else {
            self.isSharedVendor = false
        }
        if let team = formattedTeam, !team.isEmpty {
            self.isSharedTeamId = teams.contains(team)
        } else {
            self.isSharedTeamId = false
        }
    }

    /// Scans all standard macOS locations and returns categorized, sized, deduplicated related files.
    public func findRelatedFiles() async -> [AppRelatedFile] {
        let deduped: [URL] = await Task.detached(priority: .userInitiated) {
            var collected = Set<URL>()
            var scannedDirMaxDepth: [String: Int] = [:]

            // 1. Always include the app bundle itself (handles wrapped iOS/iPadOS apps safely)
            if !self.appInfo.path.path.contains(".Trash") {
                let appURL = self.resolvedTopLevelAppURL()
                collected.insert(appURL.standardizedFileURL)
            }

            // Sibling-install guard: another copy of the same bundleIdentifier exists at a different
            // path, so remove ONLY this `.app` bundle and keep shared `~/Library` / `~` data intact.
            if self.hasDuplicateSiblingInstall {
                return Array(collected)
            }

            // 2. Containers by bundle ID & UUID metadata
            for c in self.findContainers() where !self.isExcludedByForceCondition(c) {
                collected.insert(c.standardizedFileURL)
            }

            // 3. Force-include condition paths
            for cond in self.conditions {
                if self.cached.useBundleIdentifier
                    && cond.matches(bundleIdentifier: self.appInfo.bundleIdentifier, formattedBundleId: self.cached.formattedBundleId) {
                    for forced in cond.includeForce
                        where !self.isProtectedSystemOrSiblingURL(forced) && !self.isExcludedByForceCondition(forced) {
                        collected.insert(forced.standardizedFileURL)
                    }
                }
            }

            // 4. Scan locations with per-directory depth deduplication
            let h = homePath
            let depthOneRoots: Set<String> = [
                "\(h)/.config", "\(h)/Applications", "/Applications",
                "/Users/Shared", "/Users/Shared/Library/Application Support",
                self.locations.cacheDir
            ]
            for loc in self.locations.apps.paths {
                if Task.isCancelled { break }
                let isHomeRoot = loc == h
                let isLibRoot = loc == "\(h)/Library" || loc == "/Library"
                let maxDepth: Int
                if isHomeRoot {
                    maxDepth = 0
                } else if isLibRoot {
                    maxDepth = 2
                } else if depthOneRoots.contains(loc) {
                    maxDepth = 1
                } else {
                    maxDepth = 0
                }
                self.scanDirectory(
                    loc,
                    depth: 0,
                    maxDepth: maxDepth,
                    isLibraryRoot: isLibRoot,
                    isHomeRoot: isHomeRoot,
                    scannedDirMaxDepth: &scannedDirMaxDepth,
                    into: &collected
                )
            }

            // 5. Remove nested child paths if parent directory is already in the set
            return Self.removeRedundantNestedURLs(collected)
        }.value

        // 6. Compute sizes & categories in parallel
        let files = await parallelMap(deduped, maxConcurrency: 8) { url -> AppRelatedFile? in
            if Task.isCancelled { return nil }
            let cat = AppFileCategory.categorize(url)
            let size = totalSizeOnDisk(for: url)
            let prot = !TrashManager.shared.isSafeToDelete(url.path)
            return AppRelatedFile(url: url, category: cat, size: size, isProtected: prot)
        }

        return files.compactMap { $0 }.sorted { lhs, rhs in
            if lhs.category.sortOrder != rhs.category.sortOrder {
                return lhs.category.sortOrder < rhs.category.sortOrder
            }
            return lhs.size > rhs.size
        }
    }

    /// Resolves the actual top-level `.app` path on disk (avoiding double-parent bug for wrapped apps).
    public func resolvedTopLevelAppURL() -> URL {
        Self.resolvedTopLevelAppURL(for: appInfo)
    }

    private static func resolvedTopLevelAppURL(for app: AppInfo) -> URL {
        let std = app.path.standardizedFileURL
        if app.wrapped && std.deletingLastPathComponent().lastPathComponent == "Wrapper" {
            return std.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL
        }
        return std
    }

    private func findContainers() -> [URL] {
        var result: [URL] = []
        let fm = FileManager.default
        let bundleId = appInfo.bundleIdentifier
        guard !bundleId.isEmpty else { return result }

        let containersDir = URL(fileURLWithPath: "\(homePath)/Library/Containers")
        guard let dirs = try? fm.contentsOfDirectory(
            at: containersDir,
            includingPropertiesForKeys: nil,
            options: .skipsHiddenFiles
        ) else { return result }

        for dir in dirs {
            let name = dir.lastPathComponent
            if name == bundleId {
                result.append(dir)
            } else {
                let meta = dir.appendingPathComponent(".com.apple.containermanagerd.metadata.plist")
                if let dict = NSDictionary(contentsOf: meta) as? [String: Any],
                   let id = dict["MCMMetadataIdentifier"] as? String,
                   id == bundleId {
                    result.append(dir)
                }
            }
        }
        return result
    }

    private static let nonRecursablePackageExtensions: Set<String> = [
        "app", "bundle", "framework", "kext", "plugin", "xpc", "appex",
        "prefpane", "savedstate", "qlgenerator", "saver", "mdimporter", "pkg"
    ]

    public static let protectedCLIDotdirs: Set<String> = [
        ".claude", ".codex", ".gemini"
    ]

    public static let protectedHomeDotfiles: Set<String> = [
        ".ds_store", ".localized", ".cfusertextencoding", ".trash",
        ".config", ".local", ".cache", ".ssh", ".gnupg",
        ".claude", ".codex", ".gemini",
        ".zshrc", ".zprofile", ".zshenv", ".zsh_history",
        ".bashrc", ".bash_profile", ".bash_history", ".profile",
        ".gitconfig", ".gitignore", ".viminfo", ".lesshst"
    ]

    /// Returns `true` if `rawPath` is `~/.claude`, `~/.codex`, `~/.gemini`, or any descendant inside them.
    public static func isProtectedCLIDotdirPath(_ rawPath: String) -> Bool {
        let expanded = expandTilde(rawPath)
        let normalized = normalizeAbsolutePath(expanded)
            ?? URL(fileURLWithPath: expanded).standardizedFileURL.path
        let variants = macOSPathVariantsLowercased(normalized)
        let h = homePath.lowercased()
        for dotdir in protectedCLIDotdirs {
            let root = "\(h)/\(dotdir)"
            let prefix = root + "/"
            for candidate in variants {
                if candidate == root || candidate.hasPrefix(prefix) {
                    return true
                }
            }
        }
        return false
    }

    private func scanDirectory(
        _ location: String,
        depth: Int,
        maxDepth: Int,
        isLibraryRoot: Bool,
        isHomeRoot: Bool,
        scannedDirMaxDepth: inout [String: Int],
        into collected: inout Set<URL>
    ) {
        let stdLoc = URL(fileURLWithPath: location).standardizedFileURL.path
        let remaining = maxDepth - depth
        if let prev = scannedDirMaxDepth[stdLoc], prev >= remaining {
            return
        }
        scannedDirMaxDepth[stdLoc] = remaining

        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(atPath: stdLoc) else { return }

        var subdirs: [URL] = []
        for entry in contents {
            if isHomeRoot {
                // Only inspect top-level app dotfiles in `~` (never personal folders like Documents/Desktop/Projects)
                guard entry.hasPrefix("."), !Self.protectedHomeDotfiles.contains(entry.lowercased()) else { continue }
            }

            let itemURL = URL(fileURLWithPath: stdLoc).appendingPathComponent(entry).standardizedFileURL
            let normalizedName: String
            if itemURL.pathExtension.isEmpty {
                normalizedName = entry.pearFormat()
            } else {
                normalizedName = (entry as NSString).deletingPathExtension.pearFormat()
            }

            var isDir: ObjCBool = false
            let isLink = itemURL.isSymlink
            let exists = fm.fileExists(atPath: itemURL.path, isDirectory: &isDir)
            guard exists || isLink else { continue }
            if isLink { isDir = ObjCBool(false) }

            // Hard skip paths we must neither collect nor recurse into
            if isHardSkippedPath(itemURL) { continue }

            let isProtected = isProtectedSystemOrSiblingURL(itemURL)
            let isSkipPrefix = isSkippedByPrefix(normalizedName)
            var matchedHere = false

            if !isProtected && !isSkipPrefix && !collected.contains(itemURL) {
                let nameMatched = matchesApp(normalizedItemName: normalizedName, scannedItemURL: itemURL)
                let contentMatched = !nameMatched && !isDir.boolValue && !itemURL.isSymlink && matchesFileContent(at: itemURL)
                if nameMatched || contentMatched {
                    matchedHere = true
                    let itemToAdd: URL
                    if isLibraryRoot && depth == 2 {
                        let parentURL = itemURL.deletingLastPathComponent()
                        let parentName = parentURL.lastPathComponent
                        let parentFormatted = parentName.pearFormat()
                        let isProtectedVendor = Self.sharedMultiAppVendors.contains(parentFormatted)
                            || siblingCompanies.contains(parentFormatted)
                            || isSharedVendor
                        let hasSiblings: Bool = {
                            guard let sibs = try? fm.contentsOfDirectory(atPath: parentURL.path) else { return true }
                            return sibs.filter { $0 != ".DS_Store" }.count > 1
                        }()
                        if !Locations.standardLibrarySubdirectories.contains(parentName)
                            && !isProtectedVendor
                            && !hasSiblings
                            && !isProtectedSystemOrSiblingURL(parentURL) {
                            itemToAdd = parentURL
                        } else {
                            itemToAdd = itemURL
                        }
                    } else {
                        itemToAdd = itemURL
                    }
                    if !isExcludedByForceCondition(itemToAdd) {
                        collected.insert(itemToAdd)
                    }
                }
            }

            // Decide whether to recurse into subdirectories (including protected shared vendor folders!)
            if isDir.boolValue && !matchedHere && depth < maxDepth && !itemURL.isSymlink {
                let ext = itemURL.pathExtension.lowercased()
                if !ext.isEmpty && Self.nonRecursablePackageExtensions.contains(ext) {
                    continue
                }
                if isLibraryRoot && depth == 0 {
                    if !SearchConditions.skipDeepSearch.contains(entry) {
                        subdirs.append(itemURL)
                    }
                } else if isSharedVendorContainer(itemURL) || Locations.standardLibrarySubdirectories.contains(entry) {
                    subdirs.append(itemURL)
                } else if !isProtected && !isSkipPrefix {
                    subdirs.append(itemURL)
                }
            }
        }

        if depth < maxDepth {
            for sub in subdirs {
                scanDirectory(
                    sub.path,
                    depth: depth + 1,
                    maxDepth: maxDepth,
                    isLibraryRoot: isLibraryRoot,
                    isHomeRoot: false,
                    scannedDirMaxDepth: &scannedDirMaxDepth,
                    into: &collected
                )
            }
        }
    }

    private func isHardSkippedPath(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        if path == "/System" || path.hasPrefix("/System/") { return true }
        if SelfProtection.shared.isProtectedPath(path) { return true }
        if Self.isProtectedCLIDotdirPath(path)
            || Self.protectedCLIDotdirs.contains(url.lastPathComponent.lowercased()) {
            return true
        }
        for skip in skipConditions {
            for skipPath in skip.skipPaths where path == skipPath || path.hasPrefix(skipPath + "/") {
                return true
            }
        }
        return false
    }

    private func isSkippedByPrefix(_ normalizedName: String) -> Bool {
        for skip in skipConditions {
            if skip.skipPrefix.contains(where: normalizedName.hasPrefix) {
                if !skip.allowPrefixes.contains(where: normalizedName.hasPrefix) {
                    return true
                }
            }
        }
        return false
    }

    private func isExcludedByForceCondition(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        for cond in conditions {
            guard cached.useBundleIdentifier
                && cond.matches(bundleIdentifier: appInfo.bundleIdentifier, formattedBundleId: cached.formattedBundleId) else {
                continue
            }
            for exPath in cond.excludeForcePaths {
                if path == exPath || path.hasPrefix(exPath + "/") {
                    return true
                }
            }
        }
        return false
    }

    /// Returns true if `url` is a shared multi-app vendor root directory (e.g. `~/Library/Caches/Google`)
    /// that must never be deleted directly, while still allowing recursion into its app-specific children.
    public func isSharedVendorContainer(_ url: URL) -> Bool {
        let stdURL = url.standardizedFileURL
        let h = homePath
        let parentPath = stdURL.deletingLastPathComponent().path
        let standardRoots: Set<String> = [
            "\(h)/Library", "\(h)/Library/Application Support", "\(h)/Library/Caches",
            "\(h)/Library/Logs", "\(h)/Library/Preferences",
            "/Library", "/Library/Application Support", "/Library/Caches", "/Library/Logs"
        ]
        guard standardRoots.contains(parentPath) else { return false }
        let folderFormatted = stdURL.lastPathComponent.pearFormat()
        return folderFormatted != cached.formattedAppName
            && folderFormatted != cached.formattedBundleId
            && (Self.sharedMultiAppVendors.contains(folderFormatted) || siblingCompanies.contains(folderFormatted))
    }

    /// Checks via `lstat` that `path` is a regular file (never a symlink/directory/FIFO)
    /// and NOT an evicted iCloud / FileProvider dataless file (`SF_DATALESS`).
    public static func isRegularNonDatalessFile(atPath path: String) -> (isRegular: Bool, size: Int64) {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return (false, 0) }
        guard (st.st_mode & S_IFMT) == S_IFREG else { return (false, 0) }
        guard (st.st_flags & UInt32(SF_DATALESS)) == 0 else { return (false, 0) }
        return (true, Int64(st.st_size))
    }

    /// Optional deep content inspection (enabled via Settings -> Search Text Content).
    /// Checks small metadata/config files (`.plist`, `.json`, `.conf`, `.xml`, `.ini` <= 256 KB)
    /// for an exact reference to this app's bundle identifier or `.app` path.
    public func matchesFileContent(at url: URL) -> Bool {
        guard searchTextContent, cached.useBundleIdentifier else { return false }
        let bundleId = appInfo.bundleIdentifier
        let hasStrongBundleId = bundleId.count >= 8 && bundleId.contains(".")
        let appPath = resolvedTopLevelAppURL().path
        let hasStrongAppPath = appPath.hasSuffix(".app") && appPath.count >= 10
        guard hasStrongBundleId || hasStrongAppPath else { return false }

        let path = url.standardizedFileURL.path
        let allowedDirs = ["/LaunchAgents/", "/LaunchDaemons/", "/Preferences/", "/Application Support/", "/Caches/"]
        guard allowedDirs.contains(where: { path.contains($0) }) else { return false }

        let ext = url.pathExtension.lowercased()
        let allowedExts: Set<String> = ["plist", "json", "conf", "xml", "ini"]
        guard allowedExts.contains(ext) else { return false }

        let fileCheck = Self.isRegularNonDatalessFile(atPath: path)
        guard fileCheck.isRegular, fileCheck.size > 0 && fileCheck.size <= 256 * 1024 else {
            return false
        }

        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return false }

        if ext == "plist" {
            if let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) {
                return plistContainsReference(plist, bundleId: hasStrongBundleId ? bundleId : nil, appPath: hasStrongAppPath ? appPath : nil)
            }
        }

        if let text = String(data: data, encoding: .utf8) {
            if hasStrongBundleId && text.contains(bundleId) { return true }
            if hasStrongAppPath && text.contains(appPath) { return true }
        }
        return false
    }

    private func plistContainsReference(_ value: Any, bundleId: String?, appPath: String?) -> Bool {
        if let str = value as? String {
            if let bundleId, str == bundleId || str.contains(bundleId) { return true }
            if let appPath, str == appPath || str.hasPrefix(appPath + "/") || str.contains(appPath) { return true }
            return false
        }
        if let arr = value as? [Any] {
            return arr.contains { plistContainsReference($0, bundleId: bundleId, appPath: appPath) }
        }
        if let dict = value as? [String: Any] {
            return dict.values.contains { plistContainsReference($0, bundleId: bundleId, appPath: appPath) }
        }
        return false
    }

    /// Boundary-aware token splitter (`MyArchiveHelper` -> `["my","archive","helper"]`, `com.browser.Arc` -> `["com","browser","arc"]`).
    public static func extractBoundaryTokens(from rawName: String) -> Set<String> {
        let stem = (rawName as NSString).deletingPathExtension
        let source = stem.isEmpty ? rawName : stem
        var tokens = Set<String>()
        var current = ""
        var prevWasLowerOrDigit = false

        for scalar in source.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                let isUpper = CharacterSet.uppercaseLetters.contains(scalar)
                if isUpper && prevWasLowerOrDigit && !current.isEmpty {
                    tokens.insert(current.lowercased())
                    current = ""
                }
                current.unicodeScalars.append(scalar)
                prevWasLowerOrDigit = !isUpper
            } else {
                if !current.isEmpty {
                    tokens.insert(current.lowercased())
                    current = ""
                }
                prevWasLowerOrDigit = false
            }
        }
        if !current.isEmpty {
            tokens.insert(current.lowercased())
        }
        return tokens
    }

    public func matchesIdentifier(
        _ candidate: String,
        normalizedItemName: String,
        rawTokens: Set<String>,
        strictOnly: Bool
    ) -> Bool {
        guard !candidate.isEmpty else { return false }
        if strictOnly {
            return normalizedItemName == candidate
        }
        if candidate.count < 5 || Self.genericNameStopwords.contains(candidate) {
            return normalizedItemName == candidate || rawTokens.contains(candidate)
        }
        return normalizedItemName.contains(candidate)
    }

    /// Hard safety guardrail active on ALL sensitivity modes.
    public func isProtectedSystemOrSiblingURL(_ url: URL) -> Bool {
        let stdURL = url.standardizedFileURL
        let path = stdURL.path
        let lowerName = stdURL.lastPathComponent.lowercased()
        let h = homePath

        if path == "/System" || path.hasPrefix("/System/") { return true }
        if SelfProtection.shared.isProtectedPath(path) { return true }
        if Self.isProtectedCLIDotdirPath(path)
            || Self.protectedCLIDotdirs.contains(lowerName) {
            return true
        }

        let criticalRoots: Set<String> = [
            "/", "/Applications", "/Library", "/Users", "/usr", "/bin", "/sbin",
            "/etc", "/var", "/private", "/private/var", "/private/etc", "/private/tmp", "/tmp", "/opt", h,
            "\(h)/Applications", "\(h)/Desktop", "\(h)/Documents", "\(h)/Downloads",
            "\(h)/Movies", "\(h)/Music", "\(h)/Pictures", "\(h)/Library",
            "\(h)/.Trash", "\(h)/.config", "\(h)/.local", "\(h)/.cache", "\(h)/.ssh", "\(h)/.gnupg",
            "\(h)/Library/Application Scripts", "\(h)/Library/Application Support",
            "\(h)/Library/Application Support/CrashReporter",
            "\(h)/Library/Caches", "\(h)/Library/Containers", "\(h)/Library/Group Containers",
            "\(h)/Library/HTTPStorages", "\(h)/Library/LaunchAgents", "\(h)/Library/Logs",
            "\(h)/Library/Logs/DiagnosticReports", "\(h)/Library/Preferences",
            "\(h)/Library/Preferences/ByHost", "\(h)/Library/Saved Application State", "\(h)/Library/WebKit",
            "/Library/Application Support", "/Library/Application Support/CrashReporter",
            "/Library/Caches", "/Library/LaunchAgents", "/Library/LaunchDaemons",
            "/Library/Logs", "/Library/Logs/DiagnosticReports", "/Library/Preferences",
            "/Library/PrivilegedHelperTools", "/Users/Shared", "/Users/Shared/Library/Application Support"
        ]
        if criticalRoots.contains(path) { return true }

        if Self.swiftDataDefaultStoreFiles.contains(lowerName) {
            let parent = stdURL.deletingLastPathComponent().path
            if parent == "\(h)/Library/Application Support" || parent == "/Library/Application Support" {
                return true
            }
        }

        if Self.protectedSystemExactNames.contains(lowerName)
            || Self.protectedSystemPrefixes.contains(where: { lowerName.hasPrefix($0) }) {
            return true
        }
        let targetIsApple = appInfo.bundleIdentifier.lowercased().hasPrefix("com.apple.")
        if !targetIsApple && (lowerName.hasPrefix("com.apple.") || lowerName.hasPrefix("group.com.apple.")) {
            return true
        }

        let targetStdPath = appInfo.path.standardizedFileURL.path
        let topLevelAppPath = resolvedTopLevelAppURL().path
        if stdURL.pathExtension == "app" && path != targetStdPath && path != topLevelAppPath {
            if siblingApps.contains(where: { $0.standardizedPath == path }) {
                return true
            }
        }

        if isSharedVendorContainer(stdURL) {
            return true
        }

        // 1. Protect sibling explicit force paths (e.g. ~/Library/Application Support/Code vs Code - Insiders)
        let matchesTargetForcePath = cached.knownForcePaths.contains { forcePath in
            path == forcePath || path.hasPrefix(forcePath + "/")
        }
        if !matchesTargetForcePath {
            for sibling in siblingApps {
                if sibling.knownForcePaths.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
                    return true
                }
            }
        }

        let lowerStem = (lowerName as NSString).deletingPathExtension
        let itemStemFormatted = lowerStem.pearFormat()
        let itemFullFormatted = stdURL.lastPathComponent.pearFormat()

        // 2. Protect sibling bundle identifiers (never bypassing when target's bundleId contains sibling's!)
        if !itemFullFormatted.isEmpty {
            let targetMatchesBundle = cached.useBundleIdentifier
                && !cached.rawBundleId.isEmpty
                && Self.matchesBundleIdentifier(
                    rawBundleId: cached.rawBundleId,
                    formattedBundleId: cached.formattedBundleId,
                    itemLower: lowerName,
                    itemStemLower: lowerStem,
                    itemFullFormatted: itemFullFormatted,
                    itemStemFormatted: itemStemFormatted
                )

            for sibling in siblingApps {
                for (sibRawBundle, sibFmtBundle) in zip(sibling.rawBundleIds, sibling.formattedBundleIds) {
                    guard sibFmtBundle.count >= 5 else { continue }
                    if !cached.rawBundleId.isEmpty && sibRawBundle == cached.rawBundleId {
                        continue
                    }
                    if Self.matchesBundleIdentifier(
                        rawBundleId: sibRawBundle,
                        formattedBundleId: sibFmtBundle,
                        itemLower: lowerName,
                        itemStemLower: lowerStem,
                        itemFullFormatted: itemFullFormatted,
                        itemStemFormatted: itemStemFormatted
                    ) {
                        // Only allow target to win if target matches AND is strictly more specific
                        // (e.g. target=org.mozilla.firefox.nightly, sibling=org.mozilla.firefox, item=org.mozilla.firefox.nightly.plist)
                        if targetMatchesBundle && cached.rawBundleId.count > sibRawBundle.count {
                            continue
                        }
                        return true
                    }
                }
            }
        }

        // 3. Protect sibling app/folder names (both directly and as immediate child of Library container roots,
        // so scanDirectory at depth 1 never matches or recurses into ~/Library/Application Support/<SiblingApp>)
        var namesToCheck: [(raw: String, stem: String, fullFmt: String, stemFmt: String)] = [
            (lowerName, lowerStem, itemFullFormatted, itemStemFormatted)
        ]
        if let rootChild = Self.immediateChildUnderStandardLibraryRoot(of: path) {
            let childLower = rootChild.lowercased()
            if childLower != lowerName {
                let childStem = (childLower as NSString).deletingPathExtension
                namesToCheck.append((childLower, childStem, rootChild.pearFormat(), childStem.pearFormat()))
            }
        }

        for candidate in namesToCheck {
            let isTargetsOwnName = cached.knownRawFolderNames.contains(candidate.raw)
                || cached.knownRawFolderNames.contains(candidate.stem)
                || (candidate.stemFmt.count >= 4 && (
                    cached.knownFormattedFolderNames.contains(candidate.stemFmt)
                    || cached.knownFormattedFolderNames.contains(candidate.fullFmt)
                ))
            if isTargetsOwnName {
                continue
            }

            for sibling in siblingApps {
                if sibling.knownRawFolderNames.contains(candidate.raw)
                    || sibling.knownRawFolderNames.contains(candidate.stem) {
                    return true
                }
                if candidate.stemFmt.count >= 4 && (
                    sibling.knownFormattedFolderNames.contains(candidate.stemFmt)
                    || sibling.knownFormattedFolderNames.contains(candidate.fullFmt)
                ) {
                    return true
                }
            }
        }

        return false
    }

    public func matchesApp(normalizedItemName: String, scannedItemURL: URL) -> Bool {
        if isExcludedByForceCondition(scannedItemURL) {
            return false
        }

        for cond in conditions {
            if cached.useBundleIdentifier
                && cond.matches(bundleIdentifier: appInfo.bundleIdentifier, formattedBundleId: cached.formattedBundleId) {
                if cond.exclude.contains(where: { normalizedItemName.contains($0) }) {
                    return false
                }
                if cond.include.contains(where: { normalizedItemName.contains($0) }) {
                    return true
                }
            }
        }

        let isStrict = sensitivity == .strict
        let rawTokens = Self.extractBoundaryTokens(from: scannedItemURL.lastPathComponent)

        for entitlement in cached.formattedEntitlements {
            if matchesIdentifier(entitlement, normalizedItemName: normalizedItemName, rawTokens: rawTokens, strictOnly: isStrict) {
                return true
            }
        }

        if appInfo.webApp {
            return cached.useBundleIdentifier && !cached.formattedBundleId.isEmpty && normalizedItemName.contains(cached.formattedBundleId)
        }

        let fullBundleMatch = !cached.formattedBundleId.isEmpty && normalizedItemName.contains(cached.formattedBundleId)

        let appNameMatch = matchesIdentifier(cached.formattedAppName, normalizedItemName: normalizedItemName, rawTokens: rawTokens, strictOnly: isStrict)
        let pathNameMatch = matchesIdentifier(cached.pathComponentName, normalizedItemName: normalizedItemName, rawTokens: rawTokens, strictOnly: isStrict)
        let lettersMatch: Bool
        if let lettersOnly = cached.appNameLettersOnly {
            lettersMatch = matchesIdentifier(lettersOnly, normalizedItemName: normalizedItemName, rawTokens: rawTokens, strictOnly: isStrict)
        } else {
            lettersMatch = false
        }

        let twoComponentMatch: Bool
        if sensitivity != .strict && cached.bundleLastTwoComponents.count >= 5 {
            let rawParts = appInfo.bundleIdentifier.components(separatedBy: ".").map { $0.lowercased() }
            let isGenericLeaf = rawParts.count >= 3
                && Self.sharedMultiAppVendors.contains(rawParts[1].pearFormat())
                && Self.genericBundleLeaves.contains(rawParts.last ?? "")
            twoComponentMatch = !isGenericLeaf && normalizedItemName.contains(cached.bundleLastTwoComponents)
        } else {
            twoComponentMatch = false
        }

        let companyMatch: Bool
        if sensitivity == .deep, !isSharedVendor, let company = cached.formattedCompanyName, company.count >= 5 {
            companyMatch = normalizedItemName.contains(company)
        } else {
            companyMatch = false
        }

        let teamMatch: Bool
        if sensitivity == .deep, !isSharedTeamId, let team = cached.formattedTeamIdentifier, team.count >= 5 {
            teamMatch = normalizedItemName.contains(team)
        } else {
            teamMatch = false
        }

        let baseBundleMatch: Bool
        if let base = cached.formattedBaseBundleId, base.count >= 5 {
            baseBundleMatch = normalizedItemName.contains(base)
        } else {
            baseBundleMatch = false
        }

        let strippedMatch: Bool
        if sensitivity != .strict, let stripped = cached.formattedAppNameStripped {
            strippedMatch = matchesIdentifier(stripped, normalizedItemName: normalizedItemName, rawTokens: rawTokens, strictOnly: false)
        } else {
            strippedMatch = false
        }

        return (cached.useBundleIdentifier && fullBundleMatch)
            || appNameMatch || pathNameMatch || lettersMatch
            || twoComponentMatch || companyMatch || teamMatch || baseBundleMatch || strippedMatch
    }

    /// Validates that a bundle identifier is strong enough for matching:
    /// minimum length >= 6, >= 2 non-empty dot-separated components, and at least one
    /// non-TLD core segment with >= 3 alphanumeric characters.
    public static func isValidBundleIdentifier(_ bundleId: String) -> Bool {
        let trimmed = bundleId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 6 else { return false }
        guard !trimmed.contains(where: { $0.isWhitespace || $0 == "/" }) else { return false }
        let parts = trimmed.components(separatedBy: ".")
        guard parts.count >= 2 else { return false }
        guard parts.allSatisfy({ !$0.isEmpty }) else { return false }
        let coreSegments = parts.dropFirst()
        return coreSegments.contains { segment in
            segment.filter { $0.isLetter || $0.isNumber }.count >= 3
        }
    }

    /// Computes a safe letters-only app name only when purely trailing version digits were stripped,
    /// the remaining letters are >= 6 characters, and the result is not a generic stopword
    /// (prevents e.g. `"1Password"` -> `"password"`).
    public static func safeLettersOnlyName(formattedAppName: String) -> String? {
        let letters = formattedAppName.filter { $0.isLetter }
        guard letters != formattedAppName else { return nil }
        guard letters.count >= 6 else { return nil }
        guard !genericNameStopwords.contains(letters) else { return nil }
        guard formattedAppName.hasPrefix(letters) else { return nil }
        let trailing = formattedAppName.dropFirst(letters.count)
        guard !trailing.isEmpty, trailing.allSatisfy(\.isNumber) else { return nil }
        return letters
    }

    private static func matchesBundleIdentifier(
        rawBundleId: String,
        formattedBundleId: String,
        itemLower: String,
        itemStemLower: String,
        itemFullFormatted: String,
        itemStemFormatted: String
    ) -> Bool {
        if rawBundleId.contains(".") {
            if itemLower == rawBundleId || itemStemLower == rawBundleId {
                return true
            }
            for sep in [".", "-", "_"] {
                let prefix = rawBundleId + sep
                if itemLower.hasPrefix(prefix) || itemStemLower.hasPrefix(prefix) {
                    return true
                }
            }
            let groupPrefix = "group." + rawBundleId
            if itemLower == groupPrefix
                || itemStemLower == groupPrefix
                || itemLower.hasPrefix(groupPrefix + ".")
                || itemLower.hasPrefix(groupPrefix + "-") {
                return true
            }
            return itemStemFormatted == formattedBundleId || itemFullFormatted == formattedBundleId
        }
        return itemStemFormatted == formattedBundleId || itemFullFormatted == formattedBundleId
    }

    private static func nonVendorForcePaths(
        forBundleId rawBundleId: String,
        formattedBundleId: String,
        conditions: [AppCondition]
    ) -> [String] {
        guard isValidBundleIdentifier(rawBundleId) else { return [] }
        var paths: [String] = []
        for cond in conditions where cond.matches(bundleIdentifier: rawBundleId, formattedBundleId: formattedBundleId) {
            for forcePath in cond.includeForcePaths {
                let leafFmt = URL(fileURLWithPath: forcePath).lastPathComponent.pearFormat()
                if !sharedMultiAppVendors.contains(leafFmt) {
                    paths.append(forcePath)
                }
            }
        }
        return paths
    }

    private static func buildKnownFolderNames(
        appName: String,
        pathName: String,
        forcePaths: [String]
    ) -> (raw: Set<String>, formatted: Set<String>) {
        var rawNames = Set<String>()
        var formattedNames = Set<String>()

        func add(_ name: String) {
            let lower = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let fmt = lower.pearFormat()
            guard lower.count >= 3, !sharedMultiAppVendors.contains(fmt) else { return }
            rawNames.insert(lower)
            if fmt.count >= 3 {
                formattedNames.insert(fmt)
            }
        }

        add(appName)
        add(pathName)
        for fp in forcePaths {
            add(URL(fileURLWithPath: fp).lastPathComponent)
        }
        return (rawNames, formattedNames)
    }

    private static func immediateChildUnderStandardLibraryRoot(of path: String) -> String? {
        let h = homePath
        let prefixes = [
            "\(h)/Library/Application Support/",
            "\(h)/Library/Caches/",
            "\(h)/Library/Logs/",
            "\(h)/Library/Preferences/",
            "\(h)/Library/Saved Application State/",
            "\(h)/Library/HTTPStorages/",
            "\(h)/Library/WebKit/",
            "\(h)/Library/Containers/",
            "/Library/Application Support/",
            "/Library/Caches/",
            "/Library/Logs/"
        ]
        for prefix in prefixes where path.hasPrefix(prefix) {
            let rest = path.dropFirst(prefix.count)
            guard !rest.isEmpty else { return nil }
            let first = rest.split(separator: "/", maxSplits: 1).first.map(String.init)
            return first
        }
        return nil
    }

    private static func removeRedundantNestedURLs(_ urls: Set<URL>) -> [URL] {
        let sorted = urls.sorted { $0.path.count < $1.path.count }
        var kept: [URL] = []
        for url in sorted {
            let p = url.path
            let covered = kept.contains { parent in
                let pp = parent.path.hasSuffix("/") ? parent.path : parent.path + "/"
                return p.hasPrefix(pp)
            }
            if !covered {
                kept.append(url)
            }
        }
        return kept
    }
}
