import Foundation
import Darwin

public struct ProcessResult: Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public var succeeded: Bool { exitCode == 0 }
    public var combinedOutput: String {
        if stderr.isEmpty { return stdout }
        if stdout.isEmpty { return stderr }
        return stdout + "\n" + stderr
    }
}

public enum ProcessRunner {
    /// Strict macOS system PATH for privileged and system-tool commands so user-writable
    /// directories can never shadow `/usr/bin`, `/bin`, `/usr/sbin`, or `/sbin`.
    public static let systemPath = "/usr/bin:/bin:/usr/sbin:/sbin"

    /// Minimal trusted environment for system & privileged commands (`/usr/bin:/bin:/usr/sbin:/sbin` only).
    public static var systemEnvironment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = systemPath
        env["HOME"] = homePath
        return env
    }

    /// PATH for developer tools (Homebrew, pip3): preserves Apple Silicon Homebrew priority
    /// (`/opt/homebrew/bin` before `/usr/local/bin`) while placing trusted system directories
    /// (`/usr/bin:/bin:/usr/sbin:/sbin`) ahead of user-writable directories such as `~/.local/bin`.
    public static var augmentedEnvironment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        let existing = env["PATH"] ?? systemPath

        let brewDirs = ["/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin"]
        let systemDirs = ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        let userLocalBin = "\(homePath)/.local/bin"

        var ordered: [String] = []
        var seen = Set<String>()

        func appendIfNew(_ dir: String) {
            guard !dir.isEmpty, dir.hasPrefix("/"), seen.insert(dir).inserted else { return }
            ordered.append(dir)
        }

        // 1. Homebrew toolchain prefixes (Apple Silicon priority before /usr/local/bin)
        for dir in brewDirs {
            appendIfNew(dir)
        }
        // 2. Trusted macOS system directories (never shadowed by ~/.local/bin or caller PATH)
        for dir in systemDirs {
            appendIfNew(dir)
        }
        // 3. Remaining absolute directories from caller's PATH (drop relative entries like ".")
        for raw in existing.split(separator: ":") {
            appendIfNew(String(raw))
        }
        // 4. User-local bin appended last, never ahead of system directories
        appendIfNew(userLocalBin)

        env["PATH"] = ordered.joined(separator: ":")
        env["HOME"] = homePath
        return env
    }

    public static func runSync(
        executable: String,
        arguments: [String] = [],
        environment: [String: String]? = nil,
        currentDirectory: URL? = nil
    ) -> ProcessResult {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: executable)
        task.arguments = arguments
        task.environment = environment ?? augmentedEnvironment
        if let currentDirectory {
            task.currentDirectoryURL = currentDirectory
        }

        let outPipe = Pipe()
        let errPipe = Pipe()
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = outPipe
        task.standardError = errPipe

        do {
            try task.run()
        } catch {
            return ProcessResult(exitCode: -1, stdout: "", stderr: error.localizedDescription)
        }

        // Read both pipes concurrently to avoid deadlock when output exceeds pipe buffer
        final class DataBox: @unchecked Sendable { var data = Data() }
        let outBox = DataBox()
        let errBox = DataBox()
        let group = DispatchGroup()

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            outBox.data = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errBox.data = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        task.waitUntilExit()
        group.wait()

        return ProcessResult(
            exitCode: task.terminationStatus,
            stdout: String(data: outBox.data, encoding: .utf8) ?? "",
            stderr: String(data: errBox.data, encoding: .utf8) ?? ""
        )
    }

    public static func run(
        executable: String,
        arguments: [String] = [],
        environment: [String: String]? = nil,
        currentDirectory: URL? = nil
    ) async -> ProcessResult {
        await Task.detached(priority: .userInitiated) {
            runSync(
                executable: executable,
                arguments: arguments,
                environment: environment,
                currentDirectory: currentDirectory
            )
        }.value
    }

    public static func runShell(
        _ command: String,
        environment: [String: String]? = nil
    ) async -> ProcessResult {
        await run(
            executable: "/bin/sh",
            arguments: ["-c", command],
            environment: environment ?? systemEnvironment
        )
    }

    public static func runShellSync(
        _ command: String,
        environment: [String: String]? = nil
    ) -> ProcessResult {
        runSync(
            executable: "/bin/sh",
            arguments: ["-c", command],
            environment: environment ?? systemEnvironment
        )
    }
}
