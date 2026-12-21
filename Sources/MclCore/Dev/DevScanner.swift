import Foundation

public enum DevPathCategory: String, Hashable, Sendable {
    case cache
    case userData
}

public struct DevPathItem: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let environmentName: String
    public let path: String
    public let category: DevPathCategory
    public let badgeLabel: String?
    public var size: Int64
    public var isEmpty: Bool

    public init(
        environmentName: String,
        path: String,
        category: DevPathCategory = .cache,
        badgeLabel: String? = nil,
        size: Int64 = 0,
        isEmpty: Bool = false
    ) {
        self.environmentName = environmentName
        self.path = path
        self.category = category
        self.badgeLabel = badgeLabel
        self.size = size
        self.isEmpty = isEmpty
    }
}

public struct OrphanedWorkspaceItem: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let ideName: String
    public let name: String
    public let path: String
    public let missingFolderPath: String
    public let size: Int64
}

public struct PipPackageItem: Identifiable, Hashable, Sendable {
    public var id: String { name }
    public let name: String
    public let version: String
    public let location: String
    public let isProtected: Bool
    public let protectionReason: String?

    public init(
        name: String,
        version: String,
        location: String = "",
        isProtected: Bool = false,
        protectionReason: String? = nil
    ) {
        self.name = name
        self.version = version
        self.location = location
        self.isProtected = isProtected
        self.protectionReason = protectionReason
    }
}

public enum DevScanner {
    private struct TemplateItem: Sendable {
        let path: String
        let category: DevPathCategory
        let badge: String?
        init(_ path: String, category: DevPathCategory = .cache, badge: String? = nil) {
            self.path = path
            self.category = category
            self.badge = badge
        }
    }

    private struct TemplateEnv: Sendable {
        let name: String
        let items: [TemplateItem]
    }

