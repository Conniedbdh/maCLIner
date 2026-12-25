import Foundation

/// Lightweight session-scoped cache with single-flight deduplication for expensive read-only macOS inventories.
/// System-immutable entries (`systemNames`, `appleBOMIndex`) persist for the process lifetime;
/// user-mutable entries are cleared explicitly via `invalidateUserInventory()`.
public actor SystemInventoryCache {
    public static let shared = SystemInventoryCache()

    // Session-immutable (OS / SIP volume)
    internal var systemNamesCache: Set<String>?
    internal var appleBOMIndexCache: [String: Set<String>] = [:]

    // User-mutable (cleared on mutations and manual refresh `r`)
    internal var steamGamesCache: [SteamGameInfo]?
    internal var mdfindAppPathsCache: [String]?
    internal var cliIndexCache: InstalledCLIIndex?
    internal var utilitiesAppsCache: [AppInfo]?
    internal var thirdPartyBOMIndexCache: [String: [String: Set<String>]] = [:]

    // Single-flight in-flight tasks (prevents duplicate concurrent work across actor reentrancy)
    private var userInventoryGeneration: UInt64 = 0
    private var systemNamesTask: Task<Set<String>, Never>?
    private var appleBOMTasks: [String: Task<Set<String>, Never>] = [:]
    private var steamGamesTask: Task<[SteamGameInfo], Never>?
    private var mdfindTask: Task<[String], Never>?
    private var cliIndexTask: Task<InstalledCLIIndex, Never>?
    private var utilitiesAppsTask: Task<[AppInfo], Never>?
    private var thirdPartyBOMTasks: [String: Task<[String: Set<String>], Never>] = [:]

    internal var steamGamesLoader: @Sendable () -> [SteamGameInfo] = {
        SteamLibraryScanner.discoverInstalledGames()
    }

    public init() {}

    public func systemNames() async -> Set<String> {
        if let cached = systemNamesCache { return cached }
        if Task.isCancelled { return [] }
        if let inflight = systemNamesTask { return await inflight.value }
        let task = Task.detached(priority: .userInitiated) {
            OrphanScanner.buildSystemNames()
        }
        systemNamesTask = task
        let computed = await task.value
        systemNamesTask = nil
        guard !Task.isCancelled else { return computed }
        systemNamesCache = computed
        return computed
    }

    public func appleBOMIndex(volume: String = "/") async -> Set<String> {
        let key = normalizeAbsolutePath(volume) ?? volume
        if let cached = appleBOMIndexCache[key] { return cached }
        if Task.isCancelled { return [] }
        if let inflight = appleBOMTasks[key] { return await inflight.value }
        let task = Task { await PKGManager.buildAppleBOMIndex(volume: key) }
        appleBOMTasks[key] = task
        let computed = await task.value
        appleBOMTasks[key] = nil
        guard !Task.isCancelled else { return computed }
        appleBOMIndexCache[key] = computed
        return computed
    }

    public func steamGames() async -> [SteamGameInfo] {
        if let cached = steamGamesCache { return cached }
        if Task.isCancelled { return [] }
        if let inflight = steamGamesTask { return await inflight.value }
        let gen = userInventoryGeneration
        let loader = steamGamesLoader
        let task = Task.detached(priority: .userInitiated) {
            loader()
        }
        steamGamesTask = task
        let computed = await task.value
        if userInventoryGeneration == gen {
            steamGamesTask = nil
            guard !Task.isCancelled && !task.isCancelled else { return computed }
            steamGamesCache = computed
        }
        return computed
    }

    public func mdfindAppPaths() async -> [String] {
        if let cached = mdfindAppPathsCache { return cached }
        if Task.isCancelled { return [] }
        if let inflight = mdfindTask { return await inflight.value }
        let gen = userInventoryGeneration
        let task = Task.detached(priority: .userInitiated) {
            AppScanner.discoverMDfindAppPaths()
        }
        mdfindTask = task
        let computed = await task.value
        if userInventoryGeneration == gen {
            mdfindTask = nil
            guard !Task.isCancelled && !task.isCancelled else { return computed }
            mdfindAppPathsCache = computed
        }
        return computed
    }

    public func cliIndex() async -> InstalledCLIIndex {
        if let cached = cliIndexCache { return cached }
        if Task.isCancelled { return InstalledCLIIndex(exactNames: [], longFormattedNames: []) }
        if let inflight = cliIndexTask { return await inflight.value }
        let gen = userInventoryGeneration
        let task = Task.detached(priority: .userInitiated) {
            OrphanScanner.buildCLIIndex()
        }
        cliIndexTask = task
        let computed = await task.value
        if userInventoryGeneration == gen {
            cliIndexTask = nil
            guard !Task.isCancelled && !task.isCancelled else { return computed }
            cliIndexCache = computed
        }
        return computed
    }

    public func utilitiesApps() async -> [AppInfo] {
        if let cached = utilitiesAppsCache { return cached }
        if Task.isCancelled { return [] }
        if let inflight = utilitiesAppsTask { return await inflight.value }
        let gen = userInventoryGeneration
        let task = Task.detached(priority: .userInitiated) {
            AppScanner.scanReferenceApps()
        }
        utilitiesAppsTask = task
        let computed = await task.value
        if userInventoryGeneration == gen {
            utilitiesAppsTask = nil
            guard !Task.isCancelled && !task.isCancelled else { return computed }
            utilitiesAppsCache = computed
        }
        return computed
    }

    public func thirdPartyBOMIndex(volume: String = "/") async -> [String: Set<String>] {
        let key = normalizeAbsolutePath(volume) ?? volume
        if let cached = thirdPartyBOMIndexCache[key] { return cached }
        if Task.isCancelled { return [:] }
        if let inflight = thirdPartyBOMTasks[key] { return await inflight.value }
        let gen = userInventoryGeneration
        let task = Task { await PKGManager.buildThirdPartyBOMIndex(volume: key) }
        thirdPartyBOMTasks[key] = task
        let computed = await task.value
        if userInventoryGeneration == gen {
            thirdPartyBOMTasks[key] = nil
            guard !Task.isCancelled && !task.isCancelled else { return computed }
            thirdPartyBOMIndexCache[key] = computed
        }
        return computed
    }

    /// Clears only user-mutable cached inventories; system-immutable caches stay warm.
    public func invalidateUserInventory() {
        userInventoryGeneration &+= 1
        steamGamesCache = nil
        mdfindAppPathsCache = nil
        cliIndexCache = nil
        utilitiesAppsCache = nil
        thirdPartyBOMIndexCache.removeAll()
        steamGamesTask?.cancel()
        mdfindTask?.cancel()
        cliIndexTask?.cancel()
        utilitiesAppsTask?.cancel()
        for task in thirdPartyBOMTasks.values {
            task.cancel()
        }
        steamGamesTask = nil
        mdfindTask = nil
        cliIndexTask = nil
        utilitiesAppsTask = nil
        thirdPartyBOMTasks.removeAll()
    }
}
