import Foundation
import Darwin

public let homePath: String = FileManager.default.homeDirectoryForCurrentUser.path

public func expandTilde(_ path: String) -> String {
    if path == "~" {
        return homePath
    }
    if path.hasPrefix("~/") {
        return homePath + String(path.dropFirst())
    }
    return path
}

public func abbreviateHome(_ path: String) -> String {
    let h = homePath
    if path == h {
        return "~"
    }
    if path.hasPrefix(h + "/") {
        return "~" + String(path.dropFirst(h.count))
    }
    return path
}

/// Returns `true` if `rawPath` lies inside `~/Library/CloudStorage` or `~/Library/Mobile Documents` (iCloud Drive).
public func isCloudStoragePath(_ rawPath: String) -> Bool {
    let expanded = expandTilde(rawPath)
    guard let normalized = normalizeAbsolutePath(expanded) else { return false }
    let lower = normalized.lowercased()
    let h = homePath.lowercased()
    let cloudRoots = [
        "\(h)/library/cloudstorage",
        "\(h)/library/mobile documents"
    ]
    for root in cloudRoots {
        if lower == root || lower.hasPrefix(root + "/") {
            return true
        }
    }
    return false
}

/// Returns `true` if `path` is a LaunchAgent or LaunchDaemon `.plist` file.
public func isLaunchServicePlistPath(_ path: String) -> Bool {
    let expanded = expandTilde(path)
    let normalized = normalizeAbsolutePath(expanded) ?? expanded
    let lower = normalized.lowercased()
    guard lower.hasSuffix(".plist") else { return false }
    let userAgents = "\(homePath.lowercased())/library/launchagents/"
    return lower.hasPrefix(userAgents)
        || lower.hasPrefix("/library/launchagents/")
        || lower.hasPrefix("/library/launchdaemons/")
}

/// Returns `true` if `path` is a root-owned `/Library/LaunchDaemons/*.plist`.
public func isLaunchDaemonPlistPath(_ path: String) -> Bool {
    let expanded = expandTilde(path)
    let normalized = normalizeAbsolutePath(expanded) ?? expanded
    let lower = normalized.lowercased()
    return lower.hasSuffix(".plist") && lower.hasPrefix("/library/launchdaemons/")
}

/// Builds the canonical `/bin/launchctl bootout` shell command for a plist path,
/// using `system` for root LaunchDaemons and `gui/<uid>` for user LaunchAgents.
public func launchctlBootoutShellCommand(forPlistPath plistPath: String, isSystemDaemon: Bool) -> String {
    let domain = isSystemDaemon ? "system" : "gui/\(getuid())"
    let qPath = shellQuote(plistPath)
    return "(/bin/launchctl bootout \(domain) \(qPath) >/dev/null 2>&1 || /bin/launchctl unload \(qPath) >/dev/null 2>&1 || true)"
}

/// Boots out user LaunchAgent plists immediately via `gui/<uid>`, and returns a combined
/// shell `preCommand` for any root LaunchDaemon plists (`/Library/LaunchDaemons/*.plist`)
/// to be executed inside privileged `TrashManager.moveToTrash(..., preCommand:)`.
public func prepareLaunchServiceBootout(for urls: [URL]) -> String? {
    var systemCommands: [String] = []
    var seen = Set<String>()
    for url in urls {
        let path = normalizeAbsolutePath(url.path) ?? url.path
        guard isLaunchServicePlistPath(path), seen.insert(path.lowercased()).inserted else { continue }
        if isLaunchDaemonPlistPath(path) {
            systemCommands.append(launchctlBootoutShellCommand(forPlistPath: path, isSystemDaemon: true))
        } else {
            let cmd = launchctlBootoutShellCommand(forPlistPath: path, isSystemDaemon: false)
            _ = ProcessRunner.runShellSync(cmd, environment: ProcessRunner.systemEnvironment)
        }
    }
    return systemCommands.isEmpty ? nil : systemCommands.joined(separator: " ; ")
}

/// Strictly normalizes an absolute POSIX path without touching the filesystem:
/// rejects empty/whitespace-only strings, relative paths, and control chars (`\0`, `\n`, `\r`),
/// collapses `.`, `..`, and repeated `/`, and strips trailing `/` (except for root `/`).
public func normalizeAbsolutePath(_ rawPath: String) -> String? {
    guard !rawPath.isEmpty,
          !rawPath.trimmingCharacters(in: .whitespaces).isEmpty else {
        return nil
    }
    for scalar in rawPath.unicodeScalars {
        if scalar.value == 0 || scalar == "\n" || scalar == "\r" {
            return nil
        }
    }
    guard rawPath.hasPrefix("/") else {
        return nil
    }

    var stack: [Substring] = []
    for part in rawPath.split(separator: "/", omittingEmptySubsequences: true) {
        if part == "." { continue }
        if part == ".." {
            if !stack.isEmpty {
                stack.removeLast()
            }
        } else {
            stack.append(part)
        }
    }
    return stack.isEmpty ? "/" : "/" + stack.joined(separator: "/")
}