    private static let templates: [TemplateEnv] = [
        TemplateEnv(name: "Android Studio", items: [
            TemplateItem("~/Library/Caches/Google/AndroidStudio*/", category: .cache),
            TemplateItem("~/Library/Logs/AndroidStudio/", category: .cache),
            TemplateItem("~/Library/Application Support/Google/AndroidStudio*/", category: .userData, badge: "Settings & Plugins"),
            TemplateItem("~/.android/", category: .userData, badge: "SDK & AVDs")
        ]),
        TemplateEnv(name: "Cargo", items: [
            TemplateItem("~/.cargo/git/", category: .cache),
            TemplateItem("~/.cargo/registry/", category: .cache)
        ]),
        TemplateEnv(name: "Carthage", items: [
            TemplateItem("~/Carthage/", category: .cache),
            TemplateItem("~/Library/Caches/org.carthage.CarthageKit/", category: .cache)
        ]),
        TemplateEnv(name: "CocoaPods", items: [
            TemplateItem("~/Library/Caches/CocoaPods/", category: .cache),
            TemplateItem("~/.cocoapods/repos/", category: .cache)
        ]),
        TemplateEnv(name: "Composer", items: [
            TemplateItem("~/.composer/cache/", category: .cache)
        ]),
        TemplateEnv(name: "Conda", items: [
            TemplateItem("~/.conda/", category: .userData, badge: "Envs & Config"),
            TemplateItem("~/anaconda3/", category: .userData, badge: "Installation"),
            TemplateItem("~/miniconda3/", category: .userData, badge: "Installation")
        ]),
        TemplateEnv(name: "Cursor", items: [
            TemplateItem("~/Library/Application Support/Cursor/Cache", category: .cache),
            TemplateItem("~/Library/Application Support/Cursor/GPUCache", category: .cache),
            TemplateItem("~/Library/Application Support/Cursor/CachedConfigurations", category: .cache),
            TemplateItem("~/Library/Application Support/Cursor/CachedData", category: .cache),
            TemplateItem("~/Library/Application Support/Cursor/CachedExtensionVSIXs", category: .cache),
            TemplateItem("~/Library/Application Support/Cursor/CachedExtensions", category: .cache),
            TemplateItem("~/Library/Application Support/Cursor/CachedProfilesData", category: .cache),
            TemplateItem("~/Library/Application Support/Cursor/Code Cache", category: .cache),
            TemplateItem("~/Library/Application Support/Cursor/User", category: .userData, badge: "Settings"),
            TemplateItem("~/.cursor/extensions/", category: .userData, badge: "Plugins")
        ]),
        TemplateEnv(name: "Deno", items: [
            TemplateItem("~/Library/Caches/deno", category: .cache)
        ]),
        TemplateEnv(name: "Go Modules", items: [
            TemplateItem("~/go/pkg/mod/", category: .cache),
            TemplateItem("~/go/bin/", category: .userData, badge: "Binaries")
        ]),
        TemplateEnv(name: "Gradle", items: [
            TemplateItem("~/.gradle/caches/", category: .cache),
            TemplateItem("~/.gradle/wrapper/", category: .cache)
        ]),
        TemplateEnv(name: "Haskell Stack", items: [
            TemplateItem("~/.stack/snapshots/", category: .cache),
            TemplateItem("~/.stack/global-project/", category: .userData, badge: "Settings")
        ]),
        TemplateEnv(name: "IntelliJ IDEA", items: [
            TemplateItem("~/Library/Caches/JetBrains/", category: .cache),
            TemplateItem("~/Library/Logs/JetBrains/", category: .cache),
            TemplateItem("~/Library/Application Support/JetBrains/", category: .userData, badge: "Settings & Plugins")
        ]),
        TemplateEnv(name: "Maven", items: [
            TemplateItem("~/.m2/repository/", category: .cache)
        ]),
        TemplateEnv(name: "Nix", items: [
            TemplateItem("~/.cache/nix/", category: .cache)
        ]),
        TemplateEnv(name: "Npm", items: [
            TemplateItem("~/.npm/", category: .cache),
            TemplateItem("~/Library/pnpm/store", category: .cache),
            TemplateItem("~/.bun/install/cache", category: .cache),
            TemplateItem("/usr/local/lib/node_modules/", category: .userData, badge: "Packages"),
            TemplateItem("~/.nvm/versions/node/*/", category: .userData, badge: "Node Runtimes")
        ]),
        TemplateEnv(name: "Pip", items: [
            TemplateItem("~/Library/Caches/pip/", category: .cache)
        ]),
        TemplateEnv(name: "Poetry", items: [
            TemplateItem("~/Library/Caches/pypoetry/", category: .cache),
            TemplateItem("~/Library/Application Support/pypoetry/", category: .userData, badge: "Config & Data")
        ]),
        TemplateEnv(name: "Pub", items: [
            TemplateItem("~/.pub-cache/", category: .cache),
            TemplateItem("~/Library/Caches/flutter_engine/", category: .cache)
        ]),
        TemplateEnv(name: "Pyenv", items: [
            TemplateItem("~/.pyenv/cache/", category: .cache)
        ]),
        TemplateEnv(name: "Ruby Gems", items: [
            TemplateItem("~/.gem/ruby/*/", category: .userData, badge: "Gems")
        ]),
        TemplateEnv(name: "Swift", items: [
            TemplateItem("~/Library/Caches/org.swift.swiftpm/", category: .cache),
            TemplateItem("~/.swiftpm/", category: .userData, badge: "Config & Cache")
        ]),
        TemplateEnv(name: "Uv", items: [
            TemplateItem("~/.cache/uv/", category: .cache),
            TemplateItem("~/.config/uv/", category: .userData, badge: "Settings"),
            TemplateItem("~/.local/share/uv/", category: .userData, badge: "Runtimes & Tools")
        ]),
        TemplateEnv(name: "VS Code", items: [
            TemplateItem("~/Library/Application Support/Code/Cache", category: .cache),
            TemplateItem("~/Library/Application Support/Code/GPUCache", category: .cache),
            TemplateItem("~/Library/Application Support/Code/CachedConfigurations", category: .cache),
            TemplateItem("~/Library/Application Support/Code/CachedData", category: .cache),
            TemplateItem("~/Library/Application Support/Code/CachedExtensionVSIXs", category: .cache),
            TemplateItem("~/Library/Application Support/Code/CachedExtensions", category: .cache),
            TemplateItem("~/Library/Application Support/Code/CachedProfilesData", category: .cache),
            TemplateItem("~/Library/Application Support/Code/Code Cache", category: .cache),
            TemplateItem("~/Library/Application Support/Code/User", category: .userData, badge: "Settings"),
            TemplateItem("~/.vscode/extensions/", category: .userData, badge: "Plugins"),
            TemplateItem("~/.vscode/cli/", category: .userData, badge: "CLI Data")
        ]),
        TemplateEnv(name: "Xcode", items: [
            TemplateItem("~/Library/Caches/com.apple.dt.xcodebuild/", category: .cache),
            TemplateItem("~/Library/Caches/com.apple.dt.Xcode.sourcecontrol.Git/", category: .cache),
            TemplateItem("~/Library/Developer/DeveloperDiskImages/", category: .cache),
            TemplateItem("~/Library/Developer/Xcode/DerivedData/", category: .cache),
            TemplateItem("~/Library/Developer/Xcode/DocumentationCache/", category: .cache),
            TemplateItem("~/Library/Developer/Xcode/iOS DeviceSupport/", category: .cache),
            TemplateItem("~/Library/Developer/Xcode/tvOS DeviceSupport/", category: .cache),
            TemplateItem("~/Library/Developer/Xcode/watchOS DeviceSupport/", category: .cache),
            TemplateItem("~/Library/Developer/Xcode/macOS DeviceSupport/", category: .cache),
            TemplateItem("~/Library/Developer/CoreSimulator/Devices/", category: .userData, badge: "Simulators"),
            TemplateItem("~/Library/Developer/Xcode/UserData/", category: .userData, badge: "Settings")
        ]),
        TemplateEnv(name: "Yarn", items: [
            TemplateItem("~/.cache/yarn/", category: .cache),
            TemplateItem("~/.yarn-cache/", category: .cache),
            TemplateItem("~/.yarn/global/", category: .userData, badge: "Packages")
        ]),
        TemplateEnv(name: "Zed", items: [
            TemplateItem("~/Library/Caches/Zed/", category: .cache),
            TemplateItem("~/Library/Application Support/Zed/node/cache/", category: .cache),
            TemplateItem("~/Library/Application Support/Zed/extensions/", category: .userData, badge: "Plugins"),
            TemplateItem("~/.config/zed/", category: .userData, badge: "Settings")
        ])
    ]

