import Foundation
import MclCore
import MclTUI

enum MclTab: Int, CaseIterable, Sendable {
    case apps = 0
    case homebrew = 1
    case orphaned = 2
    case dev = 3
    case plugins = 4
    case pkgs = 5
    case services = 6

    var title: String {
        switch self {
        case .apps: return "Apps"
        case .homebrew: return "Homebrew"
        case .orphaned: return "Orphaned"
        case .dev: return "Dev"
        case .plugins: return "Plugins"
        case .pkgs: return "PKGs"
        case .services: return "Services"
        }
    }

    static var titles: [String] { allCases.map(\.title) }
}

enum BrewSubTab: Int, CaseIterable, Sendable {
    case installed = 0
    case catalog = 1
    case taps = 2
    case maintenance = 3

    var title: String {
        switch self {
        case .installed: return "Installed"
        case .catalog: return "Search/Install"
        case .taps: return "Taps"
        case .maintenance: return "Maintenance"
        }
    }

    /// Cycles the 3 primary Homebrew modes via `m` (matching Dev tab ergonomics).
    func nextMainMode() -> BrewSubTab {
        switch self {
        case .installed: return .taps
        case .taps: return .maintenance
        case .maintenance: return .installed
        case .catalog: return .installed
        }
    }
}

enum DevSubMode: Int, CaseIterable, Sendable {
    case caches = 0
    case workspaces = 1
    case pip = 2

    var title: String {
        switch self {
        case .caches: return "Caches & Toolchains"
        case .workspaces: return "Orphaned Workspaces"
        case .pip: return "Python pip"
        }
    }

    func next() -> DevSubMode {
        let all = Self.allCases
        return all[(rawValue + 1) % all.count]
    }
}

enum InlineInputPurpose {
    case filter
    case brewSearch
    case brewAddTap
    case settingsAddFolder
}

struct PendingConfirmation {
    let prompt: ConfirmPrompt
    let onConfirm: @MainActor () async -> Void
}

@MainActor
final class AppStateModel {
    var activeTab: MclTab = .apps
    var fdaStatus: FDAStatus = FDACheck.check()

    // Per-tab cursor & scroll
    var cursors: [MclTab: Int] = [:]
    var scrolls: [MclTab: Int] = [:]

    // Inline filter / input
    var filterText: [MclTab: String] = [:]
    var activeInput: InlineInputPurpose? = nil
    var inputDraft: String = ""

    // Settings modal
    var showSettings: Bool = false
    var settingsCursor: Int = 0

    // Busy & status
    var isBusy: Bool = false
    var busyText: String = ""
    var statusMessage: String? = nil
    var statusIsError: Bool = false
    var pendingConfirm: PendingConfirmation? = nil

    // MARK: - Tab 1: Apps
    var apps: [AppInfo] = []
    var appsLoaded: Bool = false
    var appsLoading: Bool = false
    var selectedAppIds: Set<String> = []
    // Drill-down into a specific app's files
    var activeAppDetail: AppInfo? = nil
    var appDetailFiles: [AppRelatedFile] = []
    var appDetailLoading: Bool = false
    var appDetailSelectedIds: Set<String> = []
    var appDetailCursor: Int = 0
    var appDetailScroll: Int = 0

    // MARK: - Tab 2: Homebrew (no auto-update)
    var brewInstalled: Bool = HomebrewService.isInstalled
    var brewSubTab: BrewSubTab = .installed
    var brewPackages: [BrewPackage] = []
    var brewCatalogResults: [BrewPackage] = []
    var brewCatalogQuery: String = ""
    var brewTaps: [BrewTap] = []
    var brewMaintenance: BrewMaintenanceStatus = .empty
    var brewLoaded: Bool = false
    var brewLoading: Bool = false
    var selectedBrewIds: Set<String> = []
    var activeBrewDetail: BrewPackage? = nil

    // MARK: - Tab 3: Orphaned
    var orphans: [OrphanItem] = []
    var orphansLoaded: Bool = false
    var orphansLoading: Bool = false
    var selectedOrphanIds: Set<String> = []

    // MARK: - Tab 4: Dev
    var devMode: DevSubMode = .caches
    var devPaths: [DevPathItem] = []
    var devWorkspaces: [OrphanedWorkspaceItem] = []
    var devPipPackages: [PipPackageItem] = []
    var devLoaded: Bool = false
    var devLoading: Bool = false
    var selectedDevIds: Set<String> = []

    // MARK: - Tab 5: Plugins
    var plugins: [PluginItem] = []
    var pluginsLoaded: Bool = false
    var pluginsLoading: Bool = false
    var selectedPluginIds: Set<String> = []

    // MARK: - Tab 6: PKGs
    var pkgs: [PKGInfo] = []
    var pkgsLoaded: Bool = false
    var pkgsLoading: Bool = false
    var selectedPkgIds: Set<String> = []
    var activePkgDetail: PKGInfo? = nil
    var pkgBomFiles: [String] = []
    var pkgBomLoading: Bool = false
    var pkgBomSelectedPaths: Set<String> = []
    var pkgBomCursor: Int = 0
    var pkgBomScroll: Int = 0

