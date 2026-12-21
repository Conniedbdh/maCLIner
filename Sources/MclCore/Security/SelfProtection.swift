import Foundation
import Darwin
import MachO

public struct SelfProtection: Sendable {
    public static let shared = SelfProtection()

    public let rawExecutablePath: String
    public let resolvedExecutablePath: String
    public let configDirectoryPath: String
    public let protectedPaths: Set<String>
    public let protectedBrewNames: Set<String>
    public let detectedBrewFormula: String?

    /// Precomputed lowercased firmlink-expanded variants of all `protectedPaths` for fast APFS-safe matching.
    private let protectedVariantsLower: Set<String>

    public init(
        executablePathOverride: String? = nil,
        configDirectoryPath: String = "\(homePath)/.config/mcl"
    ) {
        let rawPath = executablePathOverride ?? Self.currentExecutablePath()
        let standardizedRaw = normalizeAbsolutePath(expandTilde(rawPath))
            ?? URL(fileURLWithPath: rawPath).standardizedFileURL.path
        let resolvedPath = resolvePathIncludingDanglingSymlink(standardizedRaw)

        let standardizedConfig = normalizeAbsolutePath(expandTilde(configDirectoryPath))
            ?? URL(fileURLWithPath: expandTilde(configDirectoryPath)).standardizedFileURL.path
        let resolvedConfig = resolvePathIncludingDanglingSymlink(standardizedConfig)

        let localBin = normalizeAbsolutePath("\(homePath)/.local/bin")
            ?? "\(homePath)/.local/bin"
        let resolvedLocalBin = resolvePathIncludingDanglingSymlink(localBin)

        self.rawExecutablePath = standardizedRaw
        self.resolvedExecutablePath = resolvedPath
        self.configDirectoryPath = standardizedConfig

        var paths: Set<String> = [
            standardizedRaw,
            resolvedPath,
            standardizedConfig,
            resolvedConfig,
            localBin,
            resolvedLocalBin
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
            if isSymlinkAtPath(candidate) || FileManager.default.fileExists(atPath: candidate) {
                let target = resolvePathIncludingDanglingSymlink(candidate)
                if target.lowercased() == resolvedPath.lowercased() {
                    paths.insert(candidate)
                }
            }
        }

        var variants = Set<String>()
        for p in paths {
            for v in macOSPathVariantsLowercased(p) {
                variants.insert(v)
            }
        }

        self.detectedBrewFormula = formula
        self.protectedBrewNames = brewNames
        self.protectedPaths = paths
        self.protectedVariantsLower = variants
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

    /// Returns true if `path` is a strict ancestor directory that contains any self-protected path
    /// (including `configDirectoryPath`, `~/.local/bin`, executable, or Cellar formula).
    public func containsProtectedPath(_ path: String) -> Bool {
        guard let lexical = normalizeAbsolutePath(path) else {
            return true
        }
        let resolved = resolvePathIncludingDanglingSymlink(lexical)
        let candidateVariants = Set(macOSPathVariantsLowercased(lexical) + macOSPathVariantsLowercased(resolved))

        for candidate in candidateVariants {
            if candidate == "/" {
                return true
            }
            let prefix = candidate + "/"
            for protected in protectedVariantsLower {
                if protected.hasPrefix(prefix) {
                    return true
                }
            }
        }
        return false
    }

    /// Returns true if deleting `path` would delete or compromise `mcl` itself, its config directory, or `~/.local/bin`.
    public func isProtectedPath(_ path: String) -> Bool {
        guard let lexical = normalizeAbsolutePath(path) else {
            return true
        }
        let resolved = resolvePathIncludingDanglingSymlink(lexical)
        let candidateVariants = Set(macOSPathVariantsLowercased(lexical) + macOSPathVariantsLowercased(resolved))

        for candidate in candidateVariants {
            if candidate == "/" {
                return true
            }
            let candidatePrefix = candidate + "/"
            for protected in protectedVariantsLower {
                // Exact match
                if candidate == protected {
                    return true
                }
                // `path` is inside a protected path (e.g., config file inside configDirectoryPath, binary inside ~/.local/bin, file inside Cellar formula)
                let protectedPrefix = protected == "/" ? "/" : protected + "/"
                if candidate.hasPrefix(protectedPrefix) {
                    return true
                }
                // `path` is an ancestor directory containing a protected path (e.g., ~/.config, ~/.local, Cellar/mcl/1.0, config parent)
                if protected.hasPrefix(candidatePrefix) {
                    return true
                }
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
