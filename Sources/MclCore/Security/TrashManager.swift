import Foundation

public struct TrashResult: Sendable {
    public let success: Bool
    public let trashedCount: Int
    public let skippedProtectedCount: Int
    public let bundleFolderPath: String?
    public let error: String?
}

public final class TrashManager: Sendable {
    public static let shared = TrashManager()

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

    /// Critical system paths that must never be deleted directly.
    public static var criticalSystemPaths: Set<String> {
        [
            "/",
            "/Applications",
            "/Library",
            "/Library/Application Support",
            "/Library/Caches",
            "/Library/LaunchAgents",
            "/Library/LaunchDaemons",
            "/Library/Preferences",
            "/System",
            "/Users",
            "/Users/Shared",
            "/usr",
            "/usr/local",
            "/usr/local/bin",
            "/opt",
            "/opt/homebrew",
            "/opt/homebrew/bin",
            "/bin",
            "/sbin",
            "/etc",
            "/var",
            "/private",
            homePath,
            "\(homePath)/Desktop",
            "\(homePath)/Documents",
            "\(homePath)/Downloads",
            "\(homePath)/Movies",
            "\(homePath)/Music",
            "\(homePath)/Pictures",
            "\(homePath)/Library",
            "\(homePath)/Library/Application Support",
            "\(homePath)/Library/Caches",
            "\(homePath)/Library/Containers",
            "\(homePath)/Library/Group Containers",
            "\(homePath)/Library/LaunchAgents",
            "\(homePath)/Library/Preferences",
            "\(homePath)/Applications",
            "\(homePath)/.Trash",
            "\(homePath)/.config"
        ]
    }

    public func isSafeToDelete(_ path: String) -> Bool {
        let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
        guard !normalized.trimmingCharacters(in: .whitespaces).isEmpty else {
            return false
        }
        if normalized.hasPrefix("/System/") || normalized == "/System" {
            return false
        }
        if Self.criticalSystemPaths.contains(normalized) {
            return false
        }
        if configStore.current.expandedAppFolders.contains(normalized) {
            return false
        }
        if selfProtection.isProtectedPath(normalized) {
            return false
        }
        return true
    }

    /// Checks whether moving or modifying this path requires root privileges.
    public func requiresPrivileges(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        if path.hasPrefix("/Library/") || path.hasPrefix("/private/var/db/receipts") || path.hasPrefix("/usr/local/") {
            let fm = FileManager.default
            let parent = url.deletingLastPathComponent().path
            if !fm.isWritableFile(atPath: path) || !fm.isWritableFile(atPath: parent) {
                return true
            }
        }
        return url.isProtected
    }

