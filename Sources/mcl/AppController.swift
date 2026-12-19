import Foundation
import MclCore
import MclTUI

@MainActor
final class AppController {
    private let terminal = Terminal.shared
    private let renderer = ScreenRenderer()
    private let state = AppStateModel()
    private var shouldQuit = false
    private var tick = 0

    func run() async {
        terminal.enterRawMode()
        defer { terminal.exitRawMode() }

        if !state.fdaStatus.hasFullDiskAccess {
            state.setStatus(state.fdaStatus.hint, isError: false)
        }

        // Kick off initial Apps scan immediately
        triggerLoadForCurrentTab(force: false)

        while !shouldQuit && !terminal.shouldTerminate() {
            let resized = terminal.consumeResizeFlag()
            let forceRedraw = resized || terminal.consumeFullRedraw()
            if forceRedraw {
                renderer.invalidate()
            }

            render(forceFull: forceRedraw)

            // Poll STDIN on a detached thread so Swift concurrency tasks keep making progress!
            let key: KeyEvent? = await Task.detached(priority: .userInitiated) {
                InputReader.pollKey(timeoutMs: 45)
            }.value

            tick &+= 1

            if let key {
                await handleKey(key)
            }
        }
    }

    // MARK: - Key Handling

    /// Maps Russian ЙЦУКЕН keyboard layout characters to their physical QWERTY hotkey equivalents.
    /// Not applied during inline text entry so Cyrillic search queries still work natively.
    private static func normalizeHotkey(_ key: KeyEvent) -> KeyEvent {
        guard case .char(let ch) = key else { return key }
        let ruToEn: [Character: Character] = [
            "й": "q", "Й": "Q",
            "ц": "w", "Ц": "W",
            "у": "e", "У": "E",
            "к": "r", "К": "R",
            "е": "t", "Е": "T",
            "н": "y", "Н": "Y",
            "г": "u", "Г": "U",
            "ш": "i", "Ш": "I",
            "щ": "o", "Щ": "O",
            "з": "p", "З": "P",
            "ф": "a", "Ф": "A",
            "ы": "s", "Ы": "S",
            "в": "d", "В": "D",
            "а": "f", "А": "F",
            "п": "g", "П": "G",
            "р": "h", "Р": "H",
            "о": "j", "О": "J",
            "л": "k", "Л": "K",
            "д": "l", "Д": "L",
            "я": "z", "Я": "Z",
            "ч": "x", "Ч": "X",
            "с": "c", "С": "C",
            "м": "v", "М": "V",
            "и": "b", "И": "B",
            "т": "n", "Т": "N",
            "ь": "m", "Ь": "M",
            ".": "/"
        ]
        if let mapped = ruToEn[ch] {
            return .char(mapped)
        }
        return key
    }

    private func handleKey(_ rawKey: KeyEvent) async {
        // 1. Ctrl+C always quits cleanly
        if rawKey == .ctrlC {
            shouldQuit = true
            return
        }

        // 2. Inline text input receives raw characters (so Cyrillic search works natively)
        if let inputMode = state.activeInput {
            await handleInlineInput(rawKey, mode: inputMode)
            return
        }

        // Normalize Russian layout -> QWERTY for all command hotkeys
        let key = Self.normalizeHotkey(rawKey)

        // 3. Two-step confirmation bar intercepts all keys ([y/n] / Esc / q)
        if let confirm = state.pendingConfirm {
            switch key {
            case .char("y"), .char("Y"):
                state.pendingConfirm = nil
                await confirm.onConfirm()
            case .char("n"), .char("N"), .escape, .char("q"), .char("Q"):
                state.pendingConfirm = nil
                state.setStatus("Cancelled")
            default:
                break
            }
            return
        }

        // 4. Settings modal overlay
        if state.showSettings {
            handleSettingsKey(key)
            return
        }

        // 5. Brew package detail popup
        if state.activeTab == .homebrew, state.activeBrewDetail != nil {
            if key == .escape || key == .left || key == .char("q") || key == .char("Q") {
                state.activeBrewDetail = nil
            }
            return
        }

        // 6. Global quit / settings / filter / refresh
        switch key {
        case .char("q"), .char("Q"):
            if state.activeTab == .apps, state.activeAppDetail != nil {
                exitDrillDown()
            } else if state.activeTab == .pkgs, state.activePkgDetail != nil {
                exitDrillDown()
            } else {
                shouldQuit = true
            }
            return
        case .char("s"), .char("S"):
            state.showSettings = true
            state.settingsCursor = 0
            return
        case .char("/"):
            state.activeInput = .filter
            state.inputDraft = state.currentFilter
            return
        case .char("r"), .char("R"), .ctrlR:
            triggerLoadForCurrentTab(force: true)
            return
        case .tab:
            let nextRaw = (state.activeTab.rawValue + 1) % MclTab.allCases.count
            switchTab(MclTab(rawValue: nextRaw) ?? .apps)
            return
        case .backTab:
            let prevRaw = (state.activeTab.rawValue - 1 + MclTab.allCases.count) % MclTab.allCases.count
            switchTab(MclTab(rawValue: prevRaw) ?? .apps)
            return
        case .char("1"): switchTab(.apps); return
        case .char("2"): switchTab(.homebrew); return
        case .char("3"): switchTab(.orphaned); return
        case .char("4"): switchTab(.dev); return
        case .char("5"): switchTab(.plugins); return
        case .char("6"): switchTab(.pkgs); return
        case .char("7"): switchTab(.services); return
        default:
            break
        }

        // 7. Navigation & List Actions
        let count = currentVisibleRowCount()
        let viewportH = max(3, terminal.currentSize().height - 8)

        switch key {
        case .up, .char("k"):
            if count > 0 {
                state.currentCursor = max(0, state.currentCursor - 1)
                state.currentScroll = TUIWidgets.adjustScroll(cursor: state.currentCursor, scrollOffset: state.currentScroll, viewportHeight: viewportH, totalCount: count)
            }
        case .down, .char("j"):
            if count > 0 {
                state.currentCursor = min(count - 1, state.currentCursor + 1)
                state.currentScroll = TUIWidgets.adjustScroll(cursor: state.currentCursor, scrollOffset: state.currentScroll, viewportHeight: viewportH, totalCount: count)
            }
        case .pageUp:
            if count > 0 {
                state.currentCursor = max(0, state.currentCursor - max(1, viewportH - 2))
                state.currentScroll = TUIWidgets.adjustScroll(cursor: state.currentCursor, scrollOffset: state.currentScroll, viewportHeight: viewportH, totalCount: count)
            }
        case .pageDown:
            if count > 0 {
                state.currentCursor = min(count - 1, state.currentCursor + max(1, viewportH - 2))
                state.currentScroll = TUIWidgets.adjustScroll(cursor: state.currentCursor, scrollOffset: state.currentScroll, viewportHeight: viewportH, totalCount: count)
            }
        case .home:
            state.currentCursor = 0
            state.currentScroll = 0
        case .end:
            if count > 0 {
                state.currentCursor = count - 1
                state.currentScroll = TUIWidgets.adjustScroll(cursor: state.currentCursor, scrollOffset: state.currentScroll, viewportHeight: viewportH, totalCount: count)
            }
        case .escape, .left:
            if !state.currentFilter.isEmpty {
                state.currentFilter = ""
                state.currentCursor = 0
                state.currentScroll = 0
            } else {
                exitDrillDown()
            }
        case .space:
            toggleSelectionAtCursor()
        case .char("a"), .char("A"):
            toggleSelectAll()
        case .enter, .right:
            await handleEnterOrDrillDown()
        case .char("d"), .char("D"), .backspace, .delete:
            await handleDeleteAction()
        default:
            await handleTabSpecificKey(key)
        }
    }

    private func handleInlineInput(_ key: KeyEvent, mode: InlineInputPurpose) async {
        switch key {
        case .escape:
            if mode == .filter {
                state.currentFilter = ""
                state.currentCursor = 0
                state.currentScroll = 0
            }
            state.activeInput = nil
            state.inputDraft = ""
        case .enter:
            let draft = state.inputDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            state.activeInput = nil
            state.inputDraft = ""
            switch mode {
            case .filter:
                state.currentFilter = draft
                state.currentCursor = 0
                state.currentScroll = 0
            case .brewSearch:
                if !draft.isEmpty {
                    state.brewSubTab = .catalog
                    state.brewCatalogQuery = draft
                    state.cursors[.homebrew] = 0
                    state.scrolls[.homebrew] = 0
                    await runBrewCatalogSearch(query: draft)
                }
            case .brewAddTap:
                if !draft.isEmpty {
                    await runBusy("Adding tap \(draft)...") {
                        let res = await HomebrewService.addTap(draft)
                        self.state.setStatus(res.message, isError: !res.success)
                        if res.success {
                            self.state.brewTaps = await HomebrewService.listTaps()
                        }
                    }
                }
            case .settingsAddFolder:
                if !draft.isEmpty {
                    ConfigStore.shared.update { cfg in
                        if !cfg.customAppFolders.contains(draft) {
                            cfg.customAppFolders.append(draft)
                        }
                    }
                    state.appsLoaded = false
                    state.setStatus("Added app folder: \(draft)")
                }
            }
        case .backspace:
            if !state.inputDraft.isEmpty {
                state.inputDraft.removeLast()
                if mode == .filter {
                    state.currentFilter = state.inputDraft
                    state.currentCursor = 0
                    state.currentScroll = 0
                }
            }
        case .space:
            state.inputDraft.append(" ")
            if mode == .filter {
                state.currentFilter = state.inputDraft
                state.currentCursor = 0
                state.currentScroll = 0
            }
        case .char(let ch):
            state.inputDraft.append(ch)
            if mode == .filter {
                state.currentFilter = state.inputDraft
                state.currentCursor = 0
                state.currentScroll = 0
            }
        default:
            break
        }
    }

