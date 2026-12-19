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

/// Calculates total allocated size on disk (in bytes) for a file or directory, respecting Task cancellation.
public func totalSizeOnDisk(for url: URL, followRootSymlink: Bool = false) -> Int64 {
    let fileManager = FileManager.default
    let baseURL = url.isFileURL ? url : URL(fileURLWithPath: url.path)
    let targetURL = followRootSymlink ? baseURL.resolvingSymlinksInPath() : baseURL

    let resourceKeys: Set<URLResourceKey> = [
        .isRegularFileKey,
        .isDirectoryKey,
        .isSymbolicLinkKey,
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
    for case let fileURL as URL in enumerator {
        itemCount += 1
        if itemCount & 0xFF == 0, Task.isCancelled {
            return 0
        }
        autoreleasepool {
            guard let values = try? fileURL.resourceValues(forKeys: resourceKeys) else {
                return
            }
            if values.isRegularFile == true || values.isSymbolicLink == true {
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
