import Foundation
import Darwin

public enum BundleRemovability: Sendable, Equatable {
    case removable
    case requiresSudo(reason: String)
    case blocked(reason: String)
}

public struct TrashResult: Sendable {
    public let success: Bool
    public let trashedCount: Int
    public let skippedProtectedCount: Int
    public let bundleFolderPath: String?
    public let error: String?
    public let trashedURLs: [URL]

    public init(
        success: Bool,
        trashedCount: Int,
        skippedProtectedCount: Int,
        bundleFolderPath: String?,
        error: String?,
        trashedURLs: [URL] = []
    ) {
        self.success = success
        self.trashedCount = trashedCount
        self.skippedProtectedCount = skippedProtectedCount
        self.bundleFolderPath = bundleFolderPath
        self.error = error
        self.trashedURLs = trashedURLs
    }
}

public final class TrashManager: Sendable {
    public static let shared = TrashManager()

    /// Maximum number of `/bin/mv` pairs per privileged `sudo` invocation (prevents `ARG_MAX` / `E2BIG`).
    public static let privilegedMoveBatchSize = 150
    /// Maximum shell command length in UTF-8 bytes per privileged `sudo` invocation.
    public static let privilegedMoveMaxCommandBytes = 65_536

    private let selfProtection: SelfProtection
    private let configStore: ConfigStore
    private let sudoRunner: SudoRunner

    public init(
        selfProtection: SelfProtection = .shared,
        configStore: ConfigStore = .shared,
        sudoRunner: SudoRunner = .shared
    ) {
        self.selfProtection = selfProtection
        self.configStore = configStore
        self.sudoRunner = sudoRunner
    }

    // MARK: - 4-Layer Protected Path Definitions

    /// Layer A: Protected subtree prefixes — blocks the directory AND all descendants.
    /// Note: `/usr` is enforced with a narrow exception for `/usr/local/*` children
    /// (while `/usr/local` and `/usr/local/bin` themselves remain blocked in Layer B).
    /// Note: `/var/db` and `/private/var/db` have a narrow opt-in allowlist ONLY for
    /// third-party PKG receipts (`/private/var/db/receipts/<third-party>.{plist,bom}`)
    /// when `allowThirdPartyPkgReceipts: true` is explicitly passed by `PKGManager`.
    public static var protectedSubtreePrefixes: Set<String> {
        let h = homePath
        return [
            "/System",
            "/bin",
            "/sbin",
            "/usr/bin",
            "/usr/sbin",
            "/usr/lib",
            "/usr/libexec",
            "/usr/share",
            "/usr",
            "/dev",
            "/etc",
            "/private/etc",
            "/var/db",
            "/private/var/db",
            "/var/audit",
            "/private/var/audit",
            "/var/root",
            "/private/var/root",
            "/Library/Apple",
            "/Library/Keychains",
            "/Library/Extensions",
            "/Library/SystemExtensions",
            "/Library/StagedExtensions",
            "/Library/Security",
            "/Library/DirectoryServices",
            "/Library/Filesystems",
            "/Library/Updates",
            "/macOS Install Data",
            "/Applications/Safari.app",
            "/Applications/Utilities",
            "\(h)/.ssh",
            "\(h)/.gnupg",
            "\(h)/.aws",
            "\(h)/.kube",
            "\(h)/.local/bin",
            "\(h)/Library/Keychains",
            "\(h)/Library/Accounts",
            "\(h)/Library/Passwords",
            "\(h)/Library/Security",
            "\(h)/Library/Cookies",
            "\(h)/Library/Mobile Documents",
            "\(h)/Library/CloudStorage",
            "\(h)/Library/Mail",
            "\(h)/Library/Messages",
            "\(h)/Library/Calendars",
            "\(h)/Library/Contacts",
            "\(h)/Library/Notes",
            "\(h)/Library/Photos",
            "\(h)/Library/VoiceMemos",
            "\(h)/Library/Safari",
            "\(h)/Library/HomeKit",
            "\(h)/Library/Health",
            "\(h)/Library/Application Support/MobileSync/Backup",
            "\(h)/Documents",
            "\(h)/Desktop",
            "\(h)/Pictures",
            "\(h)/Music",
            "\(h)/Movies",
            "\(h)/Library/Developer/Xcode/Archives",
            "\(h)/.ollama/models",
            "\(h)/.cache/huggingface",
            "\(h)/.claude",
            "\(h)/.codex",
            "\(h)/.gemini"
        ]
    }

    /// Layer B: Container roots that cannot be deleted themselves (though verified children can).
    public static var protectedExactPaths: Set<String> {
        let h = homePath
        return [
            "/",
            "/Applications",
            "/Library",
            "/Users",
            "/Users/Shared",
            "/Volumes",
            "/opt",
            "/opt/homebrew",
            "/opt/homebrew/bin",
            "/usr/local",
            "/usr/local/bin",
            "/var",
            "/private",
            "/private/var",
            "/tmp",
            "/private/tmp",
            "/var/tmp",
            "/private/var/tmp",
            "/var/folders",
            "/private/var/folders",
            "/var/log",
            "/private/var/log",
            h,
            "\(h)/Applications",
            "\(h)/Downloads",
            "\(h)/Library",
            "\(h)/.Trash",
            "\(h)/.config",
            "\(h)/.local",
            "\(h)/.cache",
            "\(h)/Library/Application Support",
            "\(h)/Library/Caches",
            "\(h)/Library/Containers",
            "\(h)/Library/Group Containers",
            "\(h)/Library/LaunchAgents",
            "\(h)/Library/Logs",
            "\(h)/Library/Preferences",
            "\(h)/Library/Saved Application State",
            "\(h)/Library/WebKit",
            "\(h)/Library/HTTPStorages",
            "\(h)/Library/Application Scripts",
            "/Library/Application Support",
            "/Library/Caches",
            "/Library/LaunchAgents",
            "/Library/LaunchDaemons",
            "/Library/Logs",
            "/Library/Preferences",
            "/Library/PrivilegedHelperTools"
        ]
    }

