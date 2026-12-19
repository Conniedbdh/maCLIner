import Foundation
import Darwin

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
            "/tmp",
            "/private",
            "/private/var",
            "/private/etc",
            "/private/tmp",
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
            "\(homePath)/.config",
            "\(homePath)/.local",
            "\(homePath)/.cache",
            "\(homePath)/.ssh",
            "\(homePath)/.gnupg"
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
            ?? "macCLIner"
        let cleanFolderName = rawFolderName
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        var bundleFolderPath = "\(trashPath)/\(cleanFolderName)_\(timestamp)"
        var collisionIdx = 1
        while fm.fileExists(atPath: bundleFolderPath) {
            bundleFolderPath = "\(trashPath)/\(cleanFolderName)_\(timestamp)-\(collisionIdx)"
            collisionIdx += 1
        }

        // Remove immutable flag if set on user-writable files
        for url in safeURLs {
            try? fm.setAttributes([.immutable: false], ofItemAtPath: url.path)
        }

        var seenNames: [String: Int] = [:]
        var movePairs: [(source: URL, dest: String)] = []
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
            movePairs.append((source: file, dest: dest))
        }

        let hasPreCommand = !(preCommand?.isEmpty ?? true)
        let needsSudo = forcePrivileged || hasPreCommand || safeURLs.contains { requiresPrivileges($0) }

        var movedCount = 0
        var remainingForSudo: [(source: URL, dest: String)] = []

        if !needsSudo {
            do {
                try fm.createDirectory(atPath: bundleFolderPath, withIntermediateDirectories: true)
            } catch {
                // Fall back to sudo if we cannot create the Trash bundle folder
                remainingForSudo = movePairs
            }

            if remainingForSudo.isEmpty {
                var nonPermError: String? = nil
                for pair in movePairs {
                    do {
                        try fm.moveItem(atPath: pair.source.path, toPath: pair.dest)
                        movedCount += 1
                    } catch {
                        let nsErr = error as NSError
                        let msg = error.localizedDescription.lowercased()
                        let isPerm = nsErr.code == NSFileWriteNoPermissionError
                            || nsErr.code == NSFileReadNoPermissionError
                            || (nsErr.domain == NSPOSIXErrorDomain && (nsErr.code == Int(EACCES) || nsErr.code == Int(EPERM)))
                            || msg.contains("permission")
                            || msg.contains("operation not permitted")
                        if isPerm {
                            remainingForSudo.append(pair)
                        } else {
                            nonPermError = error.localizedDescription
                        }
                    }
                }

                if remainingForSudo.isEmpty {
                    if let nonPermError, movedCount == 0 {
                        try? fm.removeItem(atPath: bundleFolderPath)
                        return TrashResult(
                            success: false,
                            trashedCount: 0,
                            skippedProtectedCount: skipped,
                            bundleFolderPath: nil,
                            error: nonPermError
                        )
                    }
                    return TrashResult(
                        success: true,
                        trashedCount: movedCount,
                        skippedProtectedCount: skipped,
                        bundleFolderPath: bundleFolderPath,
                        error: nil
                    )
                }
            }
        } else {
            remainingForSudo = movePairs
        }

        // Only move items that still exist on disk (prevents partial-move retry failure!)
        let stillExisting = remainingForSudo.filter { fm.fileExists(atPath: $0.source.path) || $0.source.isSymlink }
        guard !stillExisting.isEmpty else {
            return TrashResult(
                success: movedCount > 0,
                trashedCount: movedCount,
                skippedProtectedCount: skipped,
                bundleFolderPath: movedCount > 0 ? bundleFolderPath : nil,
                error: movedCount > 0 ? nil : "No existing files to delete"
            )
        }

        let sudoMvCommands = stillExisting.map { "/bin/mv \(shellQuote($0.source.path)) \(shellQuote($0.dest))" }
        let sudoMkdirCmd = "/bin/mkdir -p \(shellQuote(bundleFolderPath)) && /usr/sbin/chown \(getuid()):\(getgid()) \(shellQuote(bundleFolderPath))"
        let sudoMoveChain = "\(sudoMkdirCmd) && \(sudoMvCommands.joined(separator: " && "))"
        let sudoFullCommand: String
        if let preCommand, !preCommand.isEmpty {
            sudoFullCommand = "\(preCommand) ; \(sudoMoveChain)"
        } else {
            sudoFullCommand = sudoMoveChain
        }

        let sudoRes = sudoRunner.runPrivilegedShell(
            sudoFullCommand,
            reason: "Privileges needed to move \(stillExisting.count) protected item(s) to Trash."
        )
        if sudoRes.success {
            return TrashResult(
                success: true,
                trashedCount: movedCount + stillExisting.count,
                skippedProtectedCount: skipped,
                bundleFolderPath: bundleFolderPath,
                error: nil
            )
        }
        return TrashResult(
            success: false,
            trashedCount: movedCount,
            skippedProtectedCount: skipped,
            bundleFolderPath: movedCount > 0 ? bundleFolderPath : nil,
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
}
