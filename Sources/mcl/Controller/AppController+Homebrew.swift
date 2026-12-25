import Foundation
import MclCore
import MclTUI

extension AppController {
    func startHomebrewLoad(force: Bool) {
        if state.brewLoading && !force { return }
        state.brewInstalled = HomebrewService.isInstalled
        guard state.brewInstalled else { state.brewLoaded = true; return }
        state.brewLoading = true
        if force { state.brewMaintenanceLoaded = false }
        scans.run(.homebrew) { [weak self] isCurrent in
            if force { await SystemInventoryCache.shared.invalidateUserInventory() }
            async let pkgsRes = HomebrewService.loadInstalledPackagesDetailed()
            async let taps = HomebrewService.listTaps()
            let (loadedPkgsRes, loadedTaps) = await (pkgsRes, taps)
            guard let self, isCurrent() else { return }
            if let err = loadedPkgsRes.error {
                self.state.setStatus("Homebrew error: \(err)", isError: true)
            } else {
                self.state.brewPackages = loadedPkgsRes.packages
            }
            self.state.brewTaps = loadedTaps
            let fallbackEnv = self.state.brewMaintenanceEnv
                ?? HomebrewService.BrewEnvironmentInfo(brewVersion: "…", cacheSize: 0, analyticsEnabled: false)
            self.state.brewMaintenance = HomebrewService.makeMaintenanceStatus(env: fallbackEnv, installed: self.state.brewPackages)
            self.state.brewLoaded = true
            self.state.brewLoading = false
            self.clampCursor(for: .homebrew, count: self.currentVisibleRowCount())
            if self.state.brewSubTab == .maintenance && (!self.state.brewMaintenanceLoaded || force) {
                self.startHomebrewMaintenanceLoad(force: force)
            }
        }
    }

    func startHomebrewMaintenanceLoad(force: Bool) {
        guard state.brewInstalled else { return }
        if !force && (state.brewMaintenanceLoaded || state.brewMaintenanceLoading) { return }
        state.brewMaintenanceLoading = true
        scans.run(.homebrewMaintenance) { [weak self] isCurrent in
            let loadedEnv = await HomebrewService.fetchMaintenanceEnvironment()
            guard let self, isCurrent() else { return }
            self.state.brewMaintenanceEnv = loadedEnv
            self.state.brewMaintenance = HomebrewService.makeMaintenanceStatus(env: loadedEnv, installed: self.state.brewPackages)
            self.state.brewMaintenanceLoaded = true
            self.state.brewMaintenanceLoading = false
        }
    }

    func loadHomebrew(force: Bool) async {
        startHomebrewLoad(force: force)
        await scans.wait(.homebrew)
    }

    func runBrewCatalogSearch(query: String) {
        runBusy("Searching Homebrew for '\(query)'...") {
            let installedIds = Set(self.state.brewPackages.map(\.id))
            let results = await HomebrewService.searchCatalog(query: query, installedNames: installedIds)
            guard !Task.isCancelled && !self.terminal.shouldTerminate() else { return }
            self.state.brewCatalogResults = results
            self.state.setStatus("Found \(results.count) Homebrew result(s) for '\(query)'")
        }
    }

