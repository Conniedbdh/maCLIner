import Foundation

public struct FDAStatus: Sendable {
    public let hasFullDiskAccess: Bool
    public let terminalName: String

    public var hint: String {
        if hasFullDiskAccess {
            return "Full Disk Access granted (\(terminalName))"
        }
        return "No Full Disk Access for \(terminalName) — System Settings > Privacy & Security > Full Disk Access"
    }
}

public enum FDACheck {
    public static func check() -> FDAStatus {
        let tccPath = "/Library/Application Support/com.apple.TCC/TCC.db"
        let hasFDA = FileManager.default.isReadableFile(atPath: tccPath)
        let env = ProcessInfo.processInfo.environment
        let term = env["TERM_PROGRAM"]
            ?? env["LC_TERMINAL"]
            ?? (env["GHOSTTY_RESOURCES_DIR"] != nil ? "Ghostty" : nil)
            ?? "Terminal"
        return FDAStatus(hasFullDiskAccess: hasFDA, terminalName: term)
    }
}
