import Foundation

public enum SearchSensitivityLevel: String, Codable, CaseIterable, Sendable {
    case strict
    case enhanced
    case deep

    public var displayName: String {
        switch self {
        case .strict: return "Strict"
        case .enhanced: return "Enhanced"
        case .deep: return "Deep"
        }
    }

    public var description: String {
        switch self {
        case .strict: return "Safest mode: exact bundle IDs & verified paths only"
        case .enhanced: return "Balanced: adds name & vendor-safe heuristic matching"
        case .deep: return "Aggressive: scans deeper Library folders & broader names"
        }
    }

    public func next() -> SearchSensitivityLevel {
        switch self {
        case .strict: return .enhanced
        case .enhanced: return .deep
        case .deep: return .strict
        }
    }
}

public struct MclConfig: Codable, Equatable, Sendable {
    public var searchSensitivity: SearchSensitivityLevel
    public var searchTextContent: Bool
    public var brewCleanupOnAppUninstall: Bool
    public var customAppFolders: [String]

    public static let defaultAppFolders: [String] = [
        "/Applications",
        "~/Applications"
    ]

    public static let `default` = MclConfig(
        searchSensitivity: .strict,
        searchTextContent: false,
        brewCleanupOnAppUninstall: false,
        customAppFolders: defaultAppFolders
    )

    public init(
        searchSensitivity: SearchSensitivityLevel = .strict,
        searchTextContent: Bool = false,
        brewCleanupOnAppUninstall: Bool = false,
        customAppFolders: [String] = MclConfig.defaultAppFolders
    ) {
        self.searchSensitivity = searchSensitivity
        self.searchTextContent = searchTextContent
        self.brewCleanupOnAppUninstall = brewCleanupOnAppUninstall
        self.customAppFolders = customAppFolders
    }

    private enum CodingKeys: String, CodingKey {
        case searchSensitivity
        case searchTextContent
        case brewCleanupOnAppUninstall
        case customAppFolders
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.searchSensitivity = try container.decodeIfPresent(SearchSensitivityLevel.self, forKey: .searchSensitivity) ?? .strict
        self.searchTextContent = try container.decodeIfPresent(Bool.self, forKey: .searchTextContent) ?? false
        self.brewCleanupOnAppUninstall = try container.decodeIfPresent(Bool.self, forKey: .brewCleanupOnAppUninstall) ?? false
        self.customAppFolders = try container.decodeIfPresent([String].self, forKey: .customAppFolders) ?? MclConfig.defaultAppFolders
    }

    /// Expanded filesystem paths for scanning apps.
    public var expandedAppFolders: [String] {
        var result: [String] = []
        var seen: Set<String> = []
        for raw in customAppFolders {
            let expanded = expandTilde(raw)
            let standardized = URL(fileURLWithPath: expanded).standardizedFileURL.path
            if !standardized.isEmpty && seen.insert(standardized).inserted {
                result.append(standardized)
            }
        }
        return result.isEmpty ? ["/Applications", "\(homePath)/Applications"] : result
    }
}

public final class ConfigStore: @unchecked Sendable {
    public static let shared = ConfigStore()

    private let lock = NSLock()
    public let configDirectoryURL: URL
    public let configFileURL: URL
    private var cachedConfig: MclConfig

    public init(configDirectoryURL: URL? = nil) {
        let dir = configDirectoryURL ?? URL(fileURLWithPath: "\(homePath)/.config/mcl", isDirectory: true)
        self.configDirectoryURL = dir
        self.configFileURL = dir.appendingPathComponent("config.json")
        self.cachedConfig = Self.loadOrResetConfig(at: self.configFileURL)
    }

    public var current: MclConfig {
        lock.lock()
        defer { lock.unlock() }
        return cachedConfig
    }

    @discardableResult
    public func reload() -> MclConfig {
        let loaded = Self.loadOrResetConfig(at: configFileURL)
        lock.lock()
        cachedConfig = loaded
        lock.unlock()
        return loaded
    }

    public func update(_ transform: (inout MclConfig) -> Void) {
        lock.lock()
        var copy = cachedConfig
        transform(&copy)
        cachedConfig = copy
        lock.unlock()
        save(copy)
    }

    public func save(_ config: MclConfig) {
        lock.lock()
        cachedConfig = config
        lock.unlock()

        let fm = FileManager.default
        if !fm.fileExists(atPath: configDirectoryURL.path) {
            try? fm.createDirectory(at: configDirectoryURL, withIntermediateDirectories: true)
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(config) {
            try? data.write(to: configFileURL, options: .atomic)
        }
    }

    /// Ensures `~/.config/mcl/config.json` exists on first run so power users can edit it directly.
    public func ensureConfigFileExists() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: configFileURL.path) {
            save(current)
        }
    }

    /// Loads `MclConfig` from `fileURL`. When decoding fails on an existing file (corrupted JSON),
    /// preserves the broken bytes as `<filename>.bak` (e.g. `config.json.bak`, atomically replacing
    /// any stale backup) before resetting `fileURL` to `MclConfig.default`.
    public static func loadOrResetConfig(at fileURL: URL) -> MclConfig {
        guard let data = try? Data(contentsOf: fileURL) else {
            return .default
        }
        do {
            return try JSONDecoder().decode(MclConfig.self, from: data)
        } catch {
            let backupURL = fileURL.appendingPathExtension("bak")
            if (try? data.write(to: backupURL, options: .atomic)) != nil {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                if let defaultData = try? encoder.encode(MclConfig.default) {
                    try? defaultData.write(to: fileURL, options: .atomic)
                }
            }
            return .default
        }
    }
}