    private func handleSettingsKey(_ key: KeyEvent) {
        switch key {
        case .escape, .char("s"), .char("S"), .char("q"):
            state.showSettings = false
        case .up, .char("k"):
            state.settingsCursor = max(0, state.settingsCursor - 1)
        case .down, .char("j"):
            state.settingsCursor = min(4, state.settingsCursor + 1)
        case .space, .enter:
            switch state.settingsCursor {
            case 0:
                ConfigStore.shared.update { $0.searchSensitivity = $0.searchSensitivity.next() }
                state.devLoaded = false
                state.orphansLoaded = false
                state.setStatus("Sensitivity set to \(ConfigStore.shared.current.searchSensitivity.displayName)")
            case 1:
                ConfigStore.shared.update { $0.searchTextContent.toggle() }
            case 2:
                ConfigStore.shared.update { $0.brewCleanupOnAppUninstall.toggle() }
            case 3:
                ConfigStore.shared.update { $0.confirmBeforeDelete.toggle() }
            case 4:
                state.activeInput = .settingsAddFolder
                state.inputDraft = ""
            default:
                break
            }
        case .backspace, .delete:
            if state.settingsCursor == 4 {
                ConfigStore.shared.update { cfg in
                    if cfg.customAppFolders.count > 1 {
                        cfg.customAppFolders.removeLast()
                    }
                }
                state.appsLoaded = false
            }
        default:
            break
        }
    }

    private func handleTabSpecificKey(_ key: KeyEvent) async {
        switch state.activeTab {
        case .homebrew:
            switch key {
            case .char("m"), .char("M"):
                state.brewSubTab = state.brewSubTab.nextMainMode()
                state.cursors[.homebrew] = 0
                state.scrolls[.homebrew] = 0
                state.selectedBrewIds.removeAll()
            case .char("i"), .char("I"):
                if state.brewSubTab == .taps {
                    state.activeInput = .brewAddTap
                    state.inputDraft = ""
                } else {
                    state.activeInput = .brewSearch
                    state.inputDraft = state.brewCatalogQuery
                }
            case .char("u"):
                if state.brewSubTab == .installed {
                    let list = state.filteredBrewPackages
                    guard list.indices.contains(state.currentCursor) else { return }
                    let pkg = list[state.currentCursor]
                    await runBusy("Upgrading \(pkg.name)...") {
                        let res = await HomebrewService.upgrade(package: pkg)
                        self.redrawIfNeeded()
                        self.state.setStatus(res.message, isError: !res.success)
                        await self.loadHomebrew(force: true)
                    }
                }
            case .char("U"):
                await runBusy("Upgrading all Homebrew packages...") {
                    let res = await HomebrewService.upgradeAll()
                    self.state.setStatus(res.message, isError: !res.success)
                    await self.loadHomebrew(force: true)
                }
            case .char("p"), .char("P"):
                if state.brewSubTab == .installed {
                    let list = state.filteredBrewPackages
                    guard list.indices.contains(state.currentCursor) else { return }
                    let pkg = list[state.currentCursor]
                    await runBusy("\(pkg.isPinned ? "Unpinning" : "Pinning") \(pkg.name)...") {
                        let res = await HomebrewService.togglePin(package: pkg)
                        self.state.setStatus(res.message, isError: !res.success)
                        await self.loadHomebrew(force: true)
                    }
                }
            default:
                break
            }

        case .dev:
            switch key {
            case .char("m"), .char("M"):
                state.devMode = state.devMode.next()
                state.cursors[.dev] = 0
                state.scrolls[.dev] = 0
                state.selectedDevIds.removeAll()
                await loadDevSubModeIfNeeded()
            case .char("c"), .char("C"):
                // Clear contents only (preserving root folder — Pearcleaner fork fix!)
                if state.devMode == .caches {
                    let targets = selectedOrFocusedDevPaths()
                    guard !targets.isEmpty else { return }
                    let totalBytes = targets.reduce(Int64(0)) { $0 + $1.size }
                    await requestConfirm(
                        message: "Move contents of \(targets.count) folder(s) (\(formatBytes(totalBytes))) to Trash? [y/n]"
                    ) { [weak self] in
                        guard let self else { return }
                        await self.runBusy("Clearing folder contents...") {
                            var cleared = 0
                            for item in targets {
                                let res = TrashManager.shared.trashDirectoryContents(at: item.path, bundleName: "Dev-\(item.environmentName)")
                                if res.success { cleared += 1 }
                            }
                            self.redrawIfNeeded()
                            self.state.selectedDevIds.removeAll()
                            self.state.setStatus("Cleared contents of \(cleared) folder(s) to Trash")
                            await self.loadDev(force: true)
                        }
                    }
                }
            default:
                break
            }

        case .pkgs:
            if key == .char("f") || key == .char("F"), state.activePkgDetail == nil {
                let list = state.filteredPkgs
                guard list.indices.contains(state.currentCursor) else { return }
                let pkg = list[state.currentCursor]
                guard !pkg.isProtected else {
                    state.setStatus("Blocked: [🔒 self] protected package", isError: true)
                    return
                }
                await requestConfirm(message: "Forget PKG receipt '\(pkg.displayName)' (move to Trash)? [y/n]") { [weak self] in
                    guard let self else { return }
                    await self.runBusy("Forgetting \(pkg.displayName)...") {
                        let res = await PKGManager.forgetPackage(pkg)
                        self.state.setStatus(res.success ? "Forgot \(pkg.displayName)" : (res.error ?? "Forget failed"), isError: !res.success)
                        if res.success {
                            self.state.pkgs.removeAll { $0.packageId == pkg.packageId }
                        }
                    }
                }
            }

        case .services:
            switch key {
            case .char("f"), .char("F"):
                state.serviceFilter = state.serviceFilter.next()
                state.cursors[.services] = 0
                state.scrolls[.services] = 0
            case .char("l"), .char("L"):
                let list = state.filteredServices
                guard list.indices.contains(state.currentCursor) else { return }
                let svc = list[state.currentCursor]
                let action = svc.isLoaded ? "Unloading" : "Loading"
                await runBusy("\(action) \(svc.label)...") {
                    let res = svc.isLoaded
                        ? await ServiceScanner.unloadService(svc)
                        : await ServiceScanner.loadService(svc)
                    self.redrawIfNeeded()
                    self.state.setStatus(res.success ? "\(action) succeeded for \(svc.label)" : res.message, isError: !res.success)
                    await self.loadServices(force: true)
                }
            default:
                break
            }

        default:
            break
        }
    }

    // MARK: - Tab Switching & Loading

    private func switchTab(_ tab: MclTab) {
        state.activeTab = tab
        state.activeBrewDetail = nil
        triggerLoadForCurrentTab(force: false)
    }

    private func exitDrillDown() {
        if state.activeTab == .apps, state.activeAppDetail != nil {
            state.activeAppDetail = nil
            state.appDetailFiles = []
            state.appDetailSelectedIds.removeAll()
        } else if state.activeTab == .homebrew, state.brewSubTab == .catalog {
            state.brewSubTab = .installed
            state.cursors[.homebrew] = 0
            state.scrolls[.homebrew] = 0
        } else if state.activeTab == .pkgs, state.activePkgDetail != nil {
            state.activePkgDetail = nil
            state.pkgBomFiles = []
            state.pkgBomSelectedPaths.removeAll()
        }
    }

    private func triggerLoadForCurrentTab(force: Bool) {
        switch state.activeTab {
        case .apps:
            if !state.appsLoaded || force {
                Task { await self.loadApps(force: force) }
            }
        case .homebrew:
            if !state.brewLoaded || force {
                Task { await self.loadHomebrew(force: force) }
            }
        case .orphaned:
            if !state.orphansLoaded || force {
                Task { await self.loadOrphans(force: force) }
            }
        case .dev:
            if !state.devLoaded || force {
                Task { await self.loadDev(force: force) }
            }
        case .plugins:
            if !state.pluginsLoaded || force {
                Task { await self.loadPlugins(force: force) }
            }
        case .pkgs:
            if !state.pkgsLoaded || force {
                Task { await self.loadPkgs(force: force) }
            }
        case .services:
            if !state.servicesLoaded || force {
                Task { await self.loadServices(force: force) }
            }
        }
    }

    private func loadApps(force: Bool) async {
        guard !state.appsLoading else { return }
        state.appsLoading = true
        let scanned = await AppScanner.scanApps()
        state.apps = scanned
        state.appsLoaded = true
        state.appsLoading = false
        clampCursor(for: .apps, count: state.filteredApps.count)
    }