    func handleHomebrewKey(_ key: KeyEvent) {
        guard state.brewInstalled else { return }
        switch key {
        case .char("m"):
            state.resetFilter()
            state.brewSubTab = state.brewSubTab.nextMainMode()
            state.cursors[.homebrew] = 0
            state.scrolls[.homebrew] = 0
            state.selectedBrewIds.removeAll()
            if state.brewSubTab == .maintenance { startHomebrewMaintenanceLoad(force: false) }
        case .char("M"):
            state.resetFilter()
            state.brewSubTab = state.brewSubTab.prevMainMode()
            state.cursors[.homebrew] = 0
            state.scrolls[.homebrew] = 0
            state.selectedBrewIds.removeAll()
            if state.brewSubTab == .maintenance { startHomebrewMaintenanceLoad(force: false) }
        case .char("i"), .char("I"):
            state.resetFilter()
            if state.brewSubTab == .taps {
                state.activeInput = .brewAddTap
                state.inputDraft = ""
            } else {
                state.activeInput = .brewSearch
                state.inputDraft = state.brewCatalogQuery
            }
        case .char("u"):
            if state.brewSubTab == .installed {
                let list = state.brewPackages
                guard let idx = state.resolvedSourceIndex(forScreenRow: state.currentCursor),
                      list.indices.contains(idx) else { return }
                let pkg = list[idx]
                runBusy("Upgrading \(sanitizeDisplayName(pkg.name))... (this may take a while)") {
                    let res = await HomebrewService.upgrade(package: pkg)
                    self.redrawIfNeeded()
                    self.state.setStatus(res.message, isError: !res.success)
                    if res.success {
                        await SystemInventoryCache.shared.invalidateUserInventory()
                        if pkg.isCask {
                            self.state.appsLoaded = false
                            self.state.orphansLoaded = false
                        }
                    }
                    guard !Task.isCancelled && !self.terminal.shouldTerminate() else { return }
                    await self.loadHomebrew(force: true)
                }
            }
        case .char("U"):
            runBusy("Upgrading all Homebrew packages... (this may take a while)") {
                let res = await HomebrewService.upgradeAll()
                self.redrawIfNeeded()
                self.state.setStatus(res.message, isError: !res.success)
                if res.success {
                    await SystemInventoryCache.shared.invalidateUserInventory()
                    self.state.appsLoaded = false
                    self.state.orphansLoaded = false
                }
                guard !Task.isCancelled && !self.terminal.shouldTerminate() else { return }
                await self.loadHomebrew(force: true)
            }
        case .char("p"), .char("P"):
            if state.brewSubTab == .installed {
                let list = state.brewPackages
                guard let idx = state.resolvedSourceIndex(forScreenRow: state.currentCursor),
                      list.indices.contains(idx) else { return }
                let pkg = list[idx]
                runBusy("\(pkg.isPinned ? "Unpinning" : "Pinning") \(sanitizeDisplayName(pkg.name))...") {
                    let res = await HomebrewService.togglePin(package: pkg)
                    self.state.setStatus(res.message, isError: !res.success)
                    guard !Task.isCancelled && !self.terminal.shouldTerminate() else { return }
                    await self.loadHomebrew(force: true)
                }
            }
        default:
            break
        }
    }

    func toggleHomebrewSelectionAtCursor() {
        guard state.brewInstalled else { return }
        let cur = state.currentCursor
        if state.brewSubTab == .installed {
            let list = state.brewPackages
            guard let idx = state.resolvedSourceIndex(forScreenRow: cur),
                  list.indices.contains(idx) else { return }
            let pkg = list[idx]
            if pkg.isSelfProtected { state.setStatus("Blocked: [🔒 self] protected package", isError: true); return }
            toggleSet(&state.selectedBrewIds, id: pkg.id)
        }
    }

    func toggleHomebrewSelectAll() {
        guard state.brewInstalled else { return }
        if state.brewSubTab == .installed {
            let visible = state.filteredIndices.map { state.brewPackages[$0] }
            let safeIds = Set(visible.filter { !$0.isSelfProtected }.map(\.id))
            if !safeIds.isEmpty && safeIds.isSubset(of: state.selectedBrewIds) {
                state.selectedBrewIds.subtract(safeIds)
            } else {
                state.selectedBrewIds.formUnion(safeIds)
            }
        }
    }