    /// Precomputed lowercased firmlink-expanded sets for static Layer A and Layer B paths
    /// so `isSafeToDelete` / `containsProtectedPath` avoid rebuilding ~120 normalized paths on every call.
    private static let cachedLayerALower: Set<String> = expandedLowercasedSet(protectedSubtreePrefixes)
    private static let cachedLayerBLower: Set<String> = expandedLowercasedSet(protectedExactPaths)

    /// Normalizes a raw absolute path before validation:
    /// strips trailing `/`, collapses `.` and `..`, rejects empty/relative paths and control chars (`\0`, `\n`, `\r`).
    public static func normalizePath(_ rawPath: String) -> String? {
        normalizeAbsolutePath(rawPath)
    }

    private static let sipOrImmutableFlags: UInt32 =
        UInt32(SF_RESTRICTED)
        | UInt32(SF_IMMUTABLE)
        | UInt32(SF_APPEND)
        | UInt32(UF_IMMUTABLE)
        | UInt32(UF_APPEND)

    /// Checks via `lstat` `st_flags` and `getxattr` (`com.apple.rootless`, `XATTR_NOFOLLOW`)
    /// whether an existing path is SIP-protected or immutable/append-only.
    public static func isSIPOrImmutable(atPath path: String) -> Bool {
        guard let normalized = normalizeAbsolutePath(path) else {
            return false
        }
        var st = stat()
        if lstat(normalized, &st) == 0, (st.st_flags & sipOrImmutableFlags) != 0 {
            return true
        }
        return getxattr(normalized, "com.apple.rootless", nil, 0, 0, XATTR_NOFOLLOW) >= 0
    }

    /// Returns `true` if `path` is a strict ancestor directory that contains any Layer A protected path
    /// or any `SelfProtection` path (bidirectional protection).
    public func containsProtectedPath(_ path: String) -> Bool {
        guard let lexical = Self.normalizePath(path) else {
            return true
        }
        if selfProtection.containsProtectedPath(lexical) {
            return true
        }
        let resolved = resolvePathIncludingDanglingSymlink(lexical)
        if selfProtection.containsProtectedPath(resolved) {
            return true
        }

        let candidateVariants = Set(
            macOSPathVariantsLowercased(lexical) + macOSPathVariantsLowercased(resolved)
        )
        let layerAVariantsLower = Self.cachedLayerALower

        for candidate in candidateVariants {
            if candidate == "/" {
                return true
            }
            let prefix = candidate + "/"
            for protected in layerAVariantsLower {
                if protected.hasPrefix(prefix) {
                    return true
                }
            }
        }
        return false
    }

    /// 4-Layer path validator:
    /// 1. Strict lexical normalization & control-char/relative-path rejection
    /// 2. Dual lexical + symlink-resolved + macOS firmlink + APFS case-insensitive validation
    /// 3. Layer A (subtree), Layer B (exact container roots + config app folders + SelfProtection), and bidirectional ancestor check
    /// 4. SIP / immutable (`lstat` flags + `com.apple.rootless` xattr) pre-check
    public func isSafeToDelete(_ path: String, allowThirdPartyPkgReceipts: Bool = false) -> Bool {
        // Layer 1: Normalize BEFORE all checks
        guard let lexical = Self.normalizePath(path) else {
            return false
        }

        // Layer 2: Resolve symlinks (including dangling final symlinks) & expand macOS firmlink variants
        let resolved = resolvePathIncludingDanglingSymlink(lexical)
        let allVariants = Set(
            macOSPathVariantsLowercased(lexical) + macOSPathVariantsLowercased(resolved)
        )

        // Strict third-party PKG receipt allowlist check (opt-in only for PKGManager)
        let isAllowedPkgReceipt = allowThirdPartyPkgReceipts
            && isStrictThirdPartyPkgReceipt(lexical: lexical, resolved: resolved)

        // SelfProtection check (both exact/descendant and ancestor)
        if selfProtection.isProtectedPath(lexical) || selfProtection.isProtectedPath(resolved) {
            return false
        }

        let layerALower = Self.cachedLayerALower
        let staticLayerBLower = Self.cachedLayerBLower

        // Layer 3a: Layer B exact container root check (static roots + dynamic customAppFolders)
        for variant in allVariants {
            if staticLayerBLower.contains(variant) {
                return false
            }
        }
        for appFolder in configStore.current.expandedAppFolders {
            if let normApp = Self.normalizePath(appFolder) {
                for v in macOSPathVariantsLowercased(normApp) where allVariants.contains(v) {
                    return false
                }
            }
        }

        // Layer 3b: Layer A subtree check (with narrow /usr/local/* and third-party PKG receipt exceptions)
        for variant in allVariants {
            if isBlockedByLayerA(variant, layerALower: layerALower, isAllowedPkgReceipt: isAllowedPkgReceipt) {
                return false
            }
        }

        // Layer 3c: Bidirectional ancestor check (block any directory containing a Layer A or SelfProtection path)
        for variant in allVariants {
            if variant == "/" {
                return false
            }
            let prefix = variant + "/"
            for protected in layerALower {
                if protected.hasPrefix(prefix) {
                    return false
                }
            }
        }

        // Layer 4: SIP / immutable pre-check for existing paths
        if Self.isSIPOrImmutable(atPath: lexical) || Self.isSIPOrImmutable(atPath: resolved) {
            return false
        }

        return true
    }

    private func isBlockedByLayerA(
        _ candidateLower: String,
        layerALower: Set<String>,
        isAllowedPkgReceipt: Bool
    ) -> Bool {
        for protected in layerALower {
            let matchesExact = (candidateLower == protected)
            let matchesDescendant = candidateLower.hasPrefix(protected + "/")
            guard matchesExact || matchesDescendant else { continue }

            // Narrow exception 1: `/usr/local/*` children are allowed (while `/usr`, `/usr/local`, `/usr/local/bin` stay blocked)
            if protected == "/usr" && candidateLower.hasPrefix("/usr/local/") {
                continue
            }

            // Narrow exception 2: verified third-party PKG receipts in `/private/var/db/receipts/<third-party>.{plist,bom}`
            if isAllowedPkgReceipt && (protected == "/var/db" || protected == "/private/var/db") {
                continue
            }

            return true
        }
        return false
    }