    private func loadHomebrew(force: Bool) async {
        guard !state.brewLoading else { return }
        state.brewInstalled = HomebrewService.isInstalled
        guard state.brewInstalled else {
            state.brewLoaded = true
            return
        }
        state.brewLoading = true
        async let pkgs = HomebrewService.loadInstalledPackages()
        async let taps = HomebrewService.listTaps()
        let (loadedPkgs, loadedTaps) = await (pkgs, taps)
        state.brewPackages = loadedPkgs
        state.brewTaps = loadedTaps
        state.brewMaintenance = await HomebrewService.loadMaintenanceStatus(installed: loadedPkgs)
        state.brewLoaded = true
        state.brewLoading = false
        clampCursor(for: .homebrew, count: currentVisibleRowCount())
    }

    private func runBrewCatalogSearch(query: String) async {
        await runBusy("Searching Homebrew for '\(query)'...") {
            let installedIds = Set(self.state.brewPackages.map(\.id))
            let results = await HomebrewService.searchCatalog(query: query, installedNames: installedIds)
            self.state.brewCatalogResults = results
            self.state.setStatus("Found \(results.count) Homebrew result(s) for '\(query)'")
        }
    }

    private func loadOrphans(force: Bool) async {
        guard !state.orphansLoading else { return }
        state.orphansLoading = true
        if !state.appsLoaded {
            state.apps = await AppScanner.scanApps()
            state.appsLoaded = true
        }
        let scanner = OrphanScanner(installedApps: state.apps)
        state.orphans = await scanner.scan()
        state.orphansLoaded = true
        state.orphansLoading = false
        clampCursor(for: .orphaned, count: state.filteredOrphans.count)
    }

    private func loadDev(force: Bool) async {
        guard !state.devLoading else { return }
        state.devLoading = true
        state.devPaths = await DevScanner.scanEnvironmentPaths()
        if state.devMode == .workspaces {
            state.devWorkspaces = await DevScanner.scanOrphanedWorkspaces()
        } else if state.devMode == .pip {
            state.devPipPackages = await DevScanner.scanPipPackages()
        }
        state.devLoaded = true
        state.devLoading = false
        clampCursor(for: .dev, count: currentVisibleRowCount())
    }

    private func loadDevSubModeIfNeeded() async {
        switch state.devMode {
        case .caches:
            if state.devPaths.isEmpty { await loadDev(force: true) }
        case .workspaces:
            state.devLoading = true
            state.devWorkspaces = await DevScanner.scanOrphanedWorkspaces()
            state.devLoading = false
        case .pip:
            state.devLoading = true
            state.devPipPackages = await DevScanner.scanPipPackages()
            state.devLoading = false
        }
    }

    private func loadPlugins(force: Bool) async {
        guard !state.pluginsLoading else { return }
        state.pluginsLoading = true
        state.plugins = await PluginScanner.scan()
        state.pluginsLoaded = true
        state.pluginsLoading = false
        clampCursor(for: .plugins, count: state.filteredPlugins.count)
    }

    private func loadPkgs(force: Bool) async {
        guard !state.pkgsLoading else { return }
        state.pkgsLoading = true
        state.pkgs = await PKGManager.listPackages()
        state.pkgsLoaded = true
        state.pkgsLoading = false
        clampCursor(for: .pkgs, count: state.filteredPkgs.count)
    }

    private func loadServices(force: Bool) async {
        guard !state.servicesLoading else { return }
        state.servicesLoading = true
        state.services = await ServiceScanner.scan()
        state.servicesLoaded = true
        state.servicesLoading = false
        clampCursor(for: .services, count: state.filteredServices.count)
    }

    private func clampCursor(for tab: MclTab, count: Int) {
        let cur = state.cursors[tab] ?? 0
        state.cursors[tab] = count == 0 ? 0 : min(cur, count - 1)
    }

    // MARK: - Selection, Drill-Down & Deletion

    private func toggleSelectionAtCursor() {
        let cur = state.currentCursor
        switch state.activeTab {
        case .apps:
            if state.activeAppDetail != nil {
                let files = state.filteredAppDetailFiles
                guard files.indices.contains(cur) else { return }
                let item = files[cur]
                if item.isProtected { state.setStatus("Protected item cannot be selected", isError: true); return }
                toggleSet(&state.appDetailSelectedIds, id: item.id)
            } else {
                let list = state.filteredApps
                guard list.indices.contains(cur) else { return }
                let app = list[cur]
                if app.isRestricted { state.setStatus("Protected system/self app", isError: true); return }
                toggleSet(&state.selectedAppIds, id: app.id)
            }
        case .homebrew:
            if state.brewSubTab == .installed {
                let list = state.filteredBrewPackages
                guard list.indices.contains(cur) else { return }
                let pkg = list[cur]
                if pkg.isSelfProtected { state.setStatus("Blocked: [🔒 self] protected package", isError: true); return }
                toggleSet(&state.selectedBrewIds, id: pkg.id)
            }
        case .orphaned:
            let list = state.filteredOrphans
            guard list.indices.contains(cur) else { return }
            let item = list[cur]
            if item.isProtected { state.setStatus("Protected path cannot be selected", isError: true); return }
            toggleSet(&state.selectedOrphanIds, id: item.id)
        case .dev:
            switch state.devMode {
            case .caches:
                let list = state.filteredDevPaths
                guard list.indices.contains(cur) else { return }
                toggleSet(&state.selectedDevIds, id: list[cur].id)
            case .workspaces:
                let list = state.filteredDevWorkspaces
                guard list.indices.contains(cur) else { return }
                toggleSet(&state.selectedDevIds, id: list[cur].id)
            case .pip:
                let list = state.filteredDevPip
                guard list.indices.contains(cur) else { return }
                let pkg = list[cur]
                if pkg.isProtected {
                    state.setStatus("Protected \(pkg.protectionReason ?? "system") pip package (read-only)", isError: true)
                    return
                }
                toggleSet(&state.selectedDevIds, id: pkg.id)
            }
        case .plugins:
            let list = state.filteredPlugins
            guard list.indices.contains(cur) else { return }
            let item = list[cur]
            if item.isProtected { state.setStatus("Protected plugin", isError: true); return }
            toggleSet(&state.selectedPluginIds, id: item.id)
        case .pkgs:
            if state.activePkgDetail != nil {
                let list = state.filteredPkgBomFiles
                guard list.indices.contains(cur) else { return }
                let path = list[cur]
                if !TrashManager.shared.isSafeToDelete(path) { state.setStatus("Protected path", isError: true); return }
                toggleSet(&state.pkgBomSelectedPaths, id: path)
            } else {
                let list = state.filteredPkgs
                guard list.indices.contains(cur) else { return }
                let pkg = list[cur]
                if pkg.isProtected { state.setStatus("Blocked: [🔒 self] protected PKG", isError: true); return }
                toggleSet(&state.selectedPkgIds, id: pkg.id)
            }
        case .services:
            let list = state.filteredServices
            guard list.indices.contains(cur) else { return }
            let svc = list[cur]
            if !svc.canRemove { state.setStatus("Service cannot be removed directly", isError: true); return }
            toggleSet(&state.selectedServiceIds, id: svc.id)
        }
    }

    private func toggleSelectAll() {
        switch state.activeTab {
        case .apps:
            if state.activeAppDetail != nil {
                let safeIds = Set(state.filteredAppDetailFiles.filter { !$0.isProtected }.map(\.id))
                state.appDetailSelectedIds = state.appDetailSelectedIds == safeIds ? [] : safeIds
            } else {
                let safeIds = Set(state.filteredApps.filter { !$0.isRestricted }.map(\.id))
                state.selectedAppIds = state.selectedAppIds == safeIds ? [] : safeIds
            }
        case .homebrew:
            if state.brewSubTab == .installed {
                let safeIds = Set(state.filteredBrewPackages.filter { !$0.isSelfProtected }.map(\.id))
                state.selectedBrewIds = state.selectedBrewIds == safeIds ? [] : safeIds
            }
        case .orphaned:
            let safeIds = Set(state.filteredOrphans.filter { !$0.isProtected }.map(\.id))
            state.selectedOrphanIds = state.selectedOrphanIds == safeIds ? [] : safeIds
        case .dev:
            switch state.devMode {
            case .caches:
                // Only select safe caches (never userData — matching fork safety!)
                let safeIds = Set(state.filteredDevPaths.filter { $0.category == .cache }.map(\.id))
                state.selectedDevIds = state.selectedDevIds == safeIds ? [] : safeIds
            case .workspaces:
                let ids = Set(state.filteredDevWorkspaces.map(\.id))
                state.selectedDevIds = state.selectedDevIds == ids ? [] : ids
            case .pip:
                let ids = Set(state.filteredDevPip.filter { !$0.isProtected }.map(\.id))
                state.selectedDevIds = state.selectedDevIds == ids ? [] : ids
            }
        case .plugins:
            let safeIds = Set(state.filteredPlugins.filter { !$0.isProtected }.map(\.id))
            state.selectedPluginIds = state.selectedPluginIds == safeIds ? [] : safeIds
        case .pkgs:
            if state.activePkgDetail != nil {
                let safe = Set(state.filteredPkgBomFiles.filter { TrashManager.shared.isSafeToDelete($0) })
                state.pkgBomSelectedPaths = state.pkgBomSelectedPaths == safe ? [] : safe
            }
        case .services:
            let safeIds = Set(state.filteredServices.filter(\.canRemove).map(\.id))
            state.selectedServiceIds = state.selectedServiceIds == safeIds ? [] : safeIds
        }
    }