    func handleHomebrewEnter() {
        guard state.brewInstalled else { return }
        let cur = state.currentCursor
        switch state.brewSubTab {
        case .installed:
            let list = state.brewPackages
            guard let idx = state.resolvedSourceIndex(forScreenRow: cur),
                  list.indices.contains(idx) else { return }
            state.activeBrewDetail = list[idx]
        case .catalog:
            let list = state.brewCatalogResults
            guard list.indices.contains(cur) else { return }
            let pkg = list[cur]
            guard !pkg.isInstalled else {
                state.setStatus("\(pkg.name) is already installed")
                return
            }
            requestConfirm(message: "Install Homebrew \(pkg.isCask ? "cask" : "formula") '\(pkg.name)'? [y/n]", isDanger: false) { [weak self] in
                guard let self else { return }
                self.runBusy("Installing \(pkg.name)... (this may take a while)") {
                    let res = await HomebrewService.install(package: pkg)
                    self.redrawIfNeeded()
                    self.state.setStatus(res.message, isError: !res.success)
                    if res.success {
                        await SystemInventoryCache.shared.invalidateUserInventory()
                        if pkg.isCask {
                            self.state.appsLoaded = false
                            self.state.orphansLoaded = false
                        }
                        guard !Task.isCancelled && !self.terminal.shouldTerminate() else { return }
                        await self.loadHomebrew(force: true)
                        let installedIds = Set(self.state.brewPackages.map(\.id))
                        self.state.brewCatalogResults = self.state.brewCatalogResults.map { item in
                            BrewPackage(
                                name: item.name,
                                displayName: item.displayName,
                                description: item.description,
                                homepage: item.homepage,
                                installedVersion: item.installedVersion,
                                latestVersion: item.latestVersion,
                                isCask: item.isCask,
                                isOutdated: item.isOutdated,
                                isPinned: item.isPinned,
                                tap: item.tap,
                                dependencies: item.dependencies,
                                caveats: item.caveats,
                                isInstalled: installedIds.contains(item.id)
                            )
                        }
                    }
                }
            }
        case .taps:
            break
        case .maintenance:
            let actions = AppStateModel.maintenanceActions
            guard actions.indices.contains(cur) else { return }
            let action = actions[cur]
            if action.id == "upgrade_all" {
                runBusy("Running brew upgrade... (this may take a while)") {
                    let res = await HomebrewService.upgradeAll()
                    self.redrawIfNeeded()
                    self.state.setStatus(res.message, isError: !res.success)
                    if res.success {
                        await SystemInventoryCache.shared.invalidateUserInventory()
                        self.state.appsLoaded = false
                        self.state.orphansLoaded = false
                    }
                    guard !Task.isCancelled && !self.terminal.shouldTerminate() else { return }
                    await self.loadHomebrew(force: true)
                }
            } else if action.id == "toggle_analytics" {
                let target = state.brewMaintenance.analyticsEnabled ? "analytics_off" : "analytics_on"
                runBusy("Updating Homebrew analytics...") {
                    let res = await HomebrewService.runMaintenanceAction(target)
                    self.state.setStatus(res.message, isError: !res.success)
                    guard !Task.isCancelled && !self.terminal.shouldTerminate() else { return }
                    await self.loadHomebrew(force: true)
                }
            } else if action.id == "cleanup" {
                requestConfirm(message: "Run 'brew cleanup --prune=all' to remove cached downloads (\(formatBytes(state.brewMaintenance.cacheSize)))? [y/n]") { [weak self] in
                    guard let self else { return }
                    self.runBusy("Running \(action.title)... (this may take a while)") {
                        let res = await HomebrewService.runMaintenanceAction("cleanup")
                        self.state.setStatus(res.message, isError: !res.success)
                        guard !Task.isCancelled && !self.terminal.shouldTerminate() else { return }
                        await self.loadHomebrew(force: true)
                    }
                }
            } else if action.id == "autoremove" {
                requestConfirm(message: "Run 'brew autoremove' to uninstall unused dependencies? [y/n]") { [weak self] in
                    guard let self else { return }
                    self.runBusy("Running \(action.title)... (this may take a while)") {
                        let res = await HomebrewService.runMaintenanceAction("autoremove")
                        self.state.setStatus(res.message, isError: !res.success)
                        guard !Task.isCancelled && !self.terminal.shouldTerminate() else { return }
                        await self.loadHomebrew(force: true)
                    }
                }
            } else {
                runBusy("Running \(action.title)... (this may take a while)") {
                    let res = await HomebrewService.runMaintenanceAction(action.id)
                    self.state.setStatus(res.message, isError: !res.success)
                    guard !Task.isCancelled && !self.terminal.shouldTerminate() else { return }
                    await self.loadHomebrew(force: true)
                }
            }
        }
    }