    /// Scans existing dev environment paths, respects `searchSensitivity` (Strict hides userData), and computes real disk sizes.
    public static func scanEnvironmentPaths(sensitivity: SearchSensitivityLevel? = nil) async -> [DevPathItem] {
        let effective = sensitivity ?? ConfigStore.shared.current.searchSensitivity
        let includeUserData = effective != .strict

        struct ResolvedCandidate: Sendable {
            let envName: String
            let path: String
            let category: DevPathCategory
            let badge: String?
        }

        let candidates: [ResolvedCandidate] = await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var seen = Set<String>()
            var resolved: [ResolvedCandidate] = []

            for env in templates.sorted(by: { $0.name < $1.name }) {
                for tpl in env.items {
                    if !includeUserData && tpl.category == .userData { continue }
                    for resolvedPath in resolveWildcard(tpl.path, fm: fm) {
                        let norm = resolvedPath.hasSuffix("/") ? String(resolvedPath.dropLast()) : resolvedPath
                        guard TrashManager.shared.isSafeToDelete(norm) else { continue }
                        guard seen.insert(norm).inserted else { continue }
                        resolved.append(ResolvedCandidate(
                            envName: env.name,
                            path: norm,
                            category: tpl.category,
                            badge: tpl.badge
                        ))
                    }
                }
            }
            return resolved
        }.value