    // MARK: - Tab 7: Services
    var services: [LaunchServiceItem] = []
    var servicesLoaded: Bool = false
    var servicesLoading: Bool = false
    var serviceFilter: LaunchServiceFilter = .all
    var selectedServiceIds: Set<String> = []

    // MARK: - Convenience Accessors

    var currentFilter: String {
        get { filterText[activeTab] ?? "" }
        set { filterText[activeTab] = newValue }
    }

    var currentCursor: Int {
        get {
            if activeTab == .apps, activeAppDetail != nil { return appDetailCursor }
            if activeTab == .pkgs, activePkgDetail != nil { return pkgBomCursor }
            return cursors[activeTab] ?? 0
        }
        set {
            if activeTab == .apps, activeAppDetail != nil { appDetailCursor = newValue; return }
            if activeTab == .pkgs, activePkgDetail != nil { pkgBomCursor = newValue; return }
            cursors[activeTab] = newValue
        }
    }

    var currentScroll: Int {
        get {
            if activeTab == .apps, activeAppDetail != nil { return appDetailScroll }
            if activeTab == .pkgs, activePkgDetail != nil { return pkgBomScroll }
            return scrolls[activeTab] ?? 0
        }
        set {
            if activeTab == .apps, activeAppDetail != nil { appDetailScroll = newValue; return }
            if activeTab == .pkgs, activePkgDetail != nil { pkgBomScroll = newValue; return }
            scrolls[activeTab] = newValue
        }
    }

    func setStatus(_ text: String, isError: Bool = false) {
        statusMessage = text
        statusIsError = isError
    }

    // MARK: - Filtered Collections

    var filteredApps: [AppInfo] {
        fuzzyFilterItems(apps, query: currentFilter) { "\($0.appName) \($0.bundleIdentifier)" }
    }

    var filteredAppDetailFiles: [AppRelatedFile] {
        fuzzyFilterItems(appDetailFiles, query: currentFilter) { "\($0.category.rawValue) \($0.url.path)" }
    }

    var filteredBrewPackages: [BrewPackage] {
        fuzzyFilterItems(brewPackages, query: currentFilter) { "\($0.name) \($0.displayName) \($0.description)" }
    }

    var filteredBrewCatalog: [BrewPackage] {
        fuzzyFilterItems(brewCatalogResults, query: currentFilter) { $0.name }
    }

    var filteredBrewTaps: [BrewTap] {
        fuzzyFilterItems(brewTaps, query: currentFilter) { $0.name }
    }

    var filteredOrphans: [OrphanItem] {
        fuzzyFilterItems(orphans, query: currentFilter) { "\($0.name) \($0.url.path)" }
    }

    var filteredDevPaths: [DevPathItem] {
        fuzzyFilterItems(devPaths, query: currentFilter) { "\($0.environmentName) \($0.path) \($0.badgeLabel ?? "")" }
    }

    var filteredDevWorkspaces: [OrphanedWorkspaceItem] {
        fuzzyFilterItems(devWorkspaces, query: currentFilter) { "\($0.ideName) \($0.missingFolderPath)" }
    }

    var filteredDevPip: [PipPackageItem] {
        fuzzyFilterItems(devPipPackages, query: currentFilter) { "\($0.name) \($0.version)" }
    }

    var filteredPlugins: [PluginItem] {
        fuzzyFilterItems(plugins, query: currentFilter) { "\($0.category) \($0.name) \($0.path)" }
    }

    var filteredPkgs: [PKGInfo] {
        fuzzyFilterItems(pkgs, query: currentFilter) { "\($0.displayName) \($0.packageId)" }
    }

    var filteredPkgBomFiles: [String] {
        fuzzyFilterItems(pkgBomFiles, query: currentFilter) { $0 }
    }

    var filteredServices: [LaunchServiceItem] {
        let byFilter = services.filter { item in
            switch serviceFilter {
            case .all: return true
            case .loaded: return item.isLoaded
            case .unloaded: return !item.isLoaded
            case .running: return item.isRunning
            case .agents: return item.type == .agent
            case .daemons: return item.type == .daemon
            case .services: return item.type == .service
            }
        }
        return fuzzyFilterItems(byFilter, query: currentFilter) { "\($0.label) \($0.path)" }
    }

    static let maintenanceActions: [(id: String, title: String, subtitle: String)] = [
        ("update", "Update Homebrew Index", "Runs `brew update` to refresh formulae & casks metadata"),
        ("upgrade_all", "Upgrade All Outdated Packages", "Runs `brew upgrade` across all outdated packages"),
        ("cleanup", "Clean Cache & Old Versions", "Runs `brew cleanup --prune=all` to reclaim disk space"),
        ("autoremove", "Autoremove Unused Dependencies", "Runs `brew autoremove` to prune orphaned dependencies"),
        ("doctor", "Run Brew Doctor", "Checks your Homebrew installation for potential issues"),
        ("toggle_analytics", "Toggle Homebrew Analytics", "Enables or disables Homebrew anonymous analytics")
    ]
}