/// Returns `true` if `rawPath` (after stripping any trailing slash, except `/`) is a symbolic link via `lstat`.
public func isSymlinkAtPath(_ rawPath: String) -> Bool {
    guard !rawPath.isEmpty else { return false }
    var path = rawPath
    while path.count > 1 && path.hasSuffix("/") {
        path.removeLast()
    }
    var st = stat()
    guard lstat(path, &st) == 0 else {
        return false
    }
    return (st.st_mode & S_IFMT) == S_IFLNK
}

/// Expands a normalized absolute path into all macOS firmlink / data-volume canonical variants
/// (lowercased for APFS case-insensitive comparison).
public func macOSPathVariantsLowercased(_ normalizedPath: String) -> [String] {
    let lower = normalizedPath.lowercased()
    var results: [String] = []
    var seen = Set<String>()

    func add(_ p: String) {
        if seen.insert(p).inserted {
            results.append(p)
        }
    }

    add(lower)

    let dataPrefix = "/system/volumes/data"
    if lower == dataPrefix {
        add("/")
    } else if lower.hasPrefix(dataPrefix + "/") {
        let stripped = String(lower.dropFirst(dataPrefix.count))
        add(stripped.isEmpty ? "/" : stripped)
    }

    let firmlinkPairs: [(short: String, priv: String)] = [
        ("/etc", "/private/etc"),
        ("/var", "/private/var"),
        ("/tmp", "/private/tmp")
    ]

    // Apply firmlink expansion across all currently collected variants (including stripped Data volume paths)
    let snapshot = results
    for candidate in snapshot {
        for pair in firmlinkPairs {
            if candidate == pair.short {
                add(pair.priv)
            } else if candidate.hasPrefix(pair.short + "/") {
                add(pair.priv + String(candidate.dropFirst(pair.short.count)))
            } else if candidate == pair.priv {
                add(pair.short)
            } else if candidate.hasPrefix(pair.priv + "/") {
                add(pair.short + String(candidate.dropFirst(pair.priv.count)))
            }
        }
    }

    return results
}