    private func handleEnterOrDrillDown() async {
        let cur = state.currentCursor
        switch state.activeTab {
        case .apps:
            if state.activeAppDetail != nil {
                toggleSelectionAtCursor()
                return
            }
            let list = state.filteredApps
            guard list.indices.contains(cur) else { return }
            let app = list[cur]
            state.activeAppDetail = app
            state.appDetailFiles = []
            state.appDetailSelectedIds = []
            state.appDetailCursor = 0
            state.appDetailScroll = 0
            state.appDetailLoading = true
            Task {
                let fetcher = AppPathsFetcher(appInfo: app, allApps: self.state.apps)
                let files = await fetcher.findRelatedFiles()
                guard self.state.activeAppDetail?.id == app.id else { return }
                self.state.appDetailFiles = files
                self.state.appDetailSelectedIds = Set(files.filter { !$0.isProtected }.map(\.id))
                self.state.appDetailLoading = false
            }

        case .homebrew:
            switch state.brewSubTab {
            case .installed:
                let list = state.filteredBrewPackages
                guard list.indices.contains(cur) else { return }
                state.activeBrewDetail = list[cur]
            case .catalog:
                let list = state.filteredBrewCatalog
                guard list.indices.contains(cur) else { return }
                let pkg = list[cur]
                guard !pkg.isInstalled else {
                    state.setStatus("\(pkg.name) is already installed")
                    return
                }
                await requestConfirm(message: "Install Homebrew \(pkg.isCask ? "cask" : "formula") '\(pkg.name)'? [y/n]", isDanger: false) { [weak self] in
                    guard let self else { return }
                    await self.runBusy("Installing \(pkg.name)...") {
                        let res = await HomebrewService.install(package: pkg)
                        self.redrawIfNeeded()
                        self.state.setStatus(res.message, isError: !res.success)
                        if res.success { await self.loadHomebrew(force: true) }
                    }
                }
            case .taps:
                break
            case .maintenance:
                let actions = AppStateModel.maintenanceActions
                guard actions.indices.contains(cur) else { return }
                let action = actions[cur]
                if action.id == "upgrade_all" {
                    await runBusy("Running brew upgrade...") {
                        let res = await HomebrewService.upgradeAll()
                        self.state.setStatus(res.message, isError: !res.success)
                        await self.loadHomebrew(force: true)
                    }
                } else if action.id == "toggle_analytics" {
                    let target = state.brewMaintenance.analyticsEnabled ? "analytics_off" : "analytics_on"
                    await runBusy("Updating Homebrew analytics...") {
                        let res = await HomebrewService.runMaintenanceAction(target)
                        self.state.setStatus(res.message, isError: !res.success)
                        await self.loadHomebrew(force: true)
                    }
                } else if action.id == "cleanup" {
                    await requestConfirm(message: "Run 'brew cleanup --prune=all' to remove cached downloads (\(formatBytes(state.brewMaintenance.cacheSize)))? [y/n]") { [weak self] in
                        guard let self else { return }
                        await self.runBusy("Running \(action.title)...") {
                            let res = await HomebrewService.runMaintenanceAction("cleanup")
                            self.state.setStatus(res.message, isError: !res.success)
                            await self.loadHomebrew(force: true)
                        }
                    }
                } else if action.id == "autoremove" {
                    await requestConfirm(message: "Run 'brew autoremove' to uninstall unused dependencies? [y/n]") { [weak self] in
                        guard let self else { return }
                        await self.runBusy("Running \(action.title)...") {
                            let res = await HomebrewService.runMaintenanceAction("autoremove")
                            self.state.setStatus(res.message, isError: !res.success)
                            await self.loadHomebrew(force: true)
                        }
                    }
                } else {
                    await runBusy("Running \(action.title)...") {
                        let res = await HomebrewService.runMaintenanceAction(action.id)
                        self.state.setStatus(res.message, isError: !res.success)
                        await self.loadHomebrew(force: true)
                    }
                }
            }

        case .pkgs:
            if state.activePkgDetail != nil {
                toggleSelectionAtCursor()
                return
            }
            let list = state.filteredPkgs
            guard list.indices.contains(cur) else { return }
            let pkg = list[cur]
            state.activePkgDetail = pkg
            state.pkgBomFiles = []
            state.pkgBomSelectedPaths = []
            state.pkgBomCursor = 0
            state.pkgBomScroll = 0
            state.pkgBomLoading = true
            Task {
                let files = await PKGManager.loadBOMFiles(for: pkg)
                guard self.state.activePkgDetail?.id == pkg.id else { return }
                let existing = files.filter { FileManager.default.fileExists(atPath: $0) }
                self.state.pkgBomFiles = existing
                self.state.pkgBomSelectedPaths = Set(existing.filter { TrashManager.shared.isSafeToDelete($0) })
                self.state.pkgBomLoading = false
            }

        default:
            toggleSelectionAtCursor()
        }
    }

