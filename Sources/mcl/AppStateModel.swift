import Foundation
import MclCore
import MclTUI

enum MclTab: Int, CaseIterable, Sendable {
    case apps = 0
    case dev = 1
    case homebrew = 2
    case orphaned = 3
    case pkgs = 4
    case plugins = 5
    case services = 6

    var title: String {
        switch self {
        case .apps: return "Apps"
        case .dev: return "Dev"
        case .homebrew: return "Homebrew"
        case .orphaned: return "Orphaned"
        case .pkgs: return "PKGs"
        case .plugins: return "Plugins"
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

    /// Cycles the 3 primary Homebrew modes forward via `m` (matching Dev tab ergonomics).
    func nextMainMode() -> BrewSubTab {
        switch self {
        case .installed: return .taps
        case .taps: return .maintenance
        case .maintenance: return .installed
        case .catalog: return .installed
        }
    }

    /// Cycles the 3 primary Homebrew modes backward via `Shift+M`.
    func prevMainMode() -> BrewSubTab {
        switch self {
        case .installed: return .maintenance
        case .maintenance: return .taps
        case .taps: return .installed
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

    func prev() -> DevSubMode {
        let all = Self.allCases
        return all[(rawValue - 1 + all.count) % all.count]
    }
}

enum InlineInputPurpose {
    case brewSearch
    case brewAddTap
    case settingsAddFolder
}

struct PendingConfirmation {
    let prompt: ConfirmPrompt
    let onConfirm: @MainActor () async -> Void
}

struct PKGBomEntry: Identifiable, Hashable, Sendable {
    var id: String { path }
    let path: String
    let isProtected: Bool
    let isSelfProtected: Bool
}

@MainActor
final class AppStateModel {
    var activeTab: MclTab = .apps
    var fdaStatus: FDAStatus = FDACheck.check()

    // Per-tab cursor & scroll
    var cursors: [MclTab: Int] = [:]
    var scrolls: [MclTab: Int] = [:]

    // Inline input
    var activeInput: InlineInputPurpose? = nil
    var inputDraft: String = ""

    // Fast list filter (`/`)
    var filterQuery: String = ""
    var isSearchInputActive: Bool = false

    // Modals
    var showHelp: Bool = false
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
    var brewMaintenanceEnv: HomebrewService.BrewEnvironmentInfo? = nil
    var brewMaintenance: BrewMaintenanceStatus = .empty
    var brewMaintenanceLoaded: Bool = false
    var brewMaintenanceLoading: Bool = false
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
    var devCachesLoaded: Bool = false
    var devWorkspacesLoaded: Bool = false
    var devPipLoaded: Bool = false
    var devLoading: Bool = false
    var selectedDevIds: Set<String> = []

    var isCurrentDevSubModeLoaded: Bool {
        switch devMode {
        case .caches: return devCachesLoaded
        case .workspaces: return devWorkspacesLoaded
        case .pip: return devPipLoaded
        }
    }

    func resetDevLoaded() {
        devCachesLoaded = false
        devWorkspacesLoaded = false
        devPipLoaded = false
    }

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
    var pkgBomFiles: [PKGBomEntry] = []
    var pkgBomLoading: Bool = false
    var pkgBomSelectedPaths: Set<String> = []
    var pkgBomCursor: Int = 0
    var pkgBomScroll: Int = 0

    // MARK: - Tab 7: Services
    var services: [LaunchServiceItem] = []
    var servicesLoaded: Bool = false
    var servicesLoading: Bool = false
    var selectedServiceIds: Set<String> = []

    // MARK: - Convenience Accessors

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

    var isFilterSupportedInCurrentView: Bool {
        switch activeTab {
        case .apps:
            return activeAppDetail == nil
        case .homebrew:
            return brewInstalled && brewSubTab == .installed && activeBrewDetail == nil
        case .pkgs:
            return activePkgDetail == nil
        case .orphaned, .dev, .plugins, .services:
            return true
        }
    }

    /// Maps screen row positions (`0..<filteredIndices.count`) to real indices in the active source array.
    var filteredIndices: [Int] {
        switch activeTab {
        case .apps where activeAppDetail == nil:
            return filterRowIndices(in: apps, query: filterQuery) { app in
                [app.appName, app.bundleIdentifier, app.path.lastPathComponent]
            }
        case .homebrew where brewSubTab == .installed:
            return filterRowIndices(in: brewPackages, query: filterQuery) { pkg in
                [pkg.name, pkg.description, pkg.tap]
            }
        case .pkgs where activePkgDetail == nil:
            return filterRowIndices(in: pkgs, query: filterQuery) { pkg in
                [pkg.displayName, pkg.packageId]
            }
        case .orphaned:
            return filterRowIndices(in: orphans, query: filterQuery) { item in
                [item.name, item.url.path]
            }
        case .dev:
            switch devMode {
            case .caches:
                return filterRowIndices(in: devPaths, query: filterQuery) { item in
                    [item.environmentName, item.path, item.badgeLabel ?? ""]
                }
            case .workspaces:
                return filterRowIndices(in: devWorkspaces, query: filterQuery) { ws in
                    [ws.ideName, ws.missingFolderPath, ws.name]
                }
            case .pip:
                return filterRowIndices(in: devPipPackages, query: filterQuery) { pkg in
                    [pkg.name, pkg.version, pkg.location]
                }
            }
        case .plugins:
            return filterRowIndices(in: plugins, query: filterQuery) { item in
                [item.name, item.category, item.path]
            }
        case .services:
            return filterRowIndices(in: services, query: filterQuery) { svc in
                [svc.label, svc.path, svc.type.rawValue, svc.statusSummary]
            }
        default:
            return []
        }
    }

    func resolvedSourceIndex(forScreenRow row: Int) -> Int? {
        let indices = filteredIndices
        guard indices.indices.contains(row) else { return nil }
        return indices[row]
    }

    var isCurrentTabLoading: Bool {
        switch activeTab {
        case .apps:
            return activeAppDetail != nil ? appDetailLoading : appsLoading
        case .homebrew:
            return brewLoading || (brewSubTab == .maintenance && brewMaintenanceLoading)
        case .orphaned:
            return orphansLoading
        case .dev:
            return devLoading
        case .plugins:
            return pluginsLoading
        case .pkgs:
            return activePkgDetail != nil ? pkgBomLoading : pkgsLoading
        case .services:
            return servicesLoading
        }
    }

    func resetFilter() {
        filterQuery = ""
        isSearchInputActive = false
    }

    func setStatus(_ text: String, isError: Bool = false) {
        statusMessage = sanitizeDisplayName(text)
        statusIsError = isError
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
