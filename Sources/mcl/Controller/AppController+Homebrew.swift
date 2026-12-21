import Foundation
import MclCore
import MclTUI

extension AppController {
    func loadHomebrew(force: Bool) async {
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

    func runBrewCatalogSearch(query: String) async {
        await runBusy("Searching Homebrew for '\(query)'...") {
            let installedIds = Set(self.state.brewPackages.map(\.id))
            let results = await HomebrewService.searchCatalog(query: query, installedNames: installedIds)
            self.state.brewCatalogResults = results
            self.state.setStatus("Found \(results.count) Homebrew result(s) for '\(query)'")
        }
    }

    func handleHomebrewKey(_ key: KeyEvent) async {
        switch key {
        case .char("m"):
            state.resetFilter()
            state.brewSubTab = state.brewSubTab.nextMainMode()
            state.cursors[.homebrew] = 0
            state.scrolls[.homebrew] = 0
            state.selectedBrewIds.removeAll()
        case .char("M"):
            state.resetFilter()
            state.brewSubTab = state.brewSubTab.prevMainMode()
            state.cursors[.homebrew] = 0
            state.scrolls[.homebrew] = 0
            state.selectedBrewIds.removeAll()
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
                await runBusy("Upgrading \(sanitizeDisplayName(pkg.name))...") {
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
                let list = state.brewPackages
                guard let idx = state.resolvedSourceIndex(forScreenRow: state.currentCursor),
                      list.indices.contains(idx) else { return }
                let pkg = list[idx]
                await runBusy("\(pkg.isPinned ? "Unpinning" : "Pinning") \(sanitizeDisplayName(pkg.name))...") {
                    let res = await HomebrewService.togglePin(package: pkg)
                    self.state.setStatus(res.message, isError: !res.success)
                    await self.loadHomebrew(force: true)
                }
            }
        default:
            break
        }
    }

    func toggleHomebrewSelectionAtCursor() {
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

    func handleHomebrewEnter() async {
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
                requestConfirm(message: "Run 'brew cleanup --prune=all' to remove cached downloads (\(formatBytes(state.brewMaintenance.cacheSize)))? [y/n]") { [weak self] in
                    guard let self else { return }
                    await self.runBusy("Running \(action.title)...") {
                        let res = await HomebrewService.runMaintenanceAction("cleanup")
                        self.state.setStatus(res.message, isError: !res.success)
                        await self.loadHomebrew(force: true)
                    }
                }
            } else if action.id == "autoremove" {
                requestConfirm(message: "Run 'brew autoremove' to uninstall unused dependencies? [y/n]") { [weak self] in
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
    }

    func handleHomebrewDeleteAction() {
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
                await self.runBusy("Uninstalling \(safe.count) Homebrew package(s)...") {
                    let res = await HomebrewService.uninstall(packages: safe)
                    self.redrawIfNeeded()
                    self.state.selectedBrewIds.removeAll()
                    self.state.setStatus(res.message, isError: !res.success)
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
                await self.runBusy("Removing tap \(tap.name)...") {
                    let res = await HomebrewService.removeTap(tap)
                    self.state.setStatus(res.message, isError: !res.success)
                    if res.success { self.state.brewTaps = await HomebrewService.listTaps() }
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

    func buildHomebrewRenderData() -> TabRenderData {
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
            let list = state.filteredIndices.map { state.brewPackages[$0] }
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
            let countLabel = state.filterQuery.isEmpty ? "\(list.count) package(s)" : "\(list.count)/\(state.brewPackages.count) package(s)"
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
                    ControlHint("d / Backspace", "Uninstall selected package(s)")
                ]
            )
        case .catalog:
            let list = state.brewCatalogResults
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
                    ControlHint("d / Backspace", "Remove focused tap")
                ]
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
            return TabRenderData(
                leftInfo: "Homebrew Maintenance",
                rightInfo: st.brewVersion,
                rows: rows,
                isLoading: state.brewLoading,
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
