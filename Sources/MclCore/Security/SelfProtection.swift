import Foundation
import Darwin
import MachO

public struct SelfProtection: Sendable {
    public static let shared = SelfProtection()

    public let rawExecutablePath: String
    public let resolvedExecutablePath: String
    public let protectedPaths: Set<String>
    public let protectedBrewNames: Set<String>
    public let detectedBrewFormula: String?

    public init(
        executablePathOverride: String? = nil,
        configDirectoryPath: String = "\(homePath)/.config/mcl"
    ) {
        let rawPath = executablePathOverride ?? Self.currentExecutablePath()
        let standardizedRaw = URL(fileURLWithPath: rawPath).standardizedFileURL.path
        let resolvedPath = URL(fileURLWithPath: standardizedRaw).resolvingSymlinksInPath().standardizedFileURL.path

        self.rawExecutablePath = standardizedRaw
        self.resolvedExecutablePath = resolvedPath

        var paths: Set<String> = [
            standardizedRaw,
            resolvedPath,
            URL(fileURLWithPath: configDirectoryPath).standardizedFileURL.path
        ]

        // Detect if installed in a Homebrew Cellar path, e.g. /opt/homebrew/Cellar/mcl/1.0/bin/mcl
        var formula: String? = nil
        var brewNames: Set<String> = ["mcl", "maccliner"]
        if let cellarRange = resolvedPath.range(of: "/Cellar/") {
            let afterCellar = resolvedPath[cellarRange.upperBound...]
            if let slashIdx = afterCellar.firstIndex(of: "/") {
                let name = String(afterCellar[..<slashIdx])
                if !name.isEmpty {
                    formula = name
                    brewNames.insert(name.lowercased())
                    // Protect the entire Cellar formula directory
                    let cellarPrefix = String(resolvedPath[..<cellarRange.upperBound]) + name
                    paths.insert(cellarPrefix)
                }
            }
        }

        // Also check common symlink locations
        for candidate in ["/usr/local/bin/mcl", "/opt/homebrew/bin/mcl", "\(homePath)/.local/bin/mcl"] {
            let candURL = URL(fileURLWithPath: candidate)
            if FileManager.default.fileExists(atPath: candidate) {
                let target = candURL.resolvingSymlinksInPath().standardizedFileURL.path
                if target == resolvedPath {
                    paths.insert(candidate)
                }
            }
        }

        self.detectedBrewFormula = formula
        self.protectedBrewNames = brewNames
        self.protectedPaths = paths
    }

    public static func currentExecutablePath() -> String {
        var size: UInt32 = 0
        _NSGetExecutablePath(nil, &size)
        if size > 0 {
            var buffer = [CChar](repeating: 0, count: Int(size))
            if _NSGetExecutablePath(&buffer, &size) == 0 {
                let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
                if let path = String(bytes: bytes, encoding: .utf8), !path.isEmpty {
                    return path
                }
            }
        }
        return CommandLine.arguments.first ?? "/usr/local/bin/mcl"
    }

    /// Returns true if deleting `path` would delete or compromise `mcl` itself or its config.
    public func isProtectedPath(_ path: String) -> Bool {
        let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
        let resolved = URL(fileURLWithPath: normalized).resolvingSymlinksInPath().standardizedFileURL.path

        for protected in protectedPaths {
            if normalized == protected || resolved == protected {
                return true
            }
            // If `path` is a parent directory containing our executable (e.g. Cellar/mcl/1.0.0)
            let prefix = normalized.hasSuffix("/") ? normalized : normalized + "/"
            if protected.hasPrefix(prefix) && protected != normalized {
                // Only flag direct parent package/config dirs, not broad dirs like "/" or "/usr/local/bin"
                // Broad dirs are separately blocked by TrashManager.criticalSystemPaths.
                if protected == URL(fileURLWithPath: "\(homePath)/.config/mcl").standardizedFileURL.path {
                    return true
                }
                if let formula = detectedBrewFormula, normalized.contains("/Cellar/\(formula)") {
                    return true
                }
            }
            // If `path` is inside our protected Cellar dir or config dir
            let protectedPrefix = protected.hasSuffix("/") ? protected : protected + "/"
            if normalized.hasPrefix(protectedPrefix) || resolved.hasPrefix(protectedPrefix) {
                return true
            }
        }
        return false
    }

    /// Returns true if a Homebrew formula/cask name matches `mcl` itself.
    public func isProtectedBrewPackage(_ name: String) -> Bool {
        let clean = name.lowercased().split(separator: "/").last.map(String.init) ?? name.lowercased()
        return protectedBrewNames.contains(clean)
    }

    /// Returns true if a macOS PKG receipt or bundle ID belongs to `mcl`.
    public func isProtectedIdentifier(_ identifier: String) -> Bool {
        let lower = identifier.lowercased()
        return lower == "com.conniedbdh.maccliner" || lower == "com.conniedbdh.mcl" || lower.hasSuffix(".maccliner")
    }
}