    /// Moves files/folders into a timestamped bundle inside `~/.Trash`.
    /// Tries unprivileged move first; escalates to native `sudo` only if needed.
    public func moveToTrash(
        urls: [URL],
        bundleName: String? = nil,
        preCommand: String? = nil,
        forcePrivileged: Bool = false
    ) -> TrashResult {
        let fm = FileManager.default
        let existing = urls.filter { fm.fileExists(atPath: $0.path) || $0.isSymlink }
        let safeURLs = existing.filter { isSafeToDelete($0.path) }
        let skipped = existing.count - safeURLs.count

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
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let timestamp = formatter.string(from: Date())

        let rawFolderName = bundleName
            ?? safeURLs.first?.deletingPathExtension().lastPathComponent
            ?? "maCLIner"
        let cleanFolderName = rawFolderName
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        let bundleFolderPath = "\(trashPath)/\(cleanFolderName)_\(timestamp)"

        // Remove immutable flag if set on user-writable files
        for url in safeURLs {
            try? fm.setAttributes([.immutable: false], ofItemAtPath: url.path)
        }

        var seenNames: [String: Int] = [:]
        var mvCommands: [String] = []
        for file in safeURLs {
            let base = file.lastPathComponent
            var count = seenNames[base] ?? 0
            var finalName = base
            repeat {
                if count > 0 {
                    finalName = "\(base)-\(count)"
                }
                count += 1
            } while fm.fileExists(atPath: "\(bundleFolderPath)/\(finalName)")
            seenNames[base] = count

            let dest = "\(bundleFolderPath)/\(finalName)"
            mvCommands.append("/bin/mv \(shellQuote(file.path)) \(shellQuote(dest))")
        }

        let mkdirCmd = "/bin/mkdir -p \(shellQuote(bundleFolderPath))"
        let moveChain = "\(mkdirCmd) && \(mvCommands.joined(separator: " && "))"
        let fullCommand: String
        if let preCommand, !preCommand.isEmpty {
            fullCommand = "\(preCommand) ; \(moveChain)"
        } else {
            fullCommand = moveChain
        }

        let needsSudo = forcePrivileged || safeURLs.contains { requiresPrivileges($0) }

        if !needsSudo {
            let direct = runDirectShell(fullCommand)
            if direct.success {
                return TrashResult(
                    success: true,
                    trashedCount: safeURLs.count,
                    skippedProtectedCount: skipped,
                    bundleFolderPath: bundleFolderPath,
                    error: nil
                )
            }
            // Fall through to sudo if permission denied
            let lower = direct.output.lowercased()
            if !lower.contains("permission denied") && !lower.contains("operation not permitted") {
                return TrashResult(
                    success: false,
                    trashedCount: 0,
                    skippedProtectedCount: skipped,
                    bundleFolderPath: nil,
                    error: direct.output.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            }
        }

        let sudoMkdirCmd = "/bin/mkdir -p \(shellQuote(bundleFolderPath)) && /usr/sbin/chown \(getuid()):\(getgid()) \(shellQuote(bundleFolderPath))"
        let sudoMoveChain = "\(sudoMkdirCmd) && \(mvCommands.joined(separator: " && "))"
        let sudoFullCommand: String
        if let preCommand, !preCommand.isEmpty {
            sudoFullCommand = "\(preCommand) ; \(sudoMoveChain)"
        } else {
            sudoFullCommand = sudoMoveChain
        }

        let sudoRes = sudoRunner.runPrivilegedShell(
            sudoFullCommand,
            reason: "Privileges needed to move \(safeURLs.count) protected item(s) to Trash."
        )
        if sudoRes.success {
            return TrashResult(
                success: true,
                trashedCount: safeURLs.count,
                skippedProtectedCount: skipped,
                bundleFolderPath: bundleFolderPath,
                error: nil
            )
        }
        return TrashResult(
            success: false,
            trashedCount: 0,
            skippedProtectedCount: skipped,
            bundleFolderPath: nil,
            error: sudoRes.output.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    /// Moves only the *contents* of a directory to Trash, keeping the directory itself intact (Dev cleaner fix).
    public func trashDirectoryContents(at directoryPath: String, bundleName: String? = nil) -> TrashResult {
        let fm = FileManager.default
        let expanded = expandTilde(directoryPath)
        guard isSafeToDelete(expanded) else {
            return TrashResult(success: false, trashedCount: 0, skippedProtectedCount: 1, bundleFolderPath: nil, error: "Protected directory")
        }
        guard let children = try? fm.contentsOfDirectory(
            at: URL(fileURLWithPath: expanded),
            includingPropertiesForKeys: nil,
            options: []
        ) else {
            return TrashResult(success: false, trashedCount: 0, skippedProtectedCount: 0, bundleFolderPath: nil, error: "Unable to read directory")
        }
        if children.isEmpty {
            return TrashResult(success: true, trashedCount: 0, skippedProtectedCount: 0, bundleFolderPath: nil, error: nil)
        }
        return moveToTrash(urls: children, bundleName: bundleName ?? URL(fileURLWithPath: expanded).lastPathComponent)
    }

    private func runDirectShell(_ command: String) -> (success: Bool, output: String) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", command]
        let pipe = Pipe()
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = pipe
        task.standardError = pipe
        do {
            try task.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            let out = String(data: data, encoding: .utf8) ?? ""
            return (task.terminationStatus == 0, out)
        } catch {
            return (false, error.localizedDescription)
        }
    }
}