    /// Verifies that BOTH lexical and resolved paths denote a direct, non-symlink, non-Apple, non-self
    /// `.plist` or `.bom` receipt file inside `/private/var/db/receipts/`.
    private func isStrictThirdPartyPkgReceipt(lexical: String, resolved: String) -> Bool {
        func canonicalReceiptPath(_ path: String) -> String {
            let lower = path.lowercased()
            if lower.hasPrefix("/var/db/receipts/") {
                return "/private/var/db/receipts/" + String(path.dropFirst("/var/db/receipts/".count))
            }
            return path
        }

        let canonLex = canonicalReceiptPath(lexical)
        let canonRes = canonicalReceiptPath(resolved)

        let lexParent = (canonLex as NSString).deletingLastPathComponent.lowercased()
        let resParent = (canonRes as NSString).deletingLastPathComponent.lowercased()
        guard lexParent == "/private/var/db/receipts",
              resParent == "/private/var/db/receipts" else {
            return false
        }

        let fileName = (canonRes as NSString).lastPathComponent
        let lowerName = fileName.lowercased()
        guard !lowerName.hasPrefix("com.apple.") else {
            return false
        }

        let pkgId: String
        if lowerName.hasSuffix(".plist") {
            pkgId = String(fileName.dropLast(6))
        } else if lowerName.hasSuffix(".bom") {
            pkgId = String(fileName.dropLast(4))
        } else {
            return false
        }

        guard !pkgId.isEmpty,
              !pkgId.hasPrefix("."),
              !selfProtection.isProtectedIdentifier(pkgId) else {
            return false
        }

        // Never allow symlinks inside /private/var/db/receipts to qualify for the receipt allowlist
        if isSymlinkAtPath(lexical) || isSymlinkAtPath(resolved) {
            return false
        }

        return true
    }

    private static func expandedLowercasedSet(_ paths: Set<String>) -> Set<String> {
        var result = Set<String>()
        result.reserveCapacity(paths.count * 2)
        for p in paths {
            guard let norm = normalizeAbsolutePath(p) else { continue }
            for v in macOSPathVariantsLowercased(norm) {
                result.insert(v)
            }
        }
        return result
    }

    /// Checks whether moving or modifying this path requires root privileges.
    public func requiresPrivileges(_ url: URL) -> Bool {
        let path = Self.normalizePath(url.path) ?? url.standardizedFileURL.path
        if isSymlinkAtPath(path) {
            let parent = (path as NSString).deletingLastPathComponent
            return !FileManager.default.isWritableFile(atPath: parent)
        }
        if path.hasPrefix("/Library/")
            || path.hasPrefix("/private/var/db/receipts/")
            || path.hasPrefix("/var/db/receipts/")
            || path.hasPrefix("/usr/local/") {
            let fm = FileManager.default
            let parent = url.deletingLastPathComponent().path
            if !fm.isWritableFile(atPath: path) || !fm.isWritableFile(atPath: parent) {
                return true
            }
        }
        return url.isProtected
    }

    /// Validates that a source path is safe for privileged (`sudo /bin/mv`) movement:
    /// - Canonicalizes leading macOS root firmlinks (`/var`, `/etc`, `/tmp` -> `/private/...`)
    /// - Rejects any symbolic link in any ancestor directory component
    /// - Rejects world-writable non-sticky ancestors
    /// - For root-owned targets (`st_uid == 0`), requires every ancestor to be root-owned and non-world-writable
    ///   to prevent privileged symlink-swap attacks
    /// - Re-verifies SIP/immutable flags right before privileged execution
    public static func validatePrivilegedSourcePath(_ rawPath: String) -> (canonicalPath: String?, error: String?) {
        guard let normalized = normalizeAbsolutePath(rawPath) else {
            return (nil, "Invalid privileged source path")
        }

        // Rewrite macOS root firmlink prefixes to their real /private/... directories
        let canonical: String
        let lower = normalized.lowercased()
        if lower.hasPrefix("/var/") {
            canonical = "/private" + normalized
        } else if lower.hasPrefix("/etc/") {
            canonical = "/private" + normalized
        } else if lower.hasPrefix("/tmp/") {
            canonical = "/private" + normalized
        } else {
            canonical = normalized
        }

        var targetStat = stat()
        let targetLstatRC = lstat(canonical, &targetStat)
        let targetIsRootOwned: Bool
        if targetLstatRC == 0 {
            if isSIPOrImmutable(atPath: canonical) {
                return (nil, "Refused privileged move of SIP or immutable path: \(canonical)")
            }
            targetIsRootOwned = (targetStat.st_uid == 0)
        } else if errno == EACCES || errno == EPERM {
            // Inaccessible to current user (e.g. inside a root-only 0700 directory): treat conservatively as root-owned
            targetIsRootOwned = true
        } else {
            return (nil, "Privileged source path does not exist: \(canonical)")
        }

        // Walk every ancestor component from `/` down to the immediate parent
        let components = canonical.split(separator: "/", omittingEmptySubsequences: true)
        if components.count > 1 {
            var current = ""
            var prevWasStrictRootOnlyDir = false
            for comp in components.dropLast() {
                current += "/\(comp)"
                var ancStat = stat()
                if lstat(current, &ancStat) != 0 {
                    if (errno == EACCES || errno == EPERM) && prevWasStrictRootOnlyDir {
                        // Parent directory is already verified root-owned and non-group/world-writable;
                        // non-root users cannot perform symlink swaps beneath it.
                        break
                    }
                    return (nil, "Inaccessible ancestor directory: \(current)")
                }
                let fileType = ancStat.st_mode & S_IFMT
                if fileType == S_IFLNK {
                    return (nil, "Refused privileged move through symbolic link ancestor: \(current)")
                }
                if fileType != S_IFDIR {
                    return (nil, "Ancestor is not a directory: \(current)")
                }
                let isWorldWritable = (ancStat.st_mode & S_IWOTH) != 0
                let isGroupWritable = (ancStat.st_mode & S_IWGRP) != 0
                let isSticky = (ancStat.st_mode & S_ISVTX) != 0
                if isWorldWritable && !isSticky {
                    return (nil, "Refused privileged move through world-writable ancestor: \(current)")
                }
                if targetIsRootOwned {
                    if ancStat.st_uid != 0 || isWorldWritable {
                        return (nil, "Refused privileged move of root-owned path through user-mutable ancestor: \(current)")
                    }
                }
                prevWasStrictRootOnlyDir = (ancStat.st_uid == 0 && !isGroupWritable && !isWorldWritable)
            }
        }

        return (canonical, nil)
    }