/// Resolves symlinks along `normalizedPath`, including dangling final symlinks
/// (bounded to 40 hops to prevent infinite symlink loops).
public func resolvePathIncludingDanglingSymlink(_ normalizedPath: String) -> String {
    var current = normalizeAbsolutePath(URL(fileURLWithPath: normalizedPath).resolvingSymlinksInPath().path)
        ?? normalizedPath

    var visited = Set<String>()
    for _ in 0..<40 {
        guard visited.insert(current).inserted else { break }
        var st = stat()
        guard lstat(current, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK else {
            break
        }
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let len = readlink(current, &buf, buf.count - 1)
        guard len > 0 else { break }
        let targetBytes = buf.prefix(len).map { UInt8(bitPattern: $0) }
        guard let target = String(bytes: targetBytes, encoding: .utf8), !target.isEmpty else { break }
        let joined: String
        if target.hasPrefix("/") {
            joined = target
        } else {
            let parent = (current as NSString).deletingLastPathComponent
            joined = parent == "/" ? "/\(target)" : "\(parent)/\(target)"
        }
        guard let normTarget = normalizeAbsolutePath(joined) else { break }
        current = normalizeAbsolutePath(URL(fileURLWithPath: normTarget).resolvingSymlinksInPath().path)
            ?? normTarget
    }
    return current
}

public func shellQuote(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

public func formatBytes(_ bytes: Int64) -> String {
    if bytes <= 0 { return "0 B" }
    if bytes < 1_000 { return "\(bytes) B" }
    if bytes < 999_500 {
        let kb = (bytes + 500) / 1_000
        return "\(kb) KB"
    }
    if bytes < 999_950_000 {
        let tenths = (bytes + 50_000) / 100_000
        let whole = tenths / 10
        let frac = tenths % 10
        return frac == 0 ? "\(whole) MB" : "\(whole).\(frac) MB"
    }
    if bytes < 999_995_000_000 {
        let hundredths = (bytes + 5_000_000) / 10_000_000
        let whole = hundredths / 100
        let frac = hundredths % 100
        if frac == 0 { return "\(whole) GB" }
        return frac < 10 ? "\(whole).0\(frac) GB" : "\(whole).\(frac) GB"
    }
    let hundredths = (bytes / 10_000_000_000) + ((bytes % 10_000_000_000) >= 5_000_000_000 ? 1 : 0)
    let whole = hundredths / 100
    let frac = hundredths % 100
    if frac == 0 { return "\(whole) TB" }
    return frac < 10 ? "\(whole).0\(frac) TB" : "\(whole).\(frac) TB"
}

public func formatRelativeDate(_ date: Date) -> String {
    var t = time_t(date.timeIntervalSince1970)
    var tm = Darwin.tm()
    guard localtime_r(&t, &tm) != nil else { return "" }
    let y = Int(tm.tm_year) + 1900
    let m = Int(tm.tm_mon) + 1
    let d = Int(tm.tm_mday)
    let ms = m < 10 ? "0\(m)" : "\(m)"
    let ds = d < 10 ? "0\(d)" : "\(d)"
    return "\(y)-\(ms)-\(ds)"
}

public extension String {
    /// Strips non-alphanumerics and lowercases for normalized app/path matching (Pearcleaner `pearFormat`).
    func pearFormat() -> String {
        // Fast single-pass UTF-8 ASCII path (covers ~99.9% of macOS paths & bundle IDs with zero CharacterSet bridging)
        var asciiBytes: [UInt8] = []
        asciiBytes.reserveCapacity(self.utf8.count)
        var isPureASCII = true
        for b in self.utf8 {
            if b >= 0x80 {
                isPureASCII = false
                break
            }
            if (b >= 0x30 && b <= 0x39) || (b >= 0x61 && b <= 0x7A) {
                asciiBytes.append(b)
            } else if b >= 0x41 && b <= 0x5A {
                asciiBytes.append(b &+ 32)
            }
        }
        if isPureASCII {
            return asciiBytes.isEmpty ? self : String(decoding: asciiBytes, as: UTF8.self)
        }

        let alnum = CharacterSet.alphanumerics
        var result = ""
        result.reserveCapacity(self.count)
        for scalar in self.unicodeScalars {
            if alnum.contains(scalar) {
                result.unicodeScalars.append(scalar)
            }
        }
        result = result.lowercased()
        return result.isEmpty ? self : result
    }
}

public extension URL {
    var isSymlink: Bool {
        if isSymlinkAtPath(path) {
            return true
        }
        guard let values = try? resourceValues(forKeys: [.isSymbolicLinkKey]) else {
            return false
        }
        return values.isSymbolicLink == true
    }

    var isProtected: Bool {
        let fm = FileManager.default
        let parent = deletingLastPathComponent().path
        if isSymlinkAtPath(path) {
            return !fm.isWritableFile(atPath: parent)
        }
        return !fm.isWritableFile(atPath: path) || !fm.isWritableFile(atPath: parent)
    }

    /// Resolves container UUID directory names to their bundle ID from `.com.apple.containermanagerd.metadata.plist`.
    func containerNameByUUID() -> String {
        let metadataURL = appendingPathComponent(".com.apple.containermanagerd.metadata.plist")
        if let dict = NSDictionary(contentsOf: metadataURL) as? [String: Any],
           let identifier = dict["MCMMetadataIdentifier"] as? String, !identifier.isEmpty {
            return identifier
        }
        return lastPathComponent
    }
}

/// Checks via `stat`/`lstat` that `path` is a regular file and NOT an evicted iCloud/FileProvider dataless file (`SF_DATALESS`).
public func regularNonDatalessFileInfo(atPath path: String, followSymlinks: Bool = true) -> (isRegular: Bool, size: Int64) {
    var st = Darwin.stat()
    let rc = followSymlinks ? stat(path, &st) : lstat(path, &st)
    guard rc == 0 else { return (false, 0) }
    guard (st.st_mode & S_IFMT) == S_IFREG else { return (false, 0) }
    guard (st.st_flags & UInt32(SF_DATALESS)) == 0 else { return (false, 0) }
    return (true, Int64(st.st_size))
}

public func isNonDatalessRegularFile(atPath path: String, followSymlinks: Bool = true) -> Bool {
    regularNonDatalessFileInfo(atPath: path, followSymlinks: followSymlinks).isRegular
}

private func darwinConfstrDir(_ name: Int32) -> String? {
    let needed = confstr(name, nil, 0)
    guard needed > 1 else { return nil }
    var buf = [CChar](repeating: 0, count: needed)
    guard confstr(name, &buf, needed) > 0 else { return nil }
    let bytes = buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
    guard var path = String(bytes: bytes, encoding: .utf8), !path.isEmpty else { return nil }
    while path.count > 1 && path.hasSuffix("/") {
        path.removeLast()
    }
    return path
}

/// Returns macOS Darwin user cache & temp directories via `confstr`, with `temporaryDirectory` fallback.
public func darwinCacheAndTempDirs() -> (cacheDir: String, tempDir: String) {
    let fallbackTempURL = FileManager.default.temporaryDirectory
    let fallbackTemp = fallbackTempURL.path.hasSuffix("/")
        ? String(fallbackTempURL.path.dropLast())
        : fallbackTempURL.path
    let tempDir = darwinConfstrDir(_CS_DARWIN_USER_TEMP_DIR) ?? fallbackTemp
    let cacheDir = darwinConfstrDir(_CS_DARWIN_USER_CACHE_DIR)
        ?? (URL(fileURLWithPath: tempDir).deletingLastPathComponent().path + "/C")
    return (cacheDir, tempDir)
}

private struct FileInode: Hashable {
    let dev: dev_t
    let ino: ino_t
}

/// Calculates total allocated size on disk (in bytes) for a file or directory via POSIX `fts_open`/`fts_read`,
/// respecting Task cancellation, skipping `SF_DATALESS` iCloud placeholders, and deduplicating hardlinks.
public func totalSizeOnDisk(for url: URL, followRootSymlink: Bool = false) -> Int64 {
    let baseURL = url.isFileURL ? url : URL(fileURLWithPath: url.path)
    let targetPath = followRootSymlink ? baseURL.resolvingSymlinksInPath().path : baseURL.path
    guard !targetPath.isEmpty else { return 0 }

    var rootStat = Darwin.stat()
    let statRC = followRootSymlink ? stat(targetPath, &rootStat) : lstat(targetPath, &rootStat)
    guard statRC == 0 else { return 0 }

    let rootType = rootStat.st_mode & S_IFMT
    if rootType != S_IFDIR {
        if (rootStat.st_flags & UInt32(SF_DATALESS)) != 0 { return 0 }
        return rootStat.st_blocks > 0 ? Int64(rootStat.st_blocks) * 512 : Int64(rootStat.st_size)
    }

    guard let dupPath = strdup(targetPath) else { return 0 }
    defer { free(dupPath) }
    var paths: [UnsafeMutablePointer<CChar>?] = [dupPath, nil]
    guard let fts = fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else {
        return 0
    }
    defer { fts_close(fts) }

    var total: Int64 = 0
    var itemCount = 0
    var seenInodes = Set<FileInode>()

    while let ent = fts_read(fts) {
        itemCount += 1
        if (itemCount & 0xFF) == 0, Task.isCancelled {
            return 0
        }
        let info = Int32(ent.pointee.fts_info)
        guard info == FTS_F || info == FTS_SL || info == FTS_SLNONE,
              let stp = ent.pointee.fts_statp else {
            continue
        }
        let st = stp.pointee
        if (st.st_flags & UInt32(SF_DATALESS)) != 0 {
            continue
        }
        if info == FTS_F && st.st_nlink > 1 {
            guard seenInodes.insert(FileInode(dev: st.st_dev, ino: st.st_ino)).inserted else {
                continue
            }
        }
        total += st.st_blocks > 0 ? Int64(st.st_blocks) * 512 : Int64(st.st_size)
    }

    return total
}

/// Deduplicates canonical paths (case-insensitive APFS, trailing slashes stripped) and collapses
/// child paths whose ancestor directory is already present in the same batch, preserving order.
public func deduplicateBatchRelatedFiles(_ files: [AppRelatedFile]) -> [AppRelatedFile] {
    guard !files.isEmpty else { return [] }

    var uniqueEntries: [(file: AppRelatedFile, key: String)] = []
    uniqueEntries.reserveCapacity(files.count)
    var seenKeys = Set<String>()

    for file in files {
        let rawPath = file.url.path
        let normalized = normalizeAbsolutePath(rawPath) ?? {
            var p = file.url.standardizedFileURL.path
            while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
            return p
        }()
        let key = normalized.lowercased()
        if seenKeys.insert(key).inserted {
            uniqueEntries.append((file: file, key: key))
        }
    }

    var result: [AppRelatedFile] = []
    result.reserveCapacity(uniqueEntries.count)

    for entry in uniqueEntries {
        let key = entry.key
        var hasAncestor = false
        var cursor = key
        while let slash = cursor.lastIndex(of: "/"), slash != cursor.startIndex {
            cursor = String(cursor[..<slash])
            if seenKeys.contains(cursor) {
                hasAncestor = true
                break
            }
        }
        if !hasAncestor && key != "/" && seenKeys.contains("/") {
            hasAncestor = true
        }
        if !hasAncestor {
            result.append(entry.file)
        }
    }

    return result
}

/// Returns `true` when the selected file batch includes an `.app` bundle (full app uninstall vs cache/log cleanup).
public func containsApplicationBundle(_ files: [AppRelatedFile]) -> Bool {
    files.contains { $0.category == .application }
}

/// Validates a custom application folder path added in Settings.
/// Expands tilde, normalizes, rejects root/home/system subtrees, and verifies an existing directory.
public func validateCustomAppFolder(_ rawPath: String) -> (normalizedPath: String?, error: String?) {
    let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
        return (nil, "Folder path cannot be empty")
    }

    let expanded = expandTilde(trimmed)
    guard let normalized = normalizeAbsolutePath(expanded) else {
        return (nil, "Folder path must be an absolute path")
    }

    let homeLower = (normalizeAbsolutePath(homePath) ?? homePath).lowercased()
    let forbiddenRoots = [
        "/system", "/bin", "/sbin", "/usr", "/etc",
        "/private", "/var", "/dev", "/library"
    ]

    func isForbidden(_ path: String) -> String? {
        let lower = path.lowercased()
        if lower == "/" {
            return "Root directory (/) cannot be added as an app folder"
        }
        if lower == homeLower {
            return "Home directory (~) cannot be added as an app folder"
        }
        for root in forbiddenRoots {
            if lower == root || lower.hasPrefix(root + "/") {
                return "System/protected path cannot be added as an app folder: \(path)"
            }
        }
        return nil
    }

    if let reason = isForbidden(normalized) {
        return (nil, reason)
    }

    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: normalized, isDirectory: &isDir) else {
        return (nil, "Folder does not exist: \(abbreviateHome(normalized))")
    }
    guard isDir.boolValue else {
        return (nil, "Path is not a directory: \(abbreviateHome(normalized))")
    }

    let resolved = resolvePathIncludingDanglingSymlink(normalized)
    if let reason = isForbidden(resolved) {
        return (nil, reason)
    }

    return (normalized, nil)
}