    func handleHomebrewDeleteAction() {
        guard state.brewInstalled else { return }
        if state.brewSubTab == .installed {
            let targets = selectedOrFocusedBrewPackages()
            guard !targets.isEmpty else { return }
            if targets.allSatisfy(\.isSelfProtected) {
                state.setStatus("Blocked: cannot uninstall [🔒 self]", isError: true)
                return
            }
            let safe = targets.filter { !$0.isSelfProtected }
            requestConfirm(message: "Uninstall \(safe.count) Homebrew package(s)? [y/n]") { [weak self] in
                guard let self else { return }
                self.runBusy("Uninstalling \(safe.count) Homebrew package(s)... (this may take a while)") {
                    let res = await HomebrewService.uninstall(packages: safe)
                    self.redrawIfNeeded()
                    self.state.selectedBrewIds.removeAll()
                    self.state.setStatus(res.message, isError: !res.success)
                    if res.success {
                        await SystemInventoryCache.shared.invalidateUserInventory()
                        if safe.contains(where: \.isCask) {
                            self.state.appsLoaded = false
                            self.state.orphansLoaded = false
                        }
                    }
                    guard !Task.isCancelled && !self.terminal.shouldTerminate() else { return }
                    await self.loadHomebrew(force: true)
                }
            }
        } else if state.brewSubTab == .taps {
            let list = state.brewTaps
            guard list.indices.contains(state.currentCursor) else { return }
            let tap = list[state.currentCursor]
            guard !tap.isSelfProtected else { state.setStatus("Protected tap [🔒 self]", isError: true); return }
            requestConfirm(message: "Remove Homebrew tap '\(tap.name)'? [y/n]") { [weak self] in
                guard let self else { return }
                self.runBusy("Removing tap \(tap.name)... (this may take a while)") {
                    let res = await HomebrewService.removeTap(tap)
                    self.state.setStatus(res.message, isError: !res.success)
                    guard !Task.isCancelled && !self.terminal.shouldTerminate() else { return }
                    if res.success {
                        self.state.brewTaps = await HomebrewService.listTaps()
                        self.clampCursor(for: .homebrew, count: self.currentVisibleRowCount())
                    }
                }
            }
        }
    }

    private func selectedOrFocusedBrewPackages() -> [BrewPackage] {
        let list = state.brewPackages
        let selected = list.filter { state.selectedBrewIds.contains($0.id) }
        if !selected.isEmpty { return selected }
        if let idx = state.resolvedSourceIndex(forScreenRow: state.currentCursor),
           list.indices.contains(idx) {
            return [list[idx]]
        }
        return []
    }