    /// Assigns collision-free destination paths inside `bundleFolderPath` across an entire batch,
    /// using case-insensitive tracking (APFS-safe) so duplicate basenames (`a/foo`, `b/foo-1`, `c/foo`, `d/Foo`)
    /// never collide or overwrite one another.
    public static func assignCollisionFreeDestinations(
        for sources: [URL],
        in bundleFolderPath: String,
        reservedNames: Set<String> = []
    ) -> [(source: URL, dest: String)] {
        let fm = FileManager.default
        var usedDestNames = Set(reservedNames.map { $0.lowercased() })
        var movePairs: [(source: URL, dest: String)] = []
        movePairs.reserveCapacity(sources.count)

        for file in sources {
            let rawBase = file.lastPathComponent
            let base = (rawBase.isEmpty || rawBase == "/" || rawBase == "." || rawBase == "..") ? "item" : rawBase
            var finalName = base
            var suffix = 1
            while usedDestNames.contains(finalName.lowercased())
                || fm.fileExists(atPath: "\(bundleFolderPath)/\(finalName)")
                || isSymlinkAtPath("\(bundleFolderPath)/\(finalName)") {
                finalName = "\(base)-\(suffix)"
                suffix += 1
            }
            usedDestNames.insert(finalName.lowercased())

            let dest = "\(bundleFolderPath)/\(finalName)"
            movePairs.append((source: file, dest: dest))
        }
        return movePairs
    }

    /// Writes a plain-text `restore-paths.txt` manifest (`<name_in_bundle> -> <original_path>\n`)
    /// inside `bundleFolderPath` strictly from the normal unprivileged user process (never via `sudo`).
    @discardableResult
    public static func writeRestorePathsManifest(
        entries: [(destName: String, originalPath: String)],
        in bundleFolderPath: String
    ) throws -> URL {
        let manifestURL = URL(fileURLWithPath: bundleFolderPath, isDirectory: true)
            .appendingPathComponent("restore-paths.txt")
        let content = entries.isEmpty
            ? ""
            : entries.map { "\($0.destName) -> \($0.originalPath)" }.joined(separator: "\n") + "\n"
        try content.write(to: manifestURL, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: manifestURL.path)
        return manifestURL
    }

    /// Recursively preflights `url` (without following symlinks) before any trash mutation:
    /// - Immediately returns `.blocked` if `url` or any descendant has SIP/immutable/append flags
    ///   or `com.apple.rootless` xattr.
    /// - Returns `.requiresSudo` if the parent directory, `url`, or any non-symlink descendant is
    ///   non-writable (`access(..., W_OK)`) or owned by another user.
    /// - Returns `.removable` otherwise.
    public func checkBundleRemovable(at url: URL) -> BundleRemovability {
        guard let normalized = Self.normalizePath(url.path) else {
            return .blocked(reason: "Invalid path")
        }

        let currentUID = geteuid()
        var sudoReason: String? = nil

        let parentPath = (normalized as NSString).deletingLastPathComponent
        if !parentPath.isEmpty, access(parentPath, W_OK) != 0 {
            sudoReason = "Parent directory is not writable: \(parentPath)"
        }

        var rootStat = stat()
        if lstat(normalized, &rootStat) != 0 {
            if errno == EACCES || errno == EPERM {
                return .requiresSudo(reason: "Inaccessible path requires administrator privileges: \(normalized)")
            }
            if let sudoReason {
                return .requiresSudo(reason: sudoReason)
            }
            return .removable
        }

        if (rootStat.st_flags & Self.sipOrImmutableFlags) != 0
            || getxattr(normalized, "com.apple.rootless", nil, 0, 0, XATTR_NOFOLLOW) >= 0 {
            return .blocked(reason: "SIP or immutable item cannot be trashed: \(normalized)")
        }

        let rootType = rootStat.st_mode & S_IFMT
        if currentUID != 0 && rootStat.st_uid != currentUID {
            sudoReason = sudoReason ?? "Item is owned by another user (uid \(rootStat.st_uid)): \(normalized)"
        }
        if rootType == S_IFDIR && access(normalized, R_OK | X_OK) != 0 {
            sudoReason = sudoReason ?? "Directory is not readable: \(normalized)"
        }

        // For non-symlink directories (e.g. `.app` bundles or containers), walk the tree via POSIX fts_open
        // without following symlinks — single stat per entry, zero URL/Foundation allocations.
        if rootType == S_IFDIR {
            let isUnderHome = normalized.lowercased().hasPrefix(homePath.lowercased() + "/")
            if let dupPath = strdup(normalized) {
                defer { free(dupPath) }
                var paths: [UnsafeMutablePointer<CChar>?] = [dupPath, nil]
                if let fts = fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR, nil) {
                    defer { fts_close(fts) }
                    while let ent = fts_read(fts) {
                        let info = Int32(ent.pointee.fts_info)
                        if info == FTS_DP { continue }

                        if info == FTS_DNR || info == FTS_ERR || info == FTS_NS {
                            let err = ent.pointee.fts_errno
                            if err == EACCES || err == EPERM, sudoReason == nil {
                                let p = ent.pointee.fts_path.map { String(cString: $0) } ?? normalized
                                sudoReason = "Inaccessible entry inside bundle: \(p)"
                            }
                            continue
                        }

                        guard let stp = ent.pointee.fts_statp, let cPath = ent.pointee.fts_path else { continue }
                        let st = stp.pointee

                        if (st.st_flags & Self.sipOrImmutableFlags) != 0 {
                            return .blocked(reason: "SIP or immutable item inside bundle: \(String(cString: cPath))")
                        }
                        if (!isUnderHome || st.st_uid == 0),
                           getxattr(cPath, "com.apple.rootless", nil, 0, 0, XATTR_NOFOLLOW) >= 0 {
                            return .blocked(reason: "SIP or immutable item inside bundle: \(String(cString: cPath))")
                        }
                        if sudoReason == nil {
                            if currentUID != 0 && st.st_uid != currentUID {
                                sudoReason = "Entry inside bundle is owned by another user (uid \(st.st_uid)): \(String(cString: cPath))"
                            } else if info == FTS_D && access(cPath, R_OK | X_OK) != 0 {
                                sudoReason = "Subdirectory inside bundle is not readable: \(String(cString: cPath))"
                            }
                        }
                    }
                } else if access(normalized, R_OK | X_OK) != 0 {
                    sudoReason = sudoReason ?? "Directory is not readable: \(normalized)"
                }
            }
        }

