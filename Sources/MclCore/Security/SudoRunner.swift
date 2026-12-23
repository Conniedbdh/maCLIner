import Foundation
import Darwin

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
    private var _authenticateOverride: (@Sendable (String?) -> Bool)?
    private var _runPrivilegedShellOverride: (@Sendable (String, String?) -> (success: Bool, output: String))?

    public init() {}

    internal var authenticateOverride: (@Sendable (String?) -> Bool)? {
        get { lock.lock(); defer { lock.unlock() }; return _authenticateOverride }
        set { lock.lock(); _authenticateOverride = newValue; lock.unlock() }
    }

    internal var runPrivilegedShellOverride: (@Sendable (String, String?) -> (success: Bool, output: String))? {
        get { lock.lock(); defer { lock.unlock() }; return _runPrivilegedShellOverride }
        set { lock.lock(); _runPrivilegedShellOverride = newValue; lock.unlock() }
    }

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

    internal static var safeSystemEnvironment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        for key in Array(env.keys) {
            if key == "SUDO_ASKPASS" || key == "ENV" || key == "BASH_ENV" || key == "IFS" || key.hasPrefix("DYLD_") {
                env.removeValue(forKey: key)
            }
        }
        env["PATH"] = ProcessRunner.systemPath
        env["HOME"] = homePath
        return env
    }

    public func hasCachedTicket() -> Bool {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        task.arguments = ["-n", "true"]
        task.environment = Self.safeSystemEnvironment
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
        if let override = authenticateOverride {
            return override(reason)
        }
        if geteuid() == 0 || hasCachedTicket() {
            return true
        }

        let promptClosure: @Sendable () -> Bool = {
            if let reason {
                FileHandle.standardError.write(Data("\n[mcl] \(reason)\n".utf8))
            } else {
                FileHandle.standardError.write(Data("\n[mcl] Administrator privileges required for system paths.\n".utf8))
            }
            let status = Self.spawnForegroundInteractive(
                executable: "/usr/bin/sudo",
                arguments: ["-v"],
                environment: Self.safeSystemEnvironment
            )
            return status == 0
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
        if let override = runPrivilegedShellOverride {
            return override(command, reason)
        }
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
        task.environment = Self.safeSystemEnvironment

        let pipe = Pipe()
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = pipe
        task.standardError = pipe

        do {
            try task.run()
            let data = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
            task.waitUntilExit()
            let output = String(data: data, encoding: .utf8) ?? ""
            return (task.terminationStatus == 0, output)
        } catch {
            return (false, "Failed to run privileged command: \(error.localizedDescription)")
        }
    }

    /// Runs an interactive command attached directly to the user's foreground TTY (useful for `sudo` & brew cask installs).
    public func runInteractiveInTTY(
        executable: String,
        arguments: [String],
        environment: [String: String]? = nil
    ) -> Int32 {
        let runner: @Sendable () -> Int32 = {
            Self.spawnForegroundInteractive(
                executable: executable,
                arguments: arguments,
                environment: environment
            )
        }

        if let delegate = ttyDelegate {
            return delegate.runInCookedMode(runner)
        } else {
            return runner()
        }
    }

    /// Spawns a child process in the *same* foreground process group as the caller via `posix_spawn`.
    /// Unlike `Foundation.Process` (which sets `POSIX_SPAWN_SETPGROUP`, placing the child in a background
    /// process group where `sudo`/TTY password prompts get stopped by `SIGTTIN`/`SIGTTOU`), this keeps
    /// the child in the controlling terminal's foreground group so password input and Ctrl+C work natively.
    public static func spawnForegroundInteractive(
        executable: String,
        arguments: [String],
        environment: [String: String]? = nil
    ) -> Int32 {
        var argv: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) }
        argv.append(nil)
        defer {
            for ptr in argv {
                if let ptr { free(ptr) }
            }
        }

        let envDict = environment ?? ProcessInfo.processInfo.environment
        var envp: [UnsafeMutablePointer<CChar>?] = envDict.map { strdup("\($0.key)=\($0.value)") }
        envp.append(nil)
        defer {
            for ptr in envp {
                if let ptr { free(ptr) }
            }
        }

        var attr: posix_spawnattr_t?
        guard posix_spawnattr_init(&attr) == 0 else { return -1 }
        defer { posix_spawnattr_destroy(&attr) }

        // Ensure child receives default SIGINT/SIGQUIT (so Ctrl+C cancels sudo cleanly)
        // while the parent ignores them until the child exits.
        var sigdef = sigset_t()
        sigemptyset(&sigdef)
        sigaddset(&sigdef, SIGINT)
        sigaddset(&sigdef, SIGQUIT)
        posix_spawnattr_setsigdefault(&attr, &sigdef)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSIGDEF))

        let prevSigInt = signal(SIGINT, SIG_IGN)
        let prevSigQuit = signal(SIGQUIT, SIG_IGN)
        defer {
            signal(SIGINT, prevSigInt)
            signal(SIGQUIT, prevSigQuit)
        }

        var childPid: pid_t = 0
        let spawnErr = posix_spawn(&childPid, executable, nil, &attr, &argv, &envp)
        guard spawnErr == 0 else {
            return -1
        }

        var status: Int32 = 0
        while waitpid(childPid, &status, 0) < 0 {
            if errno == EINTR { continue }
            return -1
        }

        // POSIX wait status decoding: WIFEXITED -> WEXITSTATUS, WIFSIGNALED -> 128 + WTERMSIG
        let termSig = status & 0x7F
        if termSig == 0 {
            return (status >> 8) & 0xFF
        }
        return 128 + termSig
    }
}