    func buildHomebrewRenderData(visibleRange: Range<Int>) -> TabRenderData {
        if !state.brewInstalled {
            return TabRenderData(
                leftInfo: "Homebrew not detected",
                rightInfo: "",
                rows: [],
                isLoading: false,
                loadingMsg: "",
                emptyMsg: "Homebrew is not installed (/opt/homebrew/bin/brew not found). Install from https://brew.sh",
                contextTitle: "Homebrew",
                contextualHints: [
                    ControlHint("—", "Homebrew not installed — install from https://brew.sh")
                ]
            )
        }
        let modeHeader = state.brewSubTab.title
        switch state.brewSubTab {
        case .installed:
            let indices = state.filteredIndices
            let rows = sliceForViewport(indices, range: visibleRange).map { idx -> ListRow in
                let pkg = state.brewPackages[idx]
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
                    title: sanitizeDisplayName(pkg.name),
                    subtitle: sanitizeDisplayName(pkg.description),
                    rightText: sanitizeDisplayName(verText),
                    badge: badge,
                    badgeColor: color,
                    isSelected: state.selectedBrewIds.contains(pkg.id),
                    isProtected: pkg.isSelfProtected,
                    isDrillable: true
                )
            }
            let countLabel = state.filterQuery.isEmpty ? "\(indices.count) package(s)" : "\(indices.count)/\(state.brewPackages.count) package(s)"
            return TabRenderData(
                leftInfo: countLabel,
                rightInfo: "\(state.brewMaintenance.installedFormulaCount)F / \(state.brewMaintenance.installedCaskCount)C · \(state.brewMaintenance.outdatedCount) outdated",
                rows: rows,
                isLoading: state.brewLoading,
                loadingMsg: "Loading Homebrew packages...",
                emptyMsg: !state.filterQuery.isEmpty ? "Nothing matches filter" : "No Homebrew packages installed.",
                contextTitle: "Homebrew · \(modeHeader)",
                contextualHints: [
                    ControlHint("/", "Filter installed packages"),
                    ControlHint("m / Shift+M", "Switch submode"),
                    ControlHint("i", "Search & install from catalog"),
                    ControlHint("Enter / →", "View package details"),
                    ControlHint("u / U", "Upgrade package / Upgrade all"),
                    ControlHint("p", "Pin / unpin formula"),
                    ControlHint("d", "Uninstall selected package(s)")
                ]
            )
        case .catalog:
            let list = state.brewCatalogResults
            let rows = sliceForViewport(list, range: visibleRange).map { pkg in
                ListRow(
                    id: pkg.id,
                    title: pkg.name,
                    subtitle: pkg.isInstalled ? "Already installed" : "Press Enter to install",
                    rightText: pkg.isInstalled ? "INSTALLED" : "INSTALL",
                    badge: pkg.isCask ? "[CASK]" : "[FORM]",
                    badgeColor: pkg.isInstalled ? Theme.accent : (pkg.isCask ? Theme.blue : Theme.cyan)
                )
            }
            return TabRenderData(
                leftInfo: "\(list.count) result(s)",
                rightInfo: state.brewCatalogQuery.isEmpty ? "Press \"i\" to search" : "Query: \(state.brewCatalogQuery)",
                rows: rows,
                isLoading: false,
                loadingMsg: "",
                emptyMsg: "Press \"i\" to search Homebrew formulae & casks and install.",
                contextTitle: "Homebrew · \(modeHeader)",
                contextualHints: [
                    ControlHint("m / Shift+M", "Switch submode"),
                    ControlHint("i", "New catalog search"),
                    ControlHint("Enter / →", "Install focused package"),
                    ControlHint("Esc / ←", "Back to Installed")
                ]
            )
        case .taps:
            let list = state.brewTaps
            let rows = sliceForViewport(list, range: visibleRange).map { tap in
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
            return TabRenderData(
                leftInfo: "\(list.count) tap(s)",
                rightInfo: "",
                rows: rows,
                isLoading: state.brewLoading,
                loadingMsg: "Loading taps...",
                emptyMsg: "No Homebrew taps found.",
                contextTitle: "Homebrew · \(modeHeader)",
                contextualHints: [
                    ControlHint("m / Shift+M", "Switch submode"),
                    ControlHint("i", "Add tap"),
                    ControlHint("d", "Remove focused tap")
                ]
            )
        case .maintenance:
            let st = state.brewMaintenance
            let rows = sliceForViewport(AppStateModel.maintenanceActions, range: visibleRange).map { act in
                let right: String
                switch act.id {
                case "cleanup": right = state.brewMaintenanceLoaded ? "Cache: \(formatBytes(st.cacheSize))" : "Cache: …"
                case "upgrade_all": right = "\(st.outdatedCount) outdated"
                case "toggle_analytics": right = state.brewMaintenanceLoaded ? (st.analyticsEnabled ? "ON" : "OFF") : "…"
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
            return TabRenderData(
                leftInfo: "Homebrew Maintenance",
                rightInfo: state.brewMaintenanceLoaded ? st.brewVersion : "Loading…",
                rows: rows,
                isLoading: state.brewLoading || state.brewMaintenanceLoading,
                loadingMsg: "Checking Homebrew status...",
                emptyMsg: "",
                contextTitle: "Homebrew · \(modeHeader)",
                contextualHints: [
                    ControlHint("m / Shift+M", "Switch submode"),
                    ControlHint("Enter / →", "Run selected maintenance action")
                ]
            )
        }
    }
}