    private func handleDeleteAction() async {
        switch state.activeTab {
        case .apps:
            if let app = state.activeAppDetail {
                let selectedFiles = state.appDetailFiles.filter { state.appDetailSelectedIds.contains($0.id) && !$0.isProtected }
                guard !selectedFiles.isEmpty else { state.setStatus("No files selected", isError: true); return }
                let totalSize = selectedFiles.reduce(Int64(0)) { $0 + $1.size }
                await requestConfirm(message: "Move \(selectedFiles.count) file(s) (\(formatBytes(totalSize))) to Trash? [y/n]") { [weak self] in
                    guard let self else { return }
                    await self.runBusy("Moving \(app.appName) files to Trash...") {
                        terminateRunningApp(bundlePath: app.path.path)
                        let res = TrashManager.shared.moveToTrash(urls: selectedFiles.map(\.url), bundleName: app.appName)
                        self.redrawIfNeeded()
                        if res.success {
                            if ConfigStore.shared.current.brewCleanupOnAppUninstall, let cask = app.cask {
                                await HomebrewService.cleanupCaskMetadata(caskName: cask)
                            }
                            self.state.setStatus("Moved \(res.trashedCount) file(s) of \(app.appName) to Trash ✓")
                            self.exitDrillDown()
                            await self.loadApps(force: true)
                        } else {
                            self.state.setStatus(res.error ?? "Trash failed", isError: true)
                        }
                    }
                }
            } else {
                let targets = selectedOrFocusedApps()
                guard !targets.isEmpty else { return }
                await runBusy("Scanning related files for \(targets.count) app(s)...") {
                    var allFiles: [AppRelatedFile] = []
                    for app in targets {
                        let fetcher = AppPathsFetcher(appInfo: app, allApps: self.state.apps)
                        allFiles.append(contentsOf: await fetcher.findRelatedFiles())
                    }
                    let safeFiles = allFiles.filter { !$0.isProtected }
                    let totalBytes = safeFiles.reduce(Int64(0)) { $0 + $1.size }
                    let appNames = targets.map(\.appName).joined(separator: ", ")
                    await self.requestConfirm(message: "Move \(safeFiles.count) file(s) (\(formatBytes(totalBytes))) for \(appNames) to Trash? [y/n]") { [weak controller = self] in
                        guard let self = controller else { return }
                        await self.runBusy("Removing \(targets.count) app(s)...") {
                            for app in targets { terminateRunningApp(bundlePath: app.path.path) }
                            let res = TrashManager.shared.moveToTrash(
                                urls: safeFiles.map(\.url),
                                bundleName: targets.count == 1 ? targets[0].appName : "Apps(\(targets.count))"
                            )
                            self.redrawIfNeeded()
                            if res.success {
                                if ConfigStore.shared.current.brewCleanupOnAppUninstall {
                                    for app in targets {
                                        if let cask = app.cask { await HomebrewService.cleanupCaskMetadata(caskName: cask) }
                                    }
                                }
                                self.state.selectedAppIds.removeAll()
                                self.state.setStatus("Moved \(res.trashedCount) file(s) to Trash ✓")
                                await self.loadApps(force: true)
                            } else {
                                self.state.setStatus(res.error ?? "Trash failed", isError: true)
                            }
                        }
                    }
                }
            }

        case .homebrew:
            if state.brewSubTab == .installed {
                let targets = selectedOrFocusedBrewPackages()
                guard !targets.isEmpty else { return }
                if targets.allSatisfy(\.isSelfProtected) {
                    state.setStatus("Blocked: cannot uninstall [🔒 self]", isError: true)
                    return
                }
                let safe = targets.filter { !$0.isSelfProtected }
                await requestConfirm(message: "Uninstall \(safe.count) Homebrew package(s)? [y/n]") { [weak self] in
                    guard let self else { return }
                    await self.runBusy("Uninstalling \(safe.count) Homebrew package(s)...") {
                        let res = await HomebrewService.uninstall(packages: safe)
                        self.redrawIfNeeded()
                        self.state.selectedBrewIds.removeAll()
                        self.state.setStatus(res.message, isError: !res.success)
                        await self.loadHomebrew(force: true)
                    }
                }
            } else if state.brewSubTab == .taps {
                let list = state.filteredBrewTaps
                guard list.indices.contains(state.currentCursor) else { return }
                let tap = list[state.currentCursor]
                guard !tap.isSelfProtected else { state.setStatus("Protected tap [🔒 self]", isError: true); return }
                await requestConfirm(message: "Remove Homebrew tap '\(tap.name)'? [y/n]") { [weak self] in
                    guard let self else { return }
                    await self.runBusy("Removing tap \(tap.name)...") {
                        let res = await HomebrewService.removeTap(tap)
                        self.state.setStatus(res.message, isError: !res.success)
                        if res.success { self.state.brewTaps = await HomebrewService.listTaps() }
                    }
                }
            }

        case .orphaned:
            let targets = selectedOrFocusedOrphans()
            guard !targets.isEmpty else { return }
            let totalBytes = targets.reduce(Int64(0)) { $0 + $1.size }
            await requestConfirm(message: "Move \(targets.count) orphaned item(s) (\(formatBytes(totalBytes))) to Trash? [y/n]") { [weak self] in
                guard let self else { return }
                await self.runBusy("Moving orphaned files to Trash...") {
                    let res = TrashManager.shared.moveToTrash(urls: targets.map(\.url), bundleName: "Orphaned")
                    if res.success {
                        let deletedIds = Set(targets.map(\.id))
                        self.state.orphans.removeAll { deletedIds.contains($0.id) }
                        self.state.selectedOrphanIds.removeAll()
                        self.clampCursor(for: .orphaned, count: self.state.filteredOrphans.count)
                        self.state.setStatus("Moved \(res.trashedCount) orphaned item(s) to Trash ✓")
                    } else {
                        self.state.setStatus(res.error ?? "Trash failed", isError: true)
                    }
                }
            }

        case .dev:
            switch state.devMode {
            case .caches:
                let targets = selectedOrFocusedDevPaths()
                guard !targets.isEmpty else { return }
                let totalBytes = targets.reduce(Int64(0)) { $0 + $1.size }
                await requestConfirm(message: "Move \(targets.count) Dev folder(s) (\(formatBytes(totalBytes))) to Trash? [y/n]") { [weak self] in
                    guard let self else { return }
                    await self.runBusy("Moving Dev folders to Trash...") {
                        let res = TrashManager.shared.moveToTrash(urls: targets.map { URL(fileURLWithPath: $0.path) }, bundleName: "DevCaches")
                        self.redrawIfNeeded()
                        self.state.selectedDevIds.removeAll()
                        self.state.setStatus(res.success ? "Moved \(res.trashedCount) Dev item(s) to Trash ✓" : (res.error ?? "Failed"), isError: !res.success)
                        await self.loadDev(force: true)
                    }
                }
            case .workspaces:
                let targets = selectedOrFocusedWorkspaces()
                guard !targets.isEmpty else { return }
                let totalBytes = targets.reduce(Int64(0)) { $0 + $1.size }
                await requestConfirm(message: "Move \(targets.count) orphaned workspace(s) (\(formatBytes(totalBytes))) to Trash? [y/n]") { [weak self] in
                    guard let self else { return }
                    await self.runBusy("Cleaning orphaned workspaces...") {
                        let res = TrashManager.shared.moveToTrash(urls: targets.map { URL(fileURLWithPath: $0.path) }, bundleName: "Workspaces")
                        self.state.selectedDevIds.removeAll()
                        self.state.setStatus(res.success ? "Cleaned \(res.trashedCount) workspace(s) ✓" : (res.error ?? "Failed"), isError: !res.success)
                        self.state.devWorkspaces = await DevScanner.scanOrphanedWorkspaces()
                    }
                }
            case .pip:
                let targets = selectedOrFocusedPip()
                guard !targets.isEmpty else {
                    let list = state.filteredDevPip
                    if list.indices.contains(state.currentCursor), list[state.currentCursor].isProtected {
                        let reason = list[state.currentCursor].protectionReason ?? "system"
                        state.setStatus("Blocked: bundled with \(reason) (read-only)", isError: true)
                    }
                    return
                }
                await requestConfirm(message: "Uninstall \(targets.count) pip package(s)? [y/n]") { [weak self] in
                    guard let self else { return }
                    await self.runBusy("Uninstalling \(targets.count) pip package(s)...") {
                        let res = await DevScanner.uninstallPipPackages(targets.map(\.name))
                        self.state.selectedDevIds.removeAll()
                        self.state.setStatus(res.success ? "Uninstalled \(targets.count) pip package(s) ✓" : res.output, isError: !res.success)
                        self.state.devPipPackages = await DevScanner.scanPipPackages()
                    }
                }
            }

        case .plugins:
            let targets = selectedOrFocusedPlugins()
            guard !targets.isEmpty else { return }
            let totalBytes = targets.reduce(Int64(0)) { $0 + $1.size }
            await requestConfirm(message: "Move \(targets.count) plugin(s) (\(formatBytes(totalBytes))) to Trash? [y/n]") { [weak self] in
                guard let self else { return }
                await self.runBusy("Moving plugins to Trash...") {
                    let res = TrashManager.shared.moveToTrash(urls: targets.map { URL(fileURLWithPath: $0.path) }, bundleName: "Plugins")
                    if res.success {
                        let ids = Set(targets.map(\.id))
                        self.state.plugins.removeAll { ids.contains($0.id) }
                        self.state.selectedPluginIds.removeAll()
                        self.clampCursor(for: .plugins, count: self.state.filteredPlugins.count)
                        self.state.setStatus("Moved \(res.trashedCount) plugin(s) to Trash ✓")
                    } else {
                        self.state.setStatus(res.error ?? "Failed", isError: true)
                    }
                }
            }

        case .pkgs:
            if let pkg = state.activePkgDetail {
                let files = Array(state.pkgBomSelectedPaths)
                await requestConfirm(message: "Move \(files.count) file(s) + PKG receipt '\(pkg.displayName)' to Trash? [y/n]") { [weak self] in
                    guard let self else { return }
                    await self.runBusy("Uninstalling PKG \(pkg.displayName)...") {
                        let res = await PKGManager.uninstallPackage(pkg, selectedFiles: files)
                        self.state.setStatus(res.success ? "Uninstalled \(pkg.displayName) (\(res.trashedCount) items to Trash) ✓" : (res.error ?? "Uninstall failed"), isError: !res.success)
                        if res.success {
                            self.state.pkgs.removeAll { $0.packageId == pkg.packageId }
                            self.exitDrillDown()
                        }
                    }
                }
            } else {
                let targets = selectedOrFocusedPkgs()
                guard !targets.isEmpty else {
                    state.setStatus("Blocked: [🔒 self] protected PKG", isError: true)
                    return
                }
                await runBusy("Preparing uninstall for \(targets.count) PKG(s)...") {
                    var pkgFiles: [(pkg: PKGInfo, existingFiles: [String])] = []
                    var totalFiles = 0
                    for pkg in targets {
                        let bom = await PKGManager.loadBOMFiles(for: pkg)
                        let existing = bom.filter { FileManager.default.fileExists(atPath: $0) && TrashManager.shared.isSafeToDelete($0) }
                        totalFiles += existing.count
                        pkgFiles.append((pkg, existing))
                    }
                    let names = targets.map(\.displayName).joined(separator: ", ")
                    let promptMsg = totalFiles > 0
                        ? "Move \(totalFiles) file(s) + PKG receipt(s) (\(names)) to Trash? [y/n]"
                        : "No files found on disk. Forget PKG receipt(s) (\(names)) to Trash? [y/n]"
                    await self.requestConfirm(message: promptMsg) { [weak controller = self] in
                        guard let self = controller else { return }
                        await self.runBusy("Uninstalling \(targets.count) PKG(s)...") {
                            var okCount = 0
                            var lastErr: String? = nil
                            for entry in pkgFiles {
                                let res = entry.existingFiles.isEmpty
                                    ? await PKGManager.forgetPackage(entry.pkg)
                                    : await PKGManager.uninstallPackage(entry.pkg, selectedFiles: entry.existingFiles)
                                if res.success {
                                    okCount += 1
                                    self.state.pkgs.removeAll { $0.packageId == entry.pkg.packageId }
                                } else {
                                    lastErr = res.error
                                }
                            }
                            self.state.selectedPkgIds.removeAll()
                            self.clampCursor(for: .pkgs, count: self.state.filteredPkgs.count)
                            if okCount > 0 {
                                self.state.setStatus("Uninstalled \(okCount)/\(targets.count) PKG(s) to Trash ✓")
                            } else {
                                self.state.setStatus(lastErr ?? "PKG uninstall failed", isError: true)
                            }
                        }
                    }
                }
            }

        case .services:
            let targets = selectedOrFocusedServices()
            guard !targets.isEmpty else { return }
            await requestConfirm(message: "Unload and move \(targets.count) service(s) to Trash? [y/n]") { [weak self] in
                guard let self else { return }
                await self.runBusy("Removing \(targets.count) service(s)...") {
                    var ok = 0
                    var lastErr: String? = nil
                    for svc in targets {
                        let res = await ServiceScanner.removeService(svc)
                        if res.success { ok += 1 } else { lastErr = res.message }
                    }
                    self.redrawIfNeeded()
                    self.state.selectedServiceIds.removeAll()
                    if let err = lastErr, ok == 0 {
                        self.state.setStatus(err, isError: true)
                    } else {
                        self.state.setStatus("Removed \(ok)/\(targets.count) service(s) ✓")
                    }
                    await self.loadServices(force: true)
                }
            }
        }
    }

