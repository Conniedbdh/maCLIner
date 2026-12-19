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
    /// Standard PATH augmented with Apple Silicon Homebrew and common CLI directories.
    public static var augmentedEnvironment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        let existing = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        let extra = ["/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin", "\(homePath)/.local/bin"]
        var parts = existing.split(separator: ":").map(String.init)
        for p in extra.reversed() where !parts.contains(p) {
            parts.insert(p, at: 0)
        }
        env["PATH"] = parts.joined(separator: ":")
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

    public static func runShell(_ command: String) async -> ProcessResult {
        await run(executable: "/bin/sh", arguments: ["-c", command])
    }

    public static func runShellSync(_ command: String) -> ProcessResult {
        runSync(executable: "/bin/sh", arguments: ["-c", command])
    }
}
