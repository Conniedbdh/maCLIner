import Foundation
import Darwin

public var homePath: String {
    FileManager.default.homeDirectoryForCurrentUser.path
}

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
    let formatter = ByteCountFormatter()
    formatter.allowedUnits = [.useAll]
    formatter.countStyle = .file
    return formatter.string(fromByteCount: bytes)
}

public func formatRelativeDate(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter.string(from: date)
}

public extension String {
    /// Strips non-alphanumerics and lowercases for normalized app/path matching (Pearcleaner `pearFormat`).
    func pearFormat() -> String {
        var result = ""
        result.reserveCapacity(self.count)
        for scalar in self.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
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

/// Returns macOS Darwin user cache & temp directories via `getconf` / `NSTemporaryDirectory`.
public func darwinCacheAndTempDirs() -> (cacheDir: String, tempDir: String) {
    let tempURL = FileManager.default.temporaryDirectory
    let tempDir = tempURL.path.hasSuffix("/") ? String(tempURL.path.dropLast()) : tempURL.path
    let parent = tempURL.deletingLastPathComponent().path
    let cacheDir = parent + "/C"
    return (cacheDir, tempDir)
}

/// Lists immediate subdirectories of `~/Library/Application Support` for deeper vendor scanning.
public func listAppSupportDirectories() -> [String] {
    let fm = FileManager.default
    let base = "\(homePath)/Library/Application Support"
    guard let items = try? fm.contentsOfDirectory(atPath: base) else { return [] }
    return items.filter { name in
        guard !name.hasPrefix(".") else { return false }
        var isDir: ObjCBool = false
        return fm.fileExists(atPath: "\(base)/\(name)", isDirectory: &isDir) && isDir.boolValue
    }
}

/// Calculates total allocated size on disk (in bytes) for a file or directory, respecting Task cancellation
/// and deduplicating hardlinked regular files via `fileResourceIdentifierKey`.
public func totalSizeOnDisk(for url: URL, followRootSymlink: Bool = false) -> Int64 {
    let fileManager = FileManager.default
    let baseURL = url.isFileURL ? url : URL(fileURLWithPath: url.path)
    let targetURL = followRootSymlink ? baseURL.resolvingSymlinksInPath() : baseURL

    let resourceKeys: Set<URLResourceKey> = [
        .isRegularFileKey,
        .isDirectoryKey,
        .isSymbolicLinkKey,
        .linkCountKey,
        .fileResourceIdentifierKey,
        .totalFileAllocatedSizeKey,
        .fileAllocatedSizeKey,
        .totalFileSizeKey,
        .fileSizeKey
    ]

    guard let rootValues = try? targetURL.resourceValues(forKeys: resourceKeys) else {
        return 0
    }

    if rootValues.isDirectory != true || rootValues.isSymbolicLink == true {
        return Int64(
            rootValues.totalFileAllocatedSize
                ?? rootValues.fileAllocatedSize
                ?? rootValues.totalFileSize
                ?? rootValues.fileSize
                ?? 0
        )
    }

    guard let enumerator = fileManager.enumerator(
        at: targetURL,
        includingPropertiesForKeys: Array(resourceKeys),
        options: [],
        errorHandler: { _, _ in true }
    ) else {
        return 0
    }

    var total: Int64 = 0
    var itemCount = 0
    var seenInodes = Set<NSObject>()
    for case let fileURL as URL in enumerator {
        itemCount += 1
        if itemCount & 0xFF == 0, Task.isCancelled {
            return 0
        }
        autoreleasepool {
            guard let values = try? fileURL.resourceValues(forKeys: resourceKeys) else {
                return
            }
            if values.isRegularFile == true && values.isSymbolicLink != true {
                if (values.linkCount ?? 2) > 1,
                   let resourceId = values.fileResourceIdentifier as? NSObject {
                    guard seenInodes.insert(resourceId).inserted else {
                        return
                    }
                }
                total += Int64(
                    values.totalFileAllocatedSize
                        ?? values.fileAllocatedSize
                        ?? values.totalFileSize
                        ?? values.fileSize
                        ?? 0
                )
            } else if values.isSymbolicLink == true {
                total += Int64(
                    values.totalFileAllocatedSize
                        ?? values.fileAllocatedSize
                        ?? values.totalFileSize
                        ?? values.fileSize
                        ?? 0
                )
            }
        }
    }

    return total
}

/// Pure POSIX/Darwin termination of running app processes matching an `.app` bundle path (no AppKit needed).
public func terminateRunningApp(bundlePath: String) {
    let normalized = URL(fileURLWithPath: bundlePath).standardizedFileURL.path
    guard !normalized.isEmpty, normalized.hasSuffix(".app") else { return }

    let bufferSize = proc_listallpids(nil, 0)
    guard bufferSize > 0 else { return }
    var pids = [pid_t](repeating: 0, count: Int(bufferSize) + 64)
    let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
    guard count > 0 else { return }

    let selfPid = getpid()
    let matchPrefix = normalized + "/"

    for i in 0..<Int(count) {
        let pid = pids[i]
        guard pid > 1, pid != selfPid else { continue }
        var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let len = proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count))
        if len > 0 {
            let bytes = pathBuf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            if let execPath = String(bytes: bytes, encoding: .utf8), execPath.hasPrefix(matchPrefix) {
                kill(pid, SIGTERM)
            }
        }
    }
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

/// Checks if any process from the given `.app` bundle path is currently running.
public func isAppRunning(bundlePath: String) -> Bool {
    let normalized = URL(fileURLWithPath: bundlePath).standardizedFileURL.path
    guard !normalized.isEmpty else { return false }

    let bufferSize = proc_listallpids(nil, 0)
    guard bufferSize > 0 else { return false }
    var pids = [pid_t](repeating: 0, count: Int(bufferSize) + 64)
    let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
    guard count > 0 else { return false }

    let matchPrefix = normalized + "/"
    for i in 0..<Int(count) {
        let pid = pids[i]
        guard pid > 1 else { continue }
        var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let len = proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count))
        if len > 0 {
            let bytes = pathBuf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            if let execPath = String(bytes: bytes, encoding: .utf8), execPath.hasPrefix(matchPrefix) {
                return true
            }
        }
    }
    return false
}