    private func requestConfirm(message: String, isDanger: Bool = true, action: @escaping @MainActor () async -> Void) async {
        if isDanger || ConfigStore.shared.current.confirmBeforeDelete {
            state.pendingConfirm = PendingConfirmation(
                prompt: ConfirmPrompt(message: message, isDanger: isDanger),
                onConfirm: action
            )
        } else {
            await action()
        }
    }

    private func redrawIfNeeded() {
        if terminal.consumeFullRedraw() {
            renderer.invalidate()
            render(forceFull: true)
        }
    }

    private func runBusy(_ text: String, _ work: @escaping @MainActor () async -> Void) async {
        state.isBusy = true
        state.busyText = text
        render(forceFull: false)
        await work()
        state.isBusy = false
        state.busyText = ""
    }

    // MARK: - Target Resolution Helpers

    private func toggleSet(_ set: inout Set<String>, id: String) {
        if set.contains(id) { set.remove(id) } else { set.insert(id) }
    }

    private func selectedOrFocusedApps() -> [AppInfo] {
        let list = state.filteredApps
        let selected = list.filter { state.selectedAppIds.contains($0.id) && !$0.isRestricted }
        if !selected.isEmpty { return selected }
        if list.indices.contains(state.currentCursor), !list[state.currentCursor].isRestricted {
            return [list[state.currentCursor]]
        }
        return []
    }

    private func selectedOrFocusedBrewPackages() -> [BrewPackage] {
        let list = state.filteredBrewPackages
        let selected = list.filter { state.selectedBrewIds.contains($0.id) }
        if !selected.isEmpty { return selected }
        if list.indices.contains(state.currentCursor) { return [list[state.currentCursor]] }
        return []
    }

    private func selectedOrFocusedOrphans() -> [OrphanItem] {
        let list = state.filteredOrphans
        let selected = list.filter { state.selectedOrphanIds.contains($0.id) && !$0.isProtected }
        if !selected.isEmpty { return selected }
        if list.indices.contains(state.currentCursor), !list[state.currentCursor].isProtected {
            return [list[state.currentCursor]]
        }
        return []
    }

    private func selectedOrFocusedDevPaths() -> [DevPathItem] {
        let list = state.filteredDevPaths
        let selected = list.filter { state.selectedDevIds.contains($0.id) }
        if !selected.isEmpty { return selected }
        if list.indices.contains(state.currentCursor) { return [list[state.currentCursor]] }
        return []
    }

    private func selectedOrFocusedWorkspaces() -> [OrphanedWorkspaceItem] {
        let list = state.filteredDevWorkspaces
        let selected = list.filter { state.selectedDevIds.contains($0.id) }
        if !selected.isEmpty { return selected }
        if list.indices.contains(state.currentCursor) { return [list[state.currentCursor]] }
        return []
    }

    private func selectedOrFocusedPip() -> [PipPackageItem] {
        let list = state.filteredDevPip
        let selected = list.filter { state.selectedDevIds.contains($0.id) && !$0.isProtected }
        if !selected.isEmpty { return selected }
        if list.indices.contains(state.currentCursor), !list[state.currentCursor].isProtected {
            return [list[state.currentCursor]]
        }
        return []
    }

    private func selectedOrFocusedPlugins() -> [PluginItem] {
        let list = state.filteredPlugins
        let selected = list.filter { state.selectedPluginIds.contains($0.id) && !$0.isProtected }
        if !selected.isEmpty { return selected }
        if list.indices.contains(state.currentCursor), !list[state.currentCursor].isProtected {
            return [list[state.currentCursor]]
        }
        return []
    }

    private func selectedOrFocusedPkgs() -> [PKGInfo] {
        let list = state.filteredPkgs
        let selected = list.filter { state.selectedPkgIds.contains($0.id) && !$0.isProtected }
        if !selected.isEmpty { return selected }
        if list.indices.contains(state.currentCursor), !list[state.currentCursor].isProtected {
            return [list[state.currentCursor]]
        }
        return []
    }

    private func selectedOrFocusedServices() -> [LaunchServiceItem] {
        let list = state.filteredServices
        let selected = list.filter { state.selectedServiceIds.contains($0.id) && $0.canRemove }
        if !selected.isEmpty { return selected }
        if list.indices.contains(state.currentCursor), list[state.currentCursor].canRemove {
            return [list[state.currentCursor]]
        }
        return []
    }

    // MARK: - Rendering

    private func currentVisibleRowCount() -> Int {
        switch state.activeTab {
        case .apps:
            return state.activeAppDetail != nil ? state.filteredAppDetailFiles.count : state.filteredApps.count
        case .homebrew:
            switch state.brewSubTab {
            case .installed: return state.filteredBrewPackages.count
            case .catalog: return state.filteredBrewCatalog.count
            case .taps: return state.filteredBrewTaps.count
            case .maintenance: return AppStateModel.maintenanceActions.count
            }
        case .orphaned: return state.filteredOrphans.count
        case .dev:
            switch state.devMode {
            case .caches: return state.filteredDevPaths.count
            case .workspaces: return state.filteredDevWorkspaces.count
            case .pip: return state.filteredDevPip.count
            }
        case .plugins: return state.filteredPlugins.count
        case .pkgs:
            return state.activePkgDetail != nil ? state.filteredPkgBomFiles.count : state.filteredPkgs.count
        case .services: return state.filteredServices.count
        }
    }

    private func render(forceFull: Bool) {
        let size = terminal.currentSize()
        let buf = ScreenBuffer(width: size.width, height: size.height)

        TUIWidgets.drawTopBar(
            into: buf,
            tabs: MclTab.titles,
            activeIndex: state.activeTab.rawValue,
            fda: state.fdaStatus,
            version: MclMeta.version
        )

        let globalControls = "\"1-7\"/\"Tab\" Tabs | \"↑↓\" Move | \"Space\" Select | \"a\" All | \"/\" Filter | \"r\" Refresh | \"s\" Settings | \"q\" Quit"

        let listY = 6
        let listH = max(3, size.height - 8)
        let (leftInfo, rightInfo, rows, isLoading, loadingMsg, emptyMsg, contextualControls) = buildTabRenderData()

        // Row 2: Situational controls for active tab/mode (white text + dark ` | `)
        TUIWidgets.drawHintBar(into: buf, y: 2, hints: contextualControls, bg: .default)
        // Row 3: Divider
        buf.write(x: 0, y: 3, text: String(repeating: "─", count: size.width), style: CellStyle(fg: Theme.border))

        // Inline input overrides sub-header if searching brew / adding tap
        let filterDisplay: String
        let isFilterActive: Bool
        if state.activeInput == .filter {
            filterDisplay = state.inputDraft
            isFilterActive = true
        } else if state.activeInput == .brewSearch {
            filterDisplay = "brew search: \(state.inputDraft)"
            isFilterActive = true
        } else if state.activeInput == .brewAddTap {
            filterDisplay = "brew tap: \(state.inputDraft)"
            isFilterActive = true
        } else {
            filterDisplay = state.currentFilter
            isFilterActive = false
        }

        // Row 4: Sub-header / active view info / filter bar (normal white text)
        TUIWidgets.drawSubHeader(
            into: buf,
            y: 4,
            leftInfo: leftInfo,
            filterText: filterDisplay,
            isFiltering: isFilterActive,
            rightInfo: rightInfo
        )
        // Row 5: Divider before list
        buf.write(x: 0, y: 5, text: String(repeating: "─", count: size.width), style: CellStyle(fg: Theme.border))

        let clampedCursor = rows.isEmpty ? 0 : min(state.currentCursor, rows.count - 1)
        let adjustedScroll = TUIWidgets.adjustScroll(cursor: clampedCursor, scrollOffset: state.currentScroll, viewportHeight: listH, totalCount: rows.count)

        TUIWidgets.drawVirtualList(
            into: buf,
            y: listY,
            height: listH,
            rows: rows,
            cursor: clampedCursor,
            scrollOffset: adjustedScroll,
            emptyMessage: emptyMsg,
            isLoading: isLoading,
            loadingMessage: loadingMsg,
            tick: tick
        )

        // Overlay Brew detail modal if open
        if state.activeTab == .homebrew, let pkg = state.activeBrewDetail {
            drawBrewDetailModal(into: buf, pkg: pkg)
        }

        // Overlay Settings modal if open
        if state.showSettings {
            TUIWidgets.drawSettingsModal(
                into: buf,
                config: ConfigStore.shared.current,
                selectedRow: state.settingsCursor,
                configPath: ConfigStore.shared.configFileURL.path,
                addingFolder: state.activeInput == .settingsAddFolder,
                folderDraft: state.inputDraft
            )
        }

        TUIWidgets.drawBottomBar(
            into: buf,
            confirm: state.pendingConfirm?.prompt,
            statusMessage: state.statusMessage,
            statusIsError: state.statusIsError,
            isBusy: state.isBusy,
            busyText: state.busyText,
            globalHints: globalControls,
            tick: tick
        )

        renderer.flush(buf, to: terminal, forceFull: forceFull)
    }

