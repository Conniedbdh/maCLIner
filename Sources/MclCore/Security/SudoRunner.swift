import Foundation

public protocol SudoTTYDelegate: AnyObject, Sendable {
    func runInCookedMode<T: Sendable>(_ body: @Sendable () -> T) -> T
}

/// Runs privileged shell commands via native `/usr/bin/sudo` in the user's terminal.
/// If a `sudo` timestamp is already cached (`sudo -n true`), runs silently without disturbing the TUI.
/// Otherwise suspends raw TUI mode via `ttyDelegate`, lets macOS prompt natively in the console, and resumes.
public final class SudoRunner: @unchecked Sendable {
    public static let shared = SudoRunner()

    private let lock = NSLock()
    private weak var _ttyDelegate: (any SudoTTYDelegate)?

    public init() {}

    public var ttyDelegate: (any SudoTTYDelegate)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _ttyDelegate
        }
        set {
            lock.lock()
            _ttyDelegate = newValue
            lock.unlock()
        }
    }

    public func hasCachedTicket() -> Bool {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        task.arguments = ["-n", "true"]
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            task.waitUntilExit()
            return task.terminationStatus == 0
        } catch {
            return false
        }
    }

    /// Ensures the user has an active sudo ticket, prompting interactively in cooked TTY mode if needed.
    @discardableResult
    public func authenticateIfNeeded(reason: String? = nil) -> Bool {
        if geteuid() == 0 || hasCachedTicket() {
            return true
        }

        let promptClosure: @Sendable () -> Bool = {
            if let reason {
                FileHandle.standardError.write(Data("\n[mcl] \(reason)\n".utf8))
            } else {
                FileHandle.standardError.write(Data("\n[mcl] Administrator privileges required for system paths.\n".utf8))
            }
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
            task.arguments = ["-v"]
            task.standardInput = FileHandle.standardInput
            task.standardOutput = FileHandle.standardOutput
            task.standardError = FileHandle.standardError
            do {
                try task.run()
                task.waitUntilExit()
                return task.terminationStatus == 0
            } catch {
                return false
            }
        }

        if let delegate = ttyDelegate {
            return delegate.runInCookedMode(promptClosure)
        } else {
            return promptClosure()
        }
    }

    /// Executes a shell command with root privileges via native `sudo`.
    public func runPrivilegedShell(
        _ command: String,
        reason: String? = nil
    ) -> (success: Bool, output: String) {
        if geteuid() != 0 {
            guard authenticateIfNeeded(reason: reason) else {
                return (false, "sudo authentication cancelled or failed")
            }
        }

        let task = Process()
        if geteuid() == 0 {
            task.executableURL = URL(fileURLWithPath: "/bin/sh")
            task.arguments = ["-c", command]
        } else {
            task.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
            task.arguments = ["-n", "/bin/sh", "-c", command]
        }

        let pipe = Pipe()
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = pipe
        task.standardError = pipe

        do {
            try task.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            let output = String(data: data, encoding: .utf8) ?? ""
            return (task.terminationStatus == 0, output)
        } catch {
            return (false, "Failed to run privileged command: \(error.localizedDescription)")
        }
    }

    /// Runs an interactive command attached directly to the user's terminal (useful for brew cask installs needing sudo).
    public func runInteractiveInTTY(
        executable: String,
        arguments: [String],
        environment: [String: String]? = nil
    ) -> Int32 {
        let runner: @Sendable () -> Int32 = {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: executable)
            task.arguments = arguments
            if let environment {
                task.environment = environment
            }
            task.standardInput = FileHandle.standardInput
            task.standardOutput = FileHandle.standardOutput
            task.standardError = FileHandle.standardError
            do {
                try task.run()
                task.waitUntilExit()
                return task.terminationStatus
            } catch {
                return -1
            }
        }

        if let delegate = ttyDelegate {
            return delegate.runInCookedMode(runner)
        } else {
            return runner()
        }
    }
}