        let items = await parallelMap(candidates, maxConcurrency: 8) { cand -> DevPathItem? in
            if Task.isCancelled { return nil }
            let fm = FileManager.default
            let url = URL(fileURLWithPath: cand.path)
            let size = totalSizeOnDisk(for: url)
            let isEmpty: Bool
            if let children = try? fm.contentsOfDirectory(atPath: cand.path) {
                isEmpty = children.filter { $0 != ".DS_Store" }.isEmpty
            } else {
                isEmpty = false
            }
            return DevPathItem(
                environmentName: cand.envName,
                path: cand.path,
                category: cand.category,
                badgeLabel: cand.badge,
                size: size,
                isEmpty: isEmpty
            )
        }

        return items.compactMap { $0 }.sorted { lhs, rhs in
            if lhs.category != rhs.category { return lhs.category == .cache }
            return lhs.size > rhs.size
        }
    }

    private static func resolveWildcard(_ rawPath: String, fm: FileManager) -> [String] {
        let expanded = expandTilde(rawPath)
        guard rawPath.contains("*") else {
            return fm.fileExists(atPath: expanded) ? [expanded] : []
        }

        let trimmed = expanded.hasSuffix("/") ? String(expanded.dropLast()) : expanded
        if expanded.contains("/*/") || trimmed.hasSuffix("/*") {
            let parts = expanded.split(separator: "*", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { return [] }
            let base = String(parts[0])
            let remainder = String(parts[1]).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard let contents = try? fm.contentsOfDirectory(atPath: base) else { return [] }
            return contents.filter { $0 != ".DS_Store" }.sorted().compactMap { entry in
                let entryPath = (base as NSString).appendingPathComponent(entry)
                let full = remainder.isEmpty ? entryPath : (entryPath as NSString).appendingPathComponent(remainder)
                return fm.fileExists(atPath: full) ? full : nil
            }
        } else {
            let base = (trimmed as NSString).deletingLastPathComponent
            let prefix = (trimmed as NSString).lastPathComponent.replacingOccurrences(of: "*", with: "")
            guard let contents = try? fm.contentsOfDirectory(atPath: base) else { return [] }
            return contents.filter { $0 != ".DS_Store" && $0.hasPrefix(prefix) }.sorted().compactMap { entry in
                let full = (base as NSString).appendingPathComponent(entry)
                return fm.fileExists(atPath: full) ? full : nil
            }
        }
    }

    /// Parses a local `file://` URI from VS Code/Cursor `workspace.json` safely (handles `file://localhost/...` and percent encoding).
    public static func parseWorkspaceFileURI(_ uriString: String) -> String? {
        guard let url = URL(string: uriString), url.isFileURL else { return nil }
        let path = url.path
        return path.isEmpty ? nil : path
    }

    /// Returns true if `path` resides on an external `/Volumes/<Name>` volume that is currently not mounted.
    public static func isOnUnmountedExternalVolume(_ path: String) -> Bool {
        guard path.hasPrefix("/Volumes/") else { return false }
        let remainder = path.dropFirst("/Volumes/".count)
        guard let volumeName = remainder.split(separator: "/", maxSplits: 1).first, !volumeName.isEmpty else {
            return false
        }
        return !FileManager.default.fileExists(atPath: "/Volumes/\(volumeName)")
    }

    /// Returns `true` if a workspace target path should not be treated as orphaned
    /// (e.g. on an unmounted external volume or inside cloud-synced storage).
    public static func shouldSkipOrphanedWorkspacePath(_ path: String) -> Bool {
        isOnUnmountedExternalVolume(path) || isCloudStoragePath(path)
    }

    /// Scans VS Code & Cursor workspaceStorage for orphaned entries whose target project directory no longer exists.
    public static func scanOrphanedWorkspaces() async -> [OrphanedWorkspaceItem] {
        struct RawWorkspace: Sendable {
            let ide: String
            let dir: String
            let wsPath: String
            let missingPath: String
        }

        let candidates: [RawWorkspace] = await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let targets: [(String, String)] = [
                ("VS Code", "\(homePath)/Library/Application Support/Code/User/workspaceStorage"),
                ("Cursor", "\(homePath)/Library/Application Support/Cursor/User/workspaceStorage")
            ]

            var found: [RawWorkspace] = []
            for (ide, storageRoot) in targets {
                guard let dirs = try? fm.contentsOfDirectory(atPath: storageRoot) else { continue }
                for dir in dirs where !dir.hasPrefix(".") {
                    let wsPath = "\(storageRoot)/\(dir)"
                    let jsonPath = "\(wsPath)/workspace.json"
                    guard let data = try? Data(contentsOf: URL(fileURLWithPath: jsonPath)),
                          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let rawURI = (obj["folder"] as? String) ?? (obj["workspace"] as? String),
                          let clean = parseWorkspaceFileURI(rawURI) else { continue }

                    if shouldSkipOrphanedWorkspacePath(clean) { continue }

                    if !fm.fileExists(atPath: clean) {
                        found.append(RawWorkspace(ide: ide, dir: dir, wsPath: wsPath, missingPath: clean))
                    }
                }
            }
            return found
        }.value

        let results = await parallelMap(candidates, maxConcurrency: 8) { cand -> OrphanedWorkspaceItem? in
            if Task.isCancelled { return nil }
            let size = totalSizeOnDisk(for: URL(fileURLWithPath: cand.wsPath))
            return OrphanedWorkspaceItem(
                ideName: cand.ide,
                name: cand.dir,
                path: cand.wsPath,
                missingFolderPath: cand.missingPath,
                size: size
            )
        }
        return results.compactMap { $0 }.sorted { $0.size > $1.size }
    }

    private static let protectedPipPackageNames: Set<String> = ["pip", "setuptools", "wheel"]

    private static func normalizedPipBaseName(_ rawName: String) -> String {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.split(maxSplits: 1, whereSeparator: { "=<>!~;[".contains($0) }).first.map(String.init) ?? trimmed
        return base.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Returns a human-readable protection reason if a pip package is bundled inside
    /// an Apple/Xcode/system read-only toolchain rather than user or Homebrew site-packages.
    public static func pipProtectionReason(location: String) -> String? {
        let normalized = URL(fileURLWithPath: location).standardizedFileURL.path
        guard !location.isEmpty else { return nil }
        if normalized.hasPrefix("/Applications/Xcode") && normalized.contains(".app/") {
            return "Xcode"
        }
        if normalized.hasPrefix("/Library/Developer/CommandLineTools/") {
            return "Xcode CLT"
        }
        if normalized.hasPrefix("/System/") {
            return "System"
        }
        return nil
    }

    /// Returns a human-readable protection reason if a pip package is a core Python packaging tool,
    /// managed by Homebrew, or bundled inside an Apple/Xcode/system toolchain.
    public static func pipProtectionReason(name: String, location: String) -> String? {
        if protectedPipPackageNames.contains(normalizedPipBaseName(name)) {
            return "Core Python"
        }
        if let systemReason = pipProtectionReason(location: location) {
            return systemReason
        }
        if !location.isEmpty {
            let normalized = URL(fileURLWithPath: location).standardizedFileURL.path.lowercased()
            if normalized == "/opt/homebrew" || normalized.hasPrefix("/opt/homebrew/")
                || normalized == "/usr/local/cellar" || normalized.hasPrefix("/usr/local/cellar/")
                || normalized == "/usr/local/opt" || normalized.hasPrefix("/usr/local/opt/") {
                return "Homebrew"
            }
        }
        return nil
    }

    /// Returns `true` if `prefix` contains a PEP 668 `EXTERNALLY-MANAGED` marker inside `lib/python*/`
    /// (or inside a nested `Frameworks/Python.framework/Versions/*/lib/python*/`).
    public static func hasExternallyManagedMarker(inPrefix prefix: String) -> Bool {
        let fm = FileManager.default
        guard !prefix.isEmpty else { return false }

        func checkLibDir(_ libPath: String) -> Bool {
            guard let entries = try? fm.contentsOfDirectory(atPath: libPath) else { return false }
            for entry in entries where entry.hasPrefix("python") {
                let marker = ((libPath as NSString).appendingPathComponent(entry) as NSString)
                    .appendingPathComponent("EXTERNALLY-MANAGED")
                if fm.fileExists(atPath: marker) {
                    return true
                }
            }
            return false
        }

        if checkLibDir((prefix as NSString).appendingPathComponent("lib")) {
            return true
        }

        let versionsDir = (prefix as NSString).appendingPathComponent("Frameworks/Python.framework/Versions")
        if let versions = try? fm.contentsOfDirectory(atPath: versionsDir) {
            for ver in versions where !ver.hasPrefix(".") {
                let verLib = ((versionsDir as NSString).appendingPathComponent(ver) as NSString)
                    .appendingPathComponent("lib")
                if checkLibDir(verLib) {
                    return true
                }
            }
        }
        return false
    }

    /// Checks whether the resolved `pip3`/`python3` prefix has a PEP 668 `EXTERNALLY-MANAGED` marker file.
    public static func isExternallyManagedPipEnvironment() -> Bool {
        guard let pip = resolvePipExecutable() else { return false }
        let fm = FileManager.default

        let rawBinDir = (pip.executable as NSString).deletingLastPathComponent
        let rawPrefix = (rawBinDir as NSString).deletingLastPathComponent
        // PEP 668 explicitly exempts virtual environments containing pyvenv.cfg.
        if !rawPrefix.isEmpty,
           fm.fileExists(atPath: (rawPrefix as NSString).appendingPathComponent("pyvenv.cfg")) {
            return false
        }

        var candidateExecs: [String] = [pip.executable]
        let resolvedExec = URL(fileURLWithPath: pip.executable).resolvingSymlinksInPath().path
        if resolvedExec != pip.executable {
            candidateExecs.append(resolvedExec)
        }

        // If pip3 is a script with a `#!<python>` shebang, also check its interpreter's prefix.
        if let handle = FileHandle(forReadingAtPath: resolvedExec) {
            defer { try? handle.close() }
            if let headerData = try? handle.read(upToCount: 256),
               let header = String(data: headerData, encoding: .utf8),
               header.hasPrefix("#!") {
                let firstLine = header.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
                let shebang = firstLine.dropFirst(2).trimmingCharacters(in: .whitespaces)
                let parts = shebang.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
                if let first = parts.first {
                    let interp = (first == "/usr/bin/env" && parts.count > 1) ? parts[1] : first
                    if interp.hasPrefix("/") {
                        candidateExecs.append(interp)
                        let resolvedInterp = URL(fileURLWithPath: interp).resolvingSymlinksInPath().path
                        candidateExecs.append(resolvedInterp)
                    }
                }
            }
        }

        var checkedPrefixes = Set<String>()
        for execPath in candidateExecs {
            let binDir = (execPath as NSString).deletingLastPathComponent
            let prefix = (binDir as NSString).deletingLastPathComponent
            guard !prefix.isEmpty, prefix != "/", checkedPrefixes.insert(prefix).inserted else { continue }
            if hasExternallyManagedMarker(inPrefix: prefix) {
                return true
            }
        }
        return false
    }

    /// Extracts a concise, user-facing error line from verbose pip stderr/stdout output.
    public static func extractPipErrorMessage(_ output: String) -> String {
        let lines = output
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        // Prefer concrete Python exception lines (e.g. PermissionError:) over generic "ERROR: Exception:" headers
        if let excLine = lines.last(where: {
            $0.contains("PermissionError") || $0.contains("Permission denied") || $0.contains("OSError")
        }) {
            return excLine
        }
        if let errLine = lines.last(where: {
            $0.hasPrefix("ERROR:") && $0 != "ERROR: Exception:"
        }) {
            return errLine
        }
        // Skip pip upgrade warnings and generic usage headers
        if let meaningful = lines.last(where: {
            !$0.hasPrefix("WARNING:") && !$0.hasPrefix("You should consider upgrading")
        }) {
            return meaningful
        }
        return lines.first ?? "pip uninstall failed"
    }

    private static func resolvePipExecutable() -> (executable: String, baseArgs: [String])? {
        let env = ProcessRunner.augmentedEnvironment
        let pathDirs = (env["PATH"] ?? "/opt/homebrew/bin:/usr/local/bin:/usr/bin")
            .split(separator: ":")
            .map(String.init)
        let fm = FileManager.default
        for dir in pathDirs {
            let pip3 = (dir as NSString).appendingPathComponent("pip3")
            if fm.isExecutableFile(atPath: pip3) {
                return (pip3, [])
            }
        }
        for dir in pathDirs {
            let py3 = (dir as NSString).appendingPathComponent("python3")
            if fm.isExecutableFile(atPath: py3) {
                return (py3, ["-m", "pip"])
            }
        }
        return nil
    }

    /// Lists installed Python pip packages via `pip3 list --format=json -v` (with fallback).
    public static func scanPipPackages() async -> [PipPackageItem] {
        guard let pip = resolvePipExecutable() else { return [] }

        var res = await ProcessRunner.run(
            executable: pip.executable,
            arguments: pip.baseArgs + ["list", "--format=json", "-v"]
        )
        if !res.succeeded {
            res = await ProcessRunner.run(
                executable: pip.executable,
                arguments: pip.baseArgs + ["list", "--format=json"]
            )
        }
        guard res.succeeded, let data = res.stdout.data(using: .utf8) else { return [] }

        struct RawPip: Decodable {
            let name: String
            let version: String
            let location: String?
        }
        guard let decoded = try? JSONDecoder().decode([RawPip].self, from: data) else { return [] }
        return decoded
            .map { raw in
                let loc = raw.location ?? ""
                let reason = pipProtectionReason(name: raw.name, location: loc)
                return PipPackageItem(
                    name: raw.name,
                    version: raw.version,
                    location: loc,
                    isProtected: reason != nil,
                    protectionReason: reason
                )
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public static func uninstallPipPackages(
        _ names: [String],
        allowBreakSystemPackages: Bool = false
    ) async -> (success: Bool, output: String) {
        guard !names.isEmpty else { return (true, "") }
        let blocked = names.filter { pipProtectionReason(name: $0, location: "") != nil }
        if !blocked.isEmpty {
            return (false, "Refused to uninstall protected Python package(s): \(blocked.joined(separator: ", "))")
        }
        guard let pip = resolvePipExecutable() else {
            return (false, "pip3 not found")
        }

        // Try standard `pip uninstall -y` first so older pip (<23.0.1, e.g. Xcode pip 21.2.4)
        // never fails with `no such option: --break-system-packages`.
        let first = await ProcessRunner.run(
            executable: pip.executable,
            arguments: pip.baseArgs + ["uninstall", "-y"] + names
        )
        if first.succeeded {
            return (true, "")
        }

        // Only retry with `--break-system-packages` on PEP 668 externally-managed environments
        // when explicitly approved by the caller.
        if first.combinedOutput.lowercased().contains("externally-managed-environment") {
            guard allowBreakSystemPackages else {
                return (false, "PEP 668 externally-managed environment — explicit --break-system-packages confirmation required")
            }
            let retry = await ProcessRunner.run(
                executable: pip.executable,
                arguments: pip.baseArgs + ["uninstall", "-y", "--break-system-packages"] + names
            )
            if retry.succeeded {
                return (true, "")
            }
            return (false, extractPipErrorMessage(retry.combinedOutput))
        }

        return (false, extractPipErrorMessage(first.combinedOutput))
    }
}
