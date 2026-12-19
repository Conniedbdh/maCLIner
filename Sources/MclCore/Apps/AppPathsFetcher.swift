import Foundation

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
        let formattedBundleId: String
        let formattedCompany: String?
        let formattedTeamId: String?
    }

    private struct CachedIdentifiers: Sendable {
        let formattedBundleId: String
        let bundleLastTwoComponents: String
        let formattedAppName: String
        let formattedAppNameStripped: String?
        let appNameLettersOnly: String
        let pathComponentName: String
        let useBundleIdentifier: Bool
        let formattedCompanyName: String?
        let formattedEntitlements: [String]
        let formattedTeamIdentifier: String?
        let formattedBaseBundleId: String?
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
    private let conditions: [AppCondition]
    private let skipConditions: [SkipCondition]

    public init(
        appInfo: AppInfo,
        allApps: [AppInfo],
        locations: Locations = Locations(),
        sensitivity: SearchSensitivityLevel? = nil,
        searchTextContent: Bool? = nil
    ) {
        self.appInfo = appInfo
        self.locations = locations
        let cfg = ConfigStore.shared.current
        self.sensitivity = sensitivity ?? cfg.searchSensitivity
        self.searchTextContent = searchTextContent ?? cfg.searchTextContent
        self.conditions = SearchConditions.appConditions()
        self.skipConditions = SearchConditions.skipConditions()

        let formattedBundleId = appInfo.bundleIdentifier.pearFormat()
        let bundleComponents = appInfo.bundleIdentifier
            .components(separatedBy: ".")
            .compactMap { $0 != "-" ? $0.lowercased() : nil }
        let bundleLastTwo = bundleComponents.suffix(2).joined()
        let formattedAppName = appInfo.appName.pearFormat()
        let appNameLettersOnly = formattedAppName.filter { $0.isLetter }
        let pathComponentName = appInfo.path.lastPathComponent.replacingOccurrences(of: ".app", with: "").pearFormat()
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

        self.cached = CachedIdentifiers(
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
            formattedBaseBundleId: formattedBaseBundle
        )

        let targetStdPath = appInfo.path.standardizedFileURL.path
        let targetBundleLower = appInfo.bundleIdentifier.lowercased()
        var siblings: [SiblingAppIdentity] = []
        var companies = Set<String>()
        var teams = Set<String>()

        for other in allApps {
            let otherPath = other.path.standardizedFileURL.path
            if otherPath == targetStdPath { continue }
            if !targetBundleLower.isEmpty && other.bundleIdentifier.lowercased() == targetBundleLower { continue }

            let parts = other.bundleIdentifier.components(separatedBy: ".")
            let otherCompany = parts.count >= 3 ? parts[1].pearFormat() : nil
            let otherTeam = other.teamIdentifier?.pearFormat()
            if let c = otherCompany, !c.isEmpty { companies.insert(c) }
            if let t = otherTeam, !t.isEmpty { teams.insert(t) }

            siblings.append(SiblingAppIdentity(
                standardizedPath: otherPath,
                formattedBundleId: other.bundleIdentifier.pearFormat(),
                formattedCompany: otherCompany,
                formattedTeamId: otherTeam
            ))
        }

        self.siblingApps = siblings
        self.siblingCompanies = companies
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

            // 2. Containers by bundle ID & UUID metadata
            for c in self.findContainers() where !self.isExcludedByForceCondition(c) {
                collected.insert(c.standardizedFileURL)
            }

            // 3. Force-include condition paths
            for cond in self.conditions {
                if self.cached.useBundleIdentifier && self.cached.formattedBundleId.contains(cond.bundleId) {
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
        let std = appInfo.path.standardizedFileURL
        if appInfo.wrapped && std.deletingLastPathComponent().lastPathComponent == "Wrapper" {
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

    private static let protectedHomeDotfiles: Set<String> = [
        ".ds_store", ".localized", ".cfusertextencoding", ".trash",
        ".config", ".local", ".cache", ".ssh", ".gnupg",
        ".zshrc", ".zprofile", ".zshenv", ".zsh_history",
        ".bashrc", ".bash_profile", ".bash_history", ".profile",
        ".gitconfig", ".gitignore", ".viminfo", ".lesshst"
    ]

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
            guard fm.fileExists(atPath: itemURL.path, isDirectory: &isDir) else { continue }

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
            guard cached.useBundleIdentifier && cached.formattedBundleId.contains(cond.bundleId) else { continue }
            for excluded in cond.excludeForce {
                let exPath = excluded.standardizedFileURL.path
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

        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let fileSize = attrs[.size] as? NSNumber,
              fileSize.int64Value > 0 && fileSize.int64Value <= 256 * 1024 else {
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
        if candidate.count < 5 {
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

        let itemStemFormatted = ((stdURL.lastPathComponent as NSString).deletingPathExtension).pearFormat()
        let itemFullFormatted = stdURL.lastPathComponent.pearFormat()
        let targetBundleFormatted = cached.formattedBundleId
        if !itemFullFormatted.isEmpty {
            for sibling in siblingApps {
                let sibBundle = sibling.formattedBundleId
                guard sibBundle.count >= 5 else { continue }
                if !targetBundleFormatted.isEmpty && (sibBundle == targetBundleFormatted || targetBundleFormatted.contains(sibBundle)) {
                    continue
                }
                if itemFullFormatted == sibBundle || itemStemFormatted == sibBundle || itemFullFormatted.hasPrefix(sibBundle) {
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
            if cached.useBundleIdentifier && cached.formattedBundleId.contains(cond.bundleId) {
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
            return !cached.formattedBundleId.isEmpty && normalizedItemName.contains(cached.formattedBundleId)
        }

        let fullBundleMatch = !cached.formattedBundleId.isEmpty && normalizedItemName.contains(cached.formattedBundleId)

        let appNameMatch = matchesIdentifier(cached.formattedAppName, normalizedItemName: normalizedItemName, rawTokens: rawTokens, strictOnly: isStrict)
        let pathNameMatch = matchesIdentifier(cached.pathComponentName, normalizedItemName: normalizedItemName, rawTokens: rawTokens, strictOnly: isStrict)
        let lettersMatch = matchesIdentifier(cached.appNameLettersOnly, normalizedItemName: normalizedItemName, rawTokens: rawTokens, strictOnly: isStrict)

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

    private static func isValidBundleIdentifier(_ bundleId: String) -> Bool {
        let parts = bundleId.components(separatedBy: ".")
        return parts.count == 1 ? bundleId.count >= 5 : true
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