    private func buildTabRenderData() -> (String, String, [ListRow], Bool, String, String, String) {
        let sensitivity = ConfigStore.shared.current.searchSensitivity.displayName

        switch state.activeTab {
        case .apps:
            if let app = state.activeAppDetail {
                let files = state.filteredAppDetailFiles
                let selSize = files.filter { state.appDetailSelectedIds.contains($0.id) }.reduce(Int64(0)) { $0 + $1.size }
                let rows = files.map { file in
                    ListRow(
                        id: file.id,
                        title: file.url.lastPathComponent,
                        subtitle: abbreviateHome(file.url.deletingLastPathComponent().path),
                        rightText: formatBytes(file.size),
                        badge: file.isProtected ? "[🔒 self]" : "[\(file.category.shortTag)]",
                        badgeColor: file.isProtected ? Theme.yellow : (file.category == .application ? Theme.accentBright : Theme.cyan),
                        isSelected: state.appDetailSelectedIds.contains(file.id),
                        isProtected: file.isProtected
                    )
                }
                return (
                    "← \(app.appName) (\(app.bundleIdentifier)) · \(sensitivity)",
                    "\(state.appDetailSelectedIds.count)/\(files.count) selected · \(formatBytes(selSize))",
                    rows,
                    state.appDetailLoading,
                    "Scanning files for \(app.appName)...",
                    "No related files found.",
                    "\"Esc\"/\"←\" Back | \"d\" Trash Selected"
                )
            } else {
                let list = state.filteredApps
                let totalSize = list.reduce(Int64(0)) { $0 + $1.bundleSize }
                let rows = list.map { app in
                    let badge: String
                    let badgeColor: ANSIColor
                    if app.isRestricted {
                        badge = "[🔒]"
                        badgeColor = Theme.yellow
                    } else if app.cask != nil {
                        badge = "[BREW]"
                        badgeColor = Theme.orange
                    } else if app.isAppStore {
                        badge = "[MAS]"
                        badgeColor = Theme.blue
                    } else {
                        badge = ""
                        badgeColor = Theme.muted
                    }
                    let ver = app.appVersion.isEmpty ? "" : "v\(app.appVersion) · "
                    return ListRow(
                        id: app.id,
                        title: app.appName,
                        subtitle: "\(ver)\(app.bundleIdentifier)",
                        rightText: formatBytes(app.bundleSize),
                        badge: badge,
                        badgeColor: badgeColor,
                        isSelected: state.selectedAppIds.contains(app.id),
                        isProtected: app.isRestricted,
                        isDrillable: true
                    )
                }
                return (
                    "\(list.count) apps · Mode: \(sensitivity)",
                    "Total: \(formatBytes(totalSize))",
                    rows,
                    state.appsLoading,
                    "Scanning installed applications...",
                    "No applications found in configured folders.",
                    "\"Enter\"/\"→\" Files | \"d\" Uninstall"
                )
            }

        case .homebrew:
            if !state.brewInstalled {
                return (
                    "Homebrew not detected",
                    "",
                    [],
                    false,
                    "",
                    "Homebrew is not installed (/opt/homebrew/bin/brew not found). Install from https://brew.sh",
                    "Homebrew not installed — install from https://brew.sh"
                )
            }
            let modeHeader = state.brewSubTab.title
            switch state.brewSubTab {
            case .installed:
                let list = state.filteredBrewPackages
                let rows = list.map { pkg in
                    let badge: String
                    let color: ANSIColor
                    if pkg.isSelfProtected {
                        badge = "[🔒 self]"
                        color = Theme.yellow
                    } else if pkg.isOutdated {
                        badge = "[OUTDATED]"
                        color = Theme.orange
                    } else if pkg.isPinned {
                        badge = "[PIN]"
                        color = Theme.yellow
                    } else {
                        badge = pkg.isCask ? "[CASK]" : "[FORM]"
                        color = pkg.isCask ? Theme.blue : Theme.cyan
                    }
                    let verText = pkg.isOutdated ? "\(pkg.installedVersion)→\(pkg.latestVersion)" : pkg.installedVersion
                    return ListRow(
                        id: pkg.id,
                        title: pkg.name,
                        subtitle: pkg.description,
                        rightText: verText,
                        badge: badge,
                        badgeColor: color,
                        isSelected: state.selectedBrewIds.contains(pkg.id),
                        isProtected: pkg.isSelfProtected,
                        isDrillable: true
                    )
                }
                return (
                    "\(modeHeader) · \(list.count) package(s)",
                    "\(state.brewMaintenance.installedFormulaCount)F / \(state.brewMaintenance.installedCaskCount)C · \(state.brewMaintenance.outdatedCount) outdated",
                    rows,
                    state.brewLoading,
                    "Loading Homebrew packages...",
                    "No Homebrew packages installed.",
                    "\"m\" Submode | \"i\" Search | \"Enter\" Details | \"u\" Upgrade | \"U\" Upgrade All | \"p\" Pin | \"d\" Uninstall"
                )
            case .catalog:
                let list = state.filteredBrewCatalog
                let rows = list.map { pkg in
                    ListRow(
                        id: pkg.id,
                        title: pkg.name,
                        subtitle: pkg.isInstalled ? "Already installed" : "Press Enter to install",
                        rightText: pkg.isInstalled ? "INSTALLED" : "INSTALL",
                        badge: pkg.isCask ? "[CASK]" : "[FORM]",
                        badgeColor: pkg.isInstalled ? Theme.accent : (pkg.isCask ? Theme.blue : Theme.cyan)
                    )
                }
                return (
                    "\(modeHeader) · \(list.count) result(s)",
                    state.brewCatalogQuery.isEmpty ? "Press \"i\" to search" : "Query: \(state.brewCatalogQuery)",
                    rows,
                    false,
                    "",
                    "Press \"i\" to search Homebrew formulae & casks and install.",
                    "\"m\" Submode | \"i\" New Search | \"Enter\" Install | \"Esc\" Back"
                )
            case .taps:
                let list = state.filteredBrewTaps
                let rows = list.map { tap in
                    ListRow(
                        id: tap.id,
                        title: tap.name,
                        subtitle: tap.isOfficial ? "Official Homebrew tap" : "Third-party tap",
                        rightText: tap.isSelfProtected ? "[🔒 self]" : "",
                        badge: tap.isOfficial ? "[CORE]" : "[CUSTOM]",
                        badgeColor: tap.isOfficial ? Theme.accent : Theme.cyan,
                        isProtected: tap.isSelfProtected
                    )
                }
                return (
                    "\(modeHeader) · \(list.count) tap(s)",
                    "\(list.count) tap(s)",
                    rows,
                    state.brewLoading,
                    "Loading taps...",
                    "No Homebrew taps found.",
                    "\"m\" Submode | \"i\" Add Tap | \"d\" Remove Tap"
                )
            case .maintenance:
                let st = state.brewMaintenance
                let rows = AppStateModel.maintenanceActions.map { act in
                    let right: String
                    switch act.id {
                    case "cleanup": right = "Cache: \(formatBytes(st.cacheSize))"
                    case "upgrade_all": right = "\(st.outdatedCount) outdated"
                    case "toggle_analytics": right = st.analyticsEnabled ? "ON" : "OFF"
                    default: right = "RUN"
                    }
                    return ListRow(
                        id: act.id,
                        title: act.title,
                        subtitle: act.subtitle,
                        rightText: right,
                        badge: "[BREW]",
                        badgeColor: Theme.accent,
                        isDrillable: true
                    )
                }
                return (
                    modeHeader,
                    st.brewVersion,
                    rows,
                    state.brewLoading,
                    "Checking Homebrew status...",
                    "",
                    "\"m\" Submode | \"Enter\" Run Action"
                )
            }

        case .orphaned:
            let list = state.filteredOrphans
            let totalSize = list.reduce(Int64(0)) { $0 + $1.size }
            let rows = list.map { item in
                ListRow(
                    id: item.id,
                    title: item.name,
                    subtitle: abbreviateHome(item.url.deletingLastPathComponent().path),
                    rightText: formatBytes(item.size),
                    badge: item.isProtected ? "[🔒 self]" : "[\(item.category.shortTag)]",
                    badgeColor: item.isProtected ? Theme.yellow : Theme.orange,
                    isSelected: state.selectedOrphanIds.contains(item.id),
                    isProtected: item.isProtected
                )
            }
            return (
                "\(list.count) orphaned item(s) · Mode: \(sensitivity)",
                "Reclaimable: \(formatBytes(totalSize))",
                rows,
                state.orphansLoading,
                "Scanning Library folders for orphaned leftovers...",
                "No orphaned leftover files found ✓",
                "\"d\" Trash Selected"
            )

        case .dev:
            let modeHeader = "\(state.devMode.title) · Sensitivity: \(sensitivity)"
            switch state.devMode {
            case .caches:
                let list = state.filteredDevPaths
                let totalSize = list.reduce(Int64(0)) { $0 + $1.size }
                let rows = list.map { item in
                    let badge = item.category == .cache ? "[CACHE]" : "[\(item.badgeLabel ?? "DATA")]"
                    let color = item.category == .cache ? Theme.accent : Theme.yellow
                    return ListRow(
                        id: item.id,
                        title: "\(item.environmentName) — \(abbreviateHome(item.path))",
                        subtitle: item.isEmpty ? "Empty folder" : "",
                        rightText: formatBytes(item.size),
                        badge: badge,
                        badgeColor: color,
                        isSelected: state.selectedDevIds.contains(item.id)
                    )
                }
                return (
                    modeHeader,
                    "\(list.count) paths · \(formatBytes(totalSize))",
                    rows,
                    state.devLoading,
                    "Scanning developer caches & toolchains...",
                    "No developer cache folders found.",
                    "\"m\" Submode | \"c\" Clear Contents | \"d\" Trash Folder"
                )
            case .workspaces:
                let list = state.filteredDevWorkspaces
                let totalSize = list.reduce(Int64(0)) { $0 + $1.size }
                let rows = list.map { ws in
                    ListRow(
                        id: ws.id,
                        title: "[\(ws.ideName)] \(ws.missingFolderPath)",
                        subtitle: ws.name,
                        rightText: formatBytes(ws.size),
                        badge: "[ORPHAN]",
                        badgeColor: Theme.orange,
                        isSelected: state.selectedDevIds.contains(ws.id)
                    )
                }
                return (
                    modeHeader,
                    "\(list.count) orphaned · \(formatBytes(totalSize))",
                    rows,
                    state.devLoading,
                    "Scanning VS Code & Cursor workspaceStorage...",
                    "No orphaned IDE workspaces found ✓",
                    "\"m\" Submode | \"d\" Trash Selected"
                )
            case .pip:
                let list = state.filteredDevPip
                let rows = list.map { pkg in
                    let badge = pkg.isProtected ? "[🔒 \(pkg.protectionReason ?? "SYS")]" : "[PIP]"
                    let badgeColor = pkg.isProtected ? Theme.yellow : Theme.blue
                    let subtitle: String
                    if pkg.isProtected {
                        subtitle = "Bundled with \(pkg.protectionReason ?? "system") (read-only)"
                    } else if !pkg.location.isEmpty {
                        subtitle = abbreviateHome(pkg.location)
                    } else {
                        subtitle = "Python pip package"
                    }
                    return ListRow(
                        id: pkg.id,
                        title: pkg.name,
                        subtitle: subtitle,
                        rightText: "v\(pkg.version)",
                        badge: badge,
                        badgeColor: badgeColor,
                        isSelected: state.selectedDevIds.contains(pkg.id),
                        isProtected: pkg.isProtected
                    )
                }
                return (
                    modeHeader,
                    "\(list.count) pip packages",
                    rows,
                    state.devLoading,
                    "Querying pip3 packages...",
                    "No pip packages found (or pip3 not installed).",
                    "\"m\" Submode | \"d\" Uninstall Selected"
                )
            }

        case .plugins:
            let list = state.filteredPlugins
            let totalSize = list.reduce(Int64(0)) { $0 + $1.size }
            let rows = list.map { item in
                ListRow(
                    id: item.id,
                    title: item.name,
                    subtitle: abbreviateHome(item.path),
                    rightText: formatBytes(item.size),
                    badge: item.isProtected ? "[🔒 self]" : "[\(item.category)]",
                    badgeColor: item.isProtected ? Theme.yellow : Theme.cyan,
                    isSelected: state.selectedPluginIds.contains(item.id),
                    isProtected: item.isProtected
                )
            }
            return (
                "\(list.count) plugin(s)",
                "Total: \(formatBytes(totalSize))",
                rows,
                state.pluginsLoading,
                "Scanning macOS plugins (Audio, QuickLook, Fonts, PrefPanes...)...",
                "No third-party plugins found.",
                "\"d\" Trash Selected"
            )

        case .pkgs:
            if let pkg = state.activePkgDetail {
                let files = state.filteredPkgBomFiles
                let rows = files.map { path in
                    let safe = TrashManager.shared.isSafeToDelete(path)
                    return ListRow(
                        id: path,
                        title: URL(fileURLWithPath: path).lastPathComponent,
                        subtitle: abbreviateHome(path),
                        rightText: "",
                        badge: safe ? "[BOM]" : "[🔒]",
                        badgeColor: safe ? Theme.cyan : Theme.yellow,
                        isSelected: state.pkgBomSelectedPaths.contains(path),
                        isProtected: !safe
                    )
                }
                return (
                    "← PKG BOM: \(pkg.displayName) (\(pkg.packageId))",
                    "\(state.pkgBomSelectedPaths.count)/\(files.count) existing files",
                    rows,
                    state.pkgBomLoading,
                    "Reading BOM files for \(pkg.displayName)...",
                    "No existing files on disk (press Esc, then 'f' to forget receipt).",
                    "\"Esc\"/\"←\" Back | \"d\" Uninstall Files+Receipt"
                )
            } else {
                let list = state.filteredPkgs
                let rows = list.map { pkg in
                    let ver = pkg.version.isEmpty ? "" : "v\(pkg.version) · "
                    let dateStr = pkg.installDate.map { formatRelativeDate($0) + " · " } ?? ""
                    let right = pkg.totalSizeFromBOM > 0 ? formatBytes(pkg.totalSizeFromBOM) : "\(pkg.totalFilesInBOM) files"
                    return ListRow(
                        id: pkg.id,
                        title: pkg.displayName,
                        subtitle: "\(ver)\(dateStr)\(pkg.packageId)",
                        rightText: right,
                        badge: pkg.isProtected ? "[🔒 self]" : "[PKG]",
                        badgeColor: pkg.isProtected ? Theme.yellow : Theme.blue,
                        isSelected: state.selectedPkgIds.contains(pkg.id),
                        isProtected: pkg.isProtected,
                        isDrillable: true
                    )
                }
                return (
                    "\(list.count) installed PKG receipt(s)",
                    "",
                    rows,
                    state.pkgsLoading,
                    "Loading macOS package receipts...",
                    "No third-party PKG receipts found.",
                    "\"Enter\"/\"→\" BOM | \"f\" Forget | \"d\" Uninstall"
                )
            }

        case .services:
            let list = state.filteredServices
            let rows = list.map { svc in
                let badge: String
                let color: ANSIColor
                if svc.isSelfProtected {
                    badge = "[🔒 self]"
                    color = Theme.yellow
                } else if svc.isInsideAppBundle {
                    badge = "[APP-EMB]"
                    color = Theme.orange
                } else {
                    badge = "[\(svc.type.rawValue.uppercased())]"
                    color = svc.type == .daemon ? Theme.red : Theme.cyan
                }
                return ListRow(
                    id: svc.id,
                    title: svc.label,
                    subtitle: abbreviateHome(svc.path),
                    rightText: svc.statusSummary,
                    badge: badge,
                    badgeColor: color,
                    isSelected: state.selectedServiceIds.contains(svc.id),
                    isProtected: !svc.canRemove
                )
            }
            return (
                "\(state.serviceFilter.rawValue) · \(list.count) service(s)",
                "User & Global LaunchServices",
                rows,
                state.servicesLoading,
                "Scanning LaunchAgents, LaunchDaemons & XPC services...",
                "No third-party services match this filter.",
                "\"f\" Filter | \"l\" Load/Unload | \"d\" Remove & Trash"
            )
        }
    }