/// Runs an async transform over `items` with bounded concurrency while preserving order.
public func parallelMap<T: Sendable, R: Sendable>(
    _ items: [T],
    maxConcurrency: Int = 8,
    transform: @escaping @Sendable (T) async -> R
) async -> [R] {
    guard !items.isEmpty else { return [] }
    let limit = max(1, min(maxConcurrency, items.count))
    return await withTaskGroup(of: (Int, R).self) { group in
        var results = [R?](repeating: nil, count: items.count)
        var nextIndex = 0

        for _ in 0..<limit {
            let idx = nextIndex
            let item = items[idx]
            nextIndex += 1
            group.addTask {
                (idx, await transform(item))
            }
        }

        while let (idx, value) = await group.next() {
            results[idx] = value
            if nextIndex < items.count && !Task.isCancelled {
                let idxToRun = nextIndex
                let item = items[idxToRun]
                nextIndex += 1
                group.addTask {
                    (idxToRun, await transform(item))
                }
            }
        }
        return results.compactMap { $0 }
    }
}

/// Awaits an unstructured `Task<Void, Never>` with a hard timeout that does NOT hang
/// even if the task is blocked in a non-cancellable POSIX call (unlike `withTaskGroup`,
/// which always waits for all child tasks to exit before returning).
/// Returns `true` if `task` finished before the deadline, or `false` on timeout.
@discardableResult
public func waitForTaskWithTimeout(_ task: Task<Void, Never>, seconds: Double) async -> Bool {
    final class OneShotResume: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Bool, Never>?
        private var resolvedResult: Bool?

        func store(_ cont: CheckedContinuation<Bool, Never>) {
            lock.lock()
            if let result = resolvedResult {
                lock.unlock()
                cont.resume(returning: result)
            } else {
                continuation = cont
                lock.unlock()
            }
        }

        func resumeOnce(_ completedInTime: Bool) {
            lock.lock()
            guard resolvedResult == nil else {
                lock.unlock()
                return
            }
            resolvedResult = completedInTime
            let cont = continuation
            continuation = nil
            lock.unlock()
            cont?.resume(returning: completedInTime)
        }
    }

    let gate = OneShotResume()
    let waiter = Task {
        await task.value
        gate.resumeOnce(true)
    }
    let timer = Task {
        try? await Task.sleep(for: .seconds(max(0, seconds)))
        gate.resumeOnce(false)
    }
    let finishedInTime = await withCheckedContinuation { cont in
        gate.store(cont)
    }
    waiter.cancel()
    timer.cancel()
    return finishedInTime
}