        if let sudoReason {
            return .requiresSudo(reason: sudoReason)
        }
        return .removable
    }

    /// Returns `true` if `path` exists (regular file, directory, symlink, etc.) OR cannot be `lstat`-ed
    /// due to `EACCES`/`EPERM` (e.g. an entry inside a root-only `0700` directory requiring `sudo`).
    internal static func pathExistsOrInaccessible(_ path: String) -> Bool {
        guard !path.isEmpty else { return false }
        var p = path
        while p.count > 1 && p.hasSuffix("/") {
            p.removeLast()
        }
        var st = stat()
        if lstat(p, &st) == 0 {
            return true
        }
        return errno == EACCES || errno == EPERM
    }

    private static func isPermissionError(_ error: Error) -> Bool {
        let nsErr = error as NSError
        if nsErr.domain == NSCocoaErrorDomain && (
            nsErr.code == CocoaError.fileWriteNoPermission.rawValue
                || nsErr.code == CocoaError.fileReadNoPermission.rawValue
        ) {
            return true
        }
        if nsErr.domain == NSPOSIXErrorDomain && (
            nsErr.code == Int(EACCES) || nsErr.code == Int(EPERM)
        ) {
            return true
        }
        if let underlying = nsErr.userInfo[NSUnderlyingErrorKey] as? NSError,
           isPermissionError(underlying) {
            return true
        }
        let msg = error.localizedDescription.lowercased()
        return msg.contains("permission") || msg.contains("operation not permitted")
    }

    /// Moves files/folders to Trash:
    /// - Uses native `FileManager.default.trashItem(at:resultingItemURL:)` for standard user-owned items
    ///   (preserving Finder "Put Back" and per-volume `.Trashes/<uid>`).
    /// - Preflights every item with `checkBundleRemovable(at:)` before any mutation so SIP/immutable trees
    ///   are skipped cleanly and non-writable trees route directly to the privileged `sudo` bundle flow.
    /// - For privileged `sudo` moves, moves into `~/.Trash/<bundle>_<ts>/`, restores user ownership via
    ///   `chown -hR`, and writes `restore-paths.txt` from the normal unprivileged user process.
    public func moveToTrash(
        urls: [URL],
        bundleName: String? = nil,
        preCommand: String? = nil,
        forcePrivileged: Bool = false,
        allowThirdPartyPkgReceipts: Bool = false
    ) -> TrashResult {
        let fm = FileManager.default

        // Deduplicate normalized paths while preserving order
        var uniqueURLs: [URL] = []
        var seenInputPaths = Set<String>()
        for url in urls {
            guard let norm = Self.normalizePath(url.path) else {
                continue
            }
            if seenInputPaths.insert(norm.lowercased()).inserted {
                uniqueURLs.append(URL(fileURLWithPath: norm))
            }
        }

        let existing = uniqueURLs.filter { Self.pathExistsOrInaccessible($0.path) }
        let safeURLs = existing.filter {
            isSafeToDelete($0.path, allowThirdPartyPkgReceipts: allowThirdPartyPkgReceipts)
        }
        var skipped = existing.count - safeURLs.count

        guard !safeURLs.isEmpty else {
            return TrashResult(
                success: false,
                trashedCount: 0,
                skippedProtectedCount: skipped,
                bundleFolderPath: nil,
                error: skipped > 0 ? "All selected paths are protected" : "No existing files to delete"
            )
        }

        let trashPath = "\(homePath)/.Trash"
        guard !isSymlinkAtPath(trashPath) else {
            return TrashResult(
                success: false,
                trashedCount: 0,
                skippedProtectedCount: skipped + safeURLs.count,
                bundleFolderPath: nil,
                error: "Refused: ~/.Trash is a symbolic link"
            )
        }

        // Preflight every item BEFORE mutating any file on disk
        let hasPreCommand = !(preCommand?.isEmpty ?? true)
        var unprivilegedURLs: [URL] = []
        var sudoURLs: [URL] = []
        var blockedError: String? = nil

        for url in safeURLs {
            switch checkBundleRemovable(at: url) {
            case .blocked(let reason):
                skipped += 1
                blockedError = blockedError ?? reason
            case .requiresSudo:
                sudoURLs.append(url)
            case .removable:
                if forcePrivileged || requiresPrivileges(url) {
                    sudoURLs.append(url)
                } else {
                    unprivilegedURLs.append(url)
                }
            }
        }

        guard !unprivilegedURLs.isEmpty || !sudoURLs.isEmpty else {
            return TrashResult(
                success: false,
                trashedCount: 0,
                skippedProtectedCount: skipped,
                bundleFolderPath: nil,
                error: blockedError ?? "All selected paths are protected"
            )
        }

        // Execute privileged preCommand and/or authenticate sudo BEFORE mutating any unprivileged files,
        // so cancelling sudo or failing preCommand never leaves a mixed batch half-deleted.
        var preCommandExecuted = false
        var sudoAuthenticated = false
        if !unprivilegedURLs.isEmpty {
            if hasPreCommand, let preCommand {
                let preRes = sudoRunner.runPrivilegedShell(
                    preCommand,
                    reason: "Administrator privileges required to unload system services before trashing."
                )
                if !preRes.success {
                    return TrashResult(
                        success: false,
                        trashedCount: 0,
                        skippedProtectedCount: skipped,
                        bundleFolderPath: nil,
                        error: preRes.output.trimmingCharacters(in: .whitespacesAndNewlines)
                    )
                }
                preCommandExecuted = true
                sudoAuthenticated = true
            } else if !sudoURLs.isEmpty && geteuid() != 0 {
                let validPrivilegedCount = sudoURLs.reduce(0) { acc, url in
                    Self.validatePrivilegedSourcePath(url.path).canonicalPath != nil ? acc + 1 : acc
                }
                if validPrivilegedCount > 0 {
                    let reason = "Privileges needed to move \(validPrivilegedCount) protected item(s) to Trash."
                    guard sudoRunner.authenticateIfNeeded(reason: reason) else {
                        return TrashResult(
                            success: false,
                            trashedCount: 0,
                            skippedProtectedCount: skipped,
                            bundleFolderPath: nil,
                            error: "sudo authentication cancelled or failed"
                        )
                    }
                    sudoAuthenticated = true
                }
            }
        }

        // Unprivileged native Trash (Finder Put Back + external volume .Trashes/<uid>)
        var trashedURLs: [URL] = []
        var nonPermError: String? = nil

        for url in unprivilegedURLs {
            do {
                try fm.trashItem(at: url, resultingItemURL: nil)
                trashedURLs.append(url)
            } catch {
                if Self.isPermissionError(error) {
                    sudoURLs.append(url)
                } else {
                    nonPermError = nonPermError ?? error.localizedDescription
                }
            }
        }

        if sudoURLs.isEmpty {
            if let nonPermError {
                return TrashResult(
                    success: false,
                    trashedCount: trashedURLs.count,
                    skippedProtectedCount: skipped,
                    bundleFolderPath: nil,
                    error: nonPermError,
                    trashedURLs: trashedURLs
                )
            }
            return TrashResult(
                success: !trashedURLs.isEmpty,
                trashedCount: trashedURLs.count,
                skippedProtectedCount: skipped,
                bundleFolderPath: nil,
                error: !trashedURLs.isEmpty ? nil : (blockedError ?? "No existing files to delete"),
                trashedURLs: trashedURLs
            )
        }

        // Ensure ~/.Trash exists (and is not a symlink) from the unprivileged user process
        // so the privileged command can use atomic `/bin/mkdir -m 700 -- <bundle>` without `-p`.
        if !fm.fileExists(atPath: trashPath) {
            try? fm.createDirectory(atPath: trashPath, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        guard !isSymlinkAtPath(trashPath) else {
            return TrashResult(
                success: false,
                trashedCount: trashedURLs.count,
                skippedProtectedCount: skipped + sudoURLs.count,
                bundleFolderPath: nil,
                error: "Refused: ~/.Trash is a symbolic link",
                trashedURLs: trashedURLs
            )
        }

        // Privileged sudo bundle path: `~/.Trash/<bundle>_<ts>/`
        let timestamp = Self.trashTimestampString()

        let rawFolderName = bundleName
            ?? sudoURLs.first?.deletingPathExtension().lastPathComponent
            ?? safeURLs.first?.deletingPathExtension().lastPathComponent
            ?? "macCLIner"
        let cleanFolderName = Self.sanitizeBundleFolderName(rawFolderName)
        var bundleFolderPath = "\(trashPath)/\(cleanFolderName)_\(timestamp)"
        var collisionIdx = 1
        while fm.fileExists(atPath: bundleFolderPath) || isSymlinkAtPath(bundleFolderPath) {
            bundleFolderPath = "\(trashPath)/\(cleanFolderName)_\(timestamp)-\(collisionIdx)"
            collisionIdx += 1
        }

        // Assign collision-free destination names across the batch (case-insensitive for APFS),
        // reserving `restore-paths.txt` so moved items never collide with the manifest.
        let movePairs = Self.assignCollisionFreeDestinations(
            for: sudoURLs,
            in: bundleFolderPath,
            reservedNames: ["restore-paths.txt"]
        )

        // Only move items that still exist on disk and pass privileged ancestor/symlink-swap validation
        var validatedPrivilegedPairs: [(originalURL: URL, sourcePath: String, dest: String)] = []
        var privilegedValidationError: String? = nil

        for pair in movePairs {
            guard Self.pathExistsOrInaccessible(pair.source.path) else {
                continue
            }
            let check = Self.validatePrivilegedSourcePath(pair.source.path)
            if let canonicalSource = check.canonicalPath {
                validatedPrivilegedPairs.append((originalURL: pair.source, sourcePath: canonicalSource, dest: pair.dest))
            } else {
                skipped += 1
                privilegedValidationError = check.error
            }
        }

        guard !validatedPrivilegedPairs.isEmpty else {
            let combinedErr = nonPermError ?? privilegedValidationError ?? "No existing files to delete"
            return TrashResult(
                success: !trashedURLs.isEmpty && nonPermError == nil,
                trashedCount: trashedURLs.count,
                skippedProtectedCount: skipped,
                bundleFolderPath: nil,
                error: (!trashedURLs.isEmpty && nonPermError == nil) ? nil : combinedErr,
                trashedURLs: trashedURLs
            )
        }

        // Authenticate sudo once up front so multi-chunk moves only prompt once
        if !sudoAuthenticated && geteuid() != 0 {
            let reason = "Privileges needed to move \(validatedPrivilegedPairs.count) protected item(s) to Trash."
            guard sudoRunner.authenticateIfNeeded(reason: reason) else {
                return TrashResult(
                    success: false,
                    trashedCount: trashedURLs.count,
                    skippedProtectedCount: skipped,
                    bundleFolderPath: nil,
                    error: "sudo authentication cancelled or failed",
                    trashedURLs: trashedURLs
                )
            }
        }

        let effectivePreCommand = preCommandExecuted ? nil : preCommand
        let moveTuples = validatedPrivilegedPairs.map { (sourcePath: $0.sourcePath, dest: $0.dest) }
        let chunks = Self.chunkPrivilegedMoves(moveTuples)
        let uid = getuid()
        let gid = getgid()
        let quotedBundle = shellQuote(bundleFolderPath)
        // Atomic mkdir without `-p`: fails with EEXIST if path was raced/replaced by a symlink
        let mkdirCmd = "/bin/mkdir -m 700 -- \(quotedBundle)"
        let chownGuardCmd = "if [ -d \(quotedBundle) ] && [ ! -L \(quotedBundle) ]; then /usr/sbin/chown -hR \(uid):\(gid) -- \(quotedBundle); fi"

        if chunks.count == 1 {
            let mvChain = chunks[0].joined(separator: " && ")
            let body: String
            if let effectivePreCommand, !effectivePreCommand.isEmpty {
                body = "( \(effectivePreCommand) ) && \(mkdirCmd) && \(mvChain)"
            } else {
                body = "\(mkdirCmd) && \(mvChain)"
            }
            let fullCmd = "\(body) ; __mcl_rc=$? ; \(chownGuardCmd) ; __mcl_chown_rc=$? ; if [ $__mcl_rc -ne 0 ]; then exit $__mcl_rc; fi ; exit $__mcl_chown_rc"
            let sudoRes = sudoRunner.runPrivilegedShell(
                fullCmd,
                reason: "Privileges needed to move \(validatedPrivilegedPairs.count) protected item(s) to Trash."
            )
            if sudoRes.success {
                let manifestEntries = validatedPrivilegedPairs.map {
                    (destName: URL(fileURLWithPath: $0.dest).lastPathComponent, originalPath: $0.sourcePath)
                }
                _ = try? Self.writeRestorePathsManifest(entries: manifestEntries, in: bundleFolderPath)
                let allTrashed = trashedURLs + validatedPrivilegedPairs.map(\.originalURL)
                return TrashResult(
                    success: nonPermError == nil,
                    trashedCount: allTrashed.count,
                    skippedProtectedCount: skipped,
                    bundleFolderPath: bundleFolderPath,
                    error: nonPermError,
                    trashedURLs: allTrashed
                )
            }
            let partialMovedPairs = validatedPrivilegedPairs.filter {
                fm.fileExists(atPath: $0.dest) || isSymlinkAtPath($0.dest)
            }
            if !partialMovedPairs.isEmpty && fm.isWritableFile(atPath: bundleFolderPath) {
                let manifestEntries = partialMovedPairs.map {
                    (destName: URL(fileURLWithPath: $0.dest).lastPathComponent, originalPath: $0.sourcePath)
                }
                _ = try? Self.writeRestorePathsManifest(entries: manifestEntries, in: bundleFolderPath)
            }
            let allTrashed = trashedURLs + partialMovedPairs.map(\.originalURL)
            return TrashResult(
                success: false,
                trashedCount: allTrashed.count,
                skippedProtectedCount: skipped,
                bundleFolderPath: partialMovedPairs.isEmpty ? nil : bundleFolderPath,
                error: sudoRes.output.trimmingCharacters(in: .whitespacesAndNewlines),
                trashedURLs: allTrashed
            )
        }

        // Multi-chunk privileged move (> 150 pairs or > 64 KB command):
        // prevents ARG_MAX / E2BIG on large PKG or bulk removals, then always fixes ownership with chown -hR.
        var batchError: String? = nil
        for (idx, chunk) in chunks.enumerated() {
            let mvChain = chunk.joined(separator: " && ")
            let cmd: String
            if idx == 0 {
                if let effectivePreCommand, !effectivePreCommand.isEmpty {
                    cmd = "( \(effectivePreCommand) ) && \(mkdirCmd) && \(mvChain)"
                } else {
                    cmd = "\(mkdirCmd) && \(mvChain)"
                }
            } else {
                cmd = mvChain
            }
            let res = sudoRunner.runPrivilegedShell(
                cmd,
                reason: "Privileges needed to move batch \(idx + 1)/\(chunks.count) to Trash."
            )
            if !res.success {
                batchError = res.output.trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }

        // Always restore ownership of moved items in `~/.Trash/<bundle>` after privileged moves finish
        let chownRes = sudoRunner.runPrivilegedShell(
            chownGuardCmd,
            reason: "Restoring Trash ownership for moved items."
        )

        if let batchError {
            let partialMovedPairs = validatedPrivilegedPairs.filter {
                fm.fileExists(atPath: $0.dest) || isSymlinkAtPath($0.dest)
            }
            if chownRes.success && !partialMovedPairs.isEmpty {
                let manifestEntries = partialMovedPairs.map {
                    (destName: URL(fileURLWithPath: $0.dest).lastPathComponent, originalPath: $0.sourcePath)
                }
                _ = try? Self.writeRestorePathsManifest(entries: manifestEntries, in: bundleFolderPath)
            }
            let allTrashed = trashedURLs + partialMovedPairs.map(\.originalURL)
            return TrashResult(
                success: false,
                trashedCount: allTrashed.count,
                skippedProtectedCount: skipped,
                bundleFolderPath: partialMovedPairs.isEmpty ? nil : bundleFolderPath,
                error: batchError,
                trashedURLs: allTrashed
            )
        }

        if !chownRes.success {
            let allTrashed = trashedURLs + validatedPrivilegedPairs.map(\.originalURL)
            return TrashResult(
                success: false,
                trashedCount: allTrashed.count,
                skippedProtectedCount: skipped,
                bundleFolderPath: bundleFolderPath,
                error: "Moved items to Trash, but failed to restore ownership: \(chownRes.output.trimmingCharacters(in: .whitespacesAndNewlines))",
                trashedURLs: allTrashed
            )
        }

        let manifestEntries = validatedPrivilegedPairs.map {
            (destName: URL(fileURLWithPath: $0.dest).lastPathComponent, originalPath: $0.sourcePath)
        }
        _ = try? Self.writeRestorePathsManifest(entries: manifestEntries, in: bundleFolderPath)
        let allTrashed = trashedURLs + validatedPrivilegedPairs.map(\.originalURL)

        return TrashResult(
            success: nonPermError == nil,
            trashedCount: allTrashed.count,
            skippedProtectedCount: skipped,
            bundleFolderPath: bundleFolderPath,
            error: nonPermError,
            trashedURLs: allTrashed
        )
    }

    /// Splits privileged `/bin/mv -- <src> <dst>` commands into safe chunks bounded by both
    /// item count (`privilegedMoveBatchSize`) and command byte length (`privilegedMoveMaxCommandBytes`).
    public static func chunkPrivilegedMoves(
        _ pairs: [(sourcePath: String, dest: String)],
        maxPairsPerChunk: Int = privilegedMoveBatchSize,
        maxCommandBytes: Int = privilegedMoveMaxCommandBytes
    ) -> [[String]] {
        guard !pairs.isEmpty else { return [] }
        let pairLimit = max(1, maxPairsPerChunk)
        let byteLimit = max(1024, maxCommandBytes)

        var chunks: [[String]] = []
        var current: [String] = []
        var currentBytes = 0

        for pair in pairs {
            let cmd = "/bin/mv -- \(shellQuote(pair.sourcePath)) \(shellQuote(pair.dest))"
            let cmdBytes = cmd.utf8.count + 4 // account for " && "
            if !current.isEmpty && (current.count >= pairLimit || currentBytes + cmdBytes > byteLimit) {
                chunks.append(current)
                current = []
                currentBytes = 0
            }
            current.append(cmd)
            currentBytes += cmdBytes
        }

        if !current.isEmpty {
            chunks.append(current)
        }
        return chunks
    }

    private static func trashTimestampString() -> String {
        var t = time(nil)
        var tm = Darwin.tm()
        guard localtime_r(&t, &tm) != nil else { return "0000-00-00_00-00-00" }
        func pad(_ v: Int32) -> String { v < 10 ? "0\(v)" : "\(v)" }
        return "\(Int(tm.tm_year) + 1900)-\(pad(tm.tm_mon + 1))-\(pad(tm.tm_mday))_\(pad(tm.tm_hour))-\(pad(tm.tm_min))-\(pad(tm.tm_sec))"
    }

    private static func sanitizeBundleFolderName(_ raw: String) -> String {
        var cleaned = raw
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: "\0", with: "")
            .replacingOccurrences(of: "\n", with: "_")
            .replacingOccurrences(of: "\r", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") {
            cleaned.removeFirst()
        }
        return cleaned.isEmpty ? "macCLIner" : cleaned
    }

    /// Moves only the *contents* of a directory to Trash, keeping the directory itself intact (Dev cleaner fix).
    /// Guards against symbolic links FIRST (after stripping trailing `/`) and NEVER traverses through a symlink.
    public func trashDirectoryContents(at directoryPath: String, bundleName: String? = nil) -> TrashResult {
        let fm = FileManager.default
        let expanded = expandTilde(directoryPath)

        guard let normalized = Self.normalizePath(expanded) else {
            return TrashResult(
                success: false,
                trashedCount: 0,
                skippedProtectedCount: 1,
                bundleFolderPath: nil,
                error: "Invalid directory path"
            )
        }

        // Symlink guard FIRST (after stripping trailing `/`): NEVER call contentsOfDirectory through a symlink!
        let dirURL = URL(fileURLWithPath: normalized)
        if isSymlinkAtPath(normalized) || ((try? dirURL.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true) {
            return TrashResult(
                success: false,
                trashedCount: 0,
                skippedProtectedCount: 1,
                bundleFolderPath: nil,
                error: "Refused to clear contents of symbolic link directory"
            )
        }

        var st = stat()
        guard lstat(normalized, &st) == 0 else {
            return TrashResult(
                success: false,
                trashedCount: 0,
                skippedProtectedCount: 0,
                bundleFolderPath: nil,
                error: "Directory does not exist"
            )
        }
        guard (st.st_mode & S_IFMT) == S_IFDIR else {
            return TrashResult(
                success: false,
                trashedCount: 0,
                skippedProtectedCount: 1,
                bundleFolderPath: nil,
                error: "Target is not a directory"
            )
        }

        guard isSafeToDelete(normalized) else {
            return TrashResult(
                success: false,
                trashedCount: 0,
                skippedProtectedCount: 1,
                bundleFolderPath: nil,
                error: "Protected directory"
            )
        }

        guard let children = try? fm.contentsOfDirectory(
            at: URL(fileURLWithPath: normalized, isDirectory: true),
            includingPropertiesForKeys: nil,
            options: []
        ) else {
            return TrashResult(
                success: false,
                trashedCount: 0,
                skippedProtectedCount: 0,
                bundleFolderPath: nil,
                error: "Unable to read directory"
            )
        }
        if children.isEmpty {
            return TrashResult(success: true, trashedCount: 0, skippedProtectedCount: 0, bundleFolderPath: nil, error: nil)
        }
        return moveToTrash(urls: children, bundleName: bundleName ?? dirURL.lastPathComponent)
    }
}