    private func drawBrewDetailModal(into buf: ScreenBuffer, pkg: BrewPackage) {
        let boxW = min(buf.width - 6, 76)
        let boxH = min(buf.height - 6, 16)
        guard boxW >= 40, boxH >= 10 else { return }
        let x = (buf.width - boxW) / 2
        let y = (buf.height - boxH) / 2
        let bg = Theme.surfaceBg

        buf.drawBox(
            x: x, y: y, w: boxW, h: boxH,
            title: "\(pkg.name) (\(pkg.isCask ? "Cask" : "Formula"))",
            style: CellStyle(fg: Theme.cyan, bg: bg),
            bgStyle: CellStyle(fg: Theme.white, bg: bg)
        )

        var row = y + 2
        func line(_ k: String, _ v: String, color: ANSIColor = Theme.white) {
            guard row < y + boxH - 2, !v.isEmpty else { return }
            let kw = buf.write(x: x + 2, y: row, text: "\(k): ", style: CellStyle(fg: Theme.muted, bg: bg, bold: true))
            buf.write(x: x + 2 + kw, y: row, text: v, style: CellStyle(fg: color, bg: bg), maxWidth: boxW - 4 - kw)
            row += 1
        }

        line("Version", pkg.isOutdated ? "\(pkg.installedVersion) → \(pkg.latestVersion) (outdated)" : pkg.installedVersion, color: pkg.isOutdated ? Theme.orange : Theme.accentBright)
        line("Tap", pkg.tap)
        line("Homepage", pkg.homepage, color: Theme.blue)
        line("Description", pkg.description)
        if !pkg.dependencies.isEmpty {
            line("Dependencies", pkg.dependencies.joined(separator: ", "), color: Theme.cyan)
        }
        if pkg.isSelfProtected {
            line("Protection", "[🔒 self] Cannot be uninstalled from maCLIner", color: Theme.yellow)
        }
        if let caveats = pkg.caveats, !caveats.isEmpty {
            line("Caveats", caveats.replacingOccurrences(of: "\n", with: " "), color: Theme.yellow)
        }

        buf.write(x: x + 2, y: y + boxH - 2, text: "\"Esc\" / \"←\" Close", style: CellStyle(fg: Theme.white, bg: bg), maxWidth: boxW - 4)
    }
}
