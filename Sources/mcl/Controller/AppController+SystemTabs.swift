import Foundation
import MclCore
import MclTUI

extension AppController {
    // MARK: - Orphaned

    func startOrphansLoad(force: Bool) {
        if state.orphansLoading && !force { return }
        state.orphansLoading = true
        scans.run(.orphans) { [weak self] isCurrent in
            guard let self else { return }
            if force {
                await SystemInventoryCache.shared.invalidateUserInventory()
                await self.loadApps(force: true)
            } else if !self.state.appsLoaded {
                if self.state.appsLoading { await self.scans.wait(.apps) } else { await self.loadApps(force: false) }
            }
            guard isCurrent() else { return }
            let appsSnapshot = self.state.apps
            async let steamTask = SystemInventoryCache.shared.steamGames()
            async let mdfindTask = SystemInventoryCache.shared.mdfindAppPaths()
            async let sysNamesTask = SystemInventoryCache.shared.systemNames()
            async let cliIdxTask = SystemInventoryCache.shared.cliIndex()
            async let utilitiesTask = SystemInventoryCache.shared.utilitiesApps()
            let (steamGames, mdfindPaths, sysNames, cliIdx, utilitiesApps) = await (
                steamTask, mdfindTask, sysNamesTask, cliIdxTask, utilitiesTask
            )
            guard isCurrent() else { return }
            let scanned: [OrphanItem] = await Task.detached(priority: .userInitiated) {
                await OrphanScanner(
                    installedApps: appsSnapshot,
                    utilitiesApps: utilitiesApps,
                    steamGames: steamGames,
                    mdfindAppPaths: mdfindPaths,
                    systemNames: sysNames,
                    cliIndex: cliIdx
                ).scan()
            }.value
            guard isCurrent() else { return }
            self.state.orphans = scanned
            self.state.orphansLoaded = true
            self.state.orphansLoading = false
            self.clampCursor(for: .orphaned, count: self.state.activeTab == .orphaned ? self.currentVisibleRowCount() : self.state.orphans.count)
        }
    }

    func loadOrphans(force: Bool) async {
        startOrphansLoad(force: force)
        await scans.wait(.orphans)
    }

    func toggleOrphanedSelectionAtCursor() {
        let list = state.orphans
        guard let idx = state.resolvedSourceIndex(forScreenRow: state.currentCursor),
              list.indices.contains(idx) else { return }
        let item = list[idx]
        if item.isProtected { state.setStatus("Protected path cannot be selected", isError: true); return }
        toggleSet(&state.selectedOrphanIds, id: item.id)
    }

    func toggleOrphanedSelectAll() {
        let visible = state.filteredIndices.map { state.orphans[$0] }
        let safeIds = Set(visible.filter { !$0.isProtected }.map(\.id))
        if !safeIds.isEmpty && safeIds.isSubset(of: state.selectedOrphanIds) {
            state.selectedOrphanIds.subtract(safeIds)
        } else {
            state.selectedOrphanIds.formUnion(safeIds)
        }
    }

    func handleOrphanedDeleteAction() {
        let targets = selectedOrFocusedOrphans()
        guard !targets.isEmpty else { return }
        let totalBytes = targets.reduce(Int64(0)) { $0 + $1.size }
        requestConfirm(message: "Move \(targets.count) orphaned item(s) (\(formatBytes(totalBytes))) to Trash? [y/n]") { [weak self] in
            guard let self else { return }
            self.runBusy("Moving orphaned files to Trash...") {
                let urls = targets.map(\.url)
                let res = await Task.detached(priority: .userInitiated) {
                    let preCmd = prepareLaunchServiceBootout(for: urls)
                    return TrashManager.shared.moveToTrash(
                        urls: urls,
                        bundleName: "Orphaned",
                        preCommand: preCmd
                    )
                }.value
                self.redrawIfNeeded()
                let trashedKeys = Set(res.trashedURLs.map { $0.standardizedFileURL.path.lowercased() })
                if !trashedKeys.isEmpty {
                    if res.trashedURLs.contains(where: { isLaunchServicePlistPath($0.path) }) {
                        self.state.servicesLoaded = false
                    }
                    self.state.orphans.removeAll { trashedKeys.contains($0.url.standardizedFileURL.path.lowercased()) }
                    self.state.selectedOrphanIds = self.state.selectedOrphanIds.filter { id in
                        self.state.orphans.contains(where: { $0.id == id })
                    }
                    self.clampCursor(for: .orphaned, count: self.currentVisibleRowCount())
                }
                if res.success {
                    self.state.setStatus("Moved \(res.trashedCount) orphaned item(s) to Trash ✓")
                } else if res.trashedCount > 0 {
                    self.state.setStatus("Moved \(res.trashedCount)/\(targets.count) item(s); failed: \(res.error ?? "Trash failed")", isError: true)
                } else {
                    self.state.setStatus(res.error ?? "Trash failed", isError: true)
                }
            }
        }
    }

    private func selectedOrFocusedOrphans() -> [OrphanItem] {
        let list = state.orphans
        let selected = list.filter { state.selectedOrphanIds.contains($0.id) && !$0.isProtected }
        if !selected.isEmpty { return selected }
        if let idx = state.resolvedSourceIndex(forScreenRow: state.currentCursor),
           list.indices.contains(idx), !list[idx].isProtected {
            return [list[idx]]
        }
        return []
    }

    func buildOrphanedRenderData(visibleRange: Range<Int>) -> TabRenderData {
        let indices = state.filteredIndices
        let totalSize = indices.reduce(Int64(0)) { $0 + state.orphans[$1].size }
        let rows = sliceForViewport(indices, range: visibleRange).map { idx -> ListRow in
            let item = state.orphans[idx]
            let protBadge = item.isSelfProtected ? "[🔒 self]" : "[🔒 sys]"
            let dirPart = abbreviateHome(item.url.deletingLastPathComponent().path)
            let sub = item.matchReason.map { "\(dirPart) · \($0)" } ?? dirPart
            return ListRow(
                id: item.id,
                title: sanitizeDisplayName(item.name),
                subtitle: sanitizeDisplayName(sub),
                rightText: formatBytes(item.size),
                badge: item.isProtected ? protBadge : "[\(item.category.shortTag)]",
                badgeColor: item.isProtected ? Theme.yellow : Theme.orange,
                isSelected: state.selectedOrphanIds.contains(item.id),
                isProtected: item.isProtected
            )
        }
        let countLabel = state.filterQuery.isEmpty ? "\(indices.count) orphaned item(s)" : "\(indices.count)/\(state.orphans.count) orphaned item(s)"
        return TabRenderData(
            leftInfo: countLabel,
            rightInfo: "Reclaimable: \(formatBytes(totalSize))",
            rows: rows,
            isLoading: state.orphansLoading,
            loadingMsg: "Scanning Library folders for orphaned leftovers...",
            emptyMsg: !state.filterQuery.isEmpty ? "Nothing matches filter" : "No orphaned leftover files found ✓",
            contextTitle: "Orphaned",
            contextualHints: [
                ControlHint("/", "Filter orphaned items"),
                ControlHint("d", "Move selected item(s) to Trash")
            ]
        )
    }

    // MARK: - Plugins

    func startPluginsLoad(force: Bool) {
        if state.pluginsLoading && !force { return }
        state.pluginsLoading = true
        scans.run(.plugins) { [weak self] isCurrent in
            let scanned = await PluginScanner.scan()
            guard let self, isCurrent() else { return }
            self.state.plugins = scanned
            self.state.pluginsLoaded = true
            self.state.pluginsLoading = false
            self.clampCursor(for: .plugins, count: self.state.activeTab == .plugins ? self.currentVisibleRowCount() : self.state.plugins.count)
        }
    }

    func loadPlugins(force: Bool) async {
        startPluginsLoad(force: force)
        await scans.wait(.plugins)
    }

    func togglePluginsSelectionAtCursor() {
        let list = state.plugins
        guard let idx = state.resolvedSourceIndex(forScreenRow: state.currentCursor),
              list.indices.contains(idx) else { return }
        let item = list[idx]
        if item.isProtected { state.setStatus("Protected plugin", isError: true); return }
        toggleSet(&state.selectedPluginIds, id: item.id)
    }

    func togglePluginsSelectAll() {
        let visible = state.filteredIndices.map { state.plugins[$0] }
        let safeIds = Set(visible.filter { !$0.isProtected }.map(\.id))
        if !safeIds.isEmpty && safeIds.isSubset(of: state.selectedPluginIds) {
            state.selectedPluginIds.subtract(safeIds)
        } else {
            state.selectedPluginIds.formUnion(safeIds)
        }
    }

    func handlePluginsDeleteAction() {
        let targets = selectedOrFocusedPlugins()
        guard !targets.isEmpty else { return }
        let totalBytes = targets.reduce(Int64(0)) { $0 + $1.size }
        requestConfirm(message: "Move \(targets.count) plugin(s) (\(formatBytes(totalBytes))) to Trash? [y/n]") { [weak self] in
            guard let self else { return }
            self.runBusy("Moving plugins to Trash...") {
                let urls = targets.map { URL(fileURLWithPath: $0.path) }
                let res = await Task.detached(priority: .userInitiated) {
                    TrashManager.shared.moveToTrash(urls: urls, bundleName: "Plugins")
                }.value
                self.redrawIfNeeded()
                let trashedKeys = Set(res.trashedURLs.map { $0.standardizedFileURL.path.lowercased() })
                if !trashedKeys.isEmpty {
                    self.state.plugins.removeAll {
                        trashedKeys.contains(URL(fileURLWithPath: $0.path).standardizedFileURL.path.lowercased())
                    }
                    self.state.selectedPluginIds = self.state.selectedPluginIds.filter { id in
                        self.state.plugins.contains(where: { $0.id == id })
                    }
                    self.clampCursor(for: .plugins, count: self.currentVisibleRowCount())
                }
                if res.success {
                    self.state.setStatus("Moved \(res.trashedCount) plugin(s) to Trash ✓")
                } else if res.trashedCount > 0 {
                    self.state.setStatus("Moved \(res.trashedCount)/\(targets.count) plugin(s); failed: \(res.error ?? "Failed")", isError: true)
                } else {
                    self.state.setStatus(res.error ?? "Failed", isError: true)
                }
            }
        }
    }

    private func selectedOrFocusedPlugins() -> [PluginItem] {
        let list = state.plugins
        let selected = list.filter { state.selectedPluginIds.contains($0.id) && !$0.isProtected }
        if !selected.isEmpty { return selected }
        if let idx = state.resolvedSourceIndex(forScreenRow: state.currentCursor),
           list.indices.contains(idx), !list[idx].isProtected {
            return [list[idx]]
        }
        return []
    }

    func buildPluginsRenderData(visibleRange: Range<Int>) -> TabRenderData {
        let indices = state.filteredIndices
        let totalSize = indices.reduce(Int64(0)) { $0 + state.plugins[$1].size }
        let rows = sliceForViewport(indices, range: visibleRange).map { idx -> ListRow in
            let item = state.plugins[idx]
            let protBadge = item.isSelfProtected ? "[🔒 self]" : "[🔒 sys]"
            return ListRow(
                id: item.id,
                title: sanitizeDisplayName(item.name),
                subtitle: sanitizeDisplayName(abbreviateHome(item.path)),
                rightText: formatBytes(item.size),
                badge: item.isProtected ? protBadge : "[\(sanitizeDisplayName(item.category))]",
                badgeColor: item.isProtected ? Theme.yellow : Theme.cyan,
                isSelected: state.selectedPluginIds.contains(item.id),
                isProtected: item.isProtected
            )
        }
        let countLabel = state.filterQuery.isEmpty ? "\(indices.count) plugin(s)" : "\(indices.count)/\(state.plugins.count) plugin(s)"
        return TabRenderData(
            leftInfo: countLabel,
            rightInfo: "Total: \(formatBytes(totalSize))",
            rows: rows,
            isLoading: state.pluginsLoading,
            loadingMsg: "Scanning macOS plugins (Audio, QuickLook, Fonts, PrefPanes...)...",
            emptyMsg: !state.filterQuery.isEmpty ? "Nothing matches filter" : "No third-party plugins found.",
            contextTitle: "Plugins",
            contextualHints: [
                ControlHint("/", "Filter plugins"),
                ControlHint("d", "Move selected plugin(s) to Trash")
            ]
        )
    }

    // MARK: - Services

    func startServicesLoad(force: Bool) {
        if state.servicesLoading && !force { return }
        state.servicesLoading = true
        scans.run(.services) { [weak self] isCurrent in
            let scanned = await ServiceScanner.scan()
            guard let self, isCurrent() else { return }
            self.state.services = scanned
            self.state.servicesLoaded = true
            self.state.servicesLoading = false
            self.clampCursor(for: .services, count: self.state.activeTab == .services ? self.currentVisibleRowCount() : self.state.services.count)
        }
    }

    func loadServices(force: Bool) async {
        startServicesLoad(force: force)
        await scans.wait(.services)
    }

    func handleServicesKey(_ key: KeyEvent) {
        switch key {
        case .char("l"), .char("L"):
            let list = state.services
            guard let idx = state.resolvedSourceIndex(forScreenRow: state.currentCursor),
                  list.indices.contains(idx) else { return }
            let svc = list[idx]
            if svc.isLoadStatusUnknown {
                runBusy("Toggling \(svc.label)...") {
                    let res = await ServiceScanner.toggleUnknownService(svc)
                    self.redrawIfNeeded()
                    self.state.setStatus(
                        res.success ? "\(res.actionLabel) succeeded for \(svc.label)" : res.message,
                        isError: !res.success
                    )
                    guard !Task.isCancelled && !self.terminal.shouldTerminate() else { return }
                    await self.loadServices(force: true)
                }
            } else {
                let action = svc.isLoaded ? "Unloading" : "Loading"
                runBusy("\(action) \(svc.label)...") {
                    let res = svc.isLoaded
                        ? await ServiceScanner.unloadService(svc)
                        : await ServiceScanner.loadService(svc)
                    self.redrawIfNeeded()
                    self.state.setStatus(res.success ? "\(action) succeeded for \(svc.label)" : res.message, isError: !res.success)
                    guard !Task.isCancelled && !self.terminal.shouldTerminate() else { return }
                    await self.loadServices(force: true)
                }
            }
        default:
            break
        }
    }

    func toggleServicesSelectionAtCursor() {
        let list = state.services
        guard let idx = state.resolvedSourceIndex(forScreenRow: state.currentCursor),
              list.indices.contains(idx) else { return }
        let svc = list[idx]
        if !svc.canRemove { state.setStatus("Service cannot be removed directly", isError: true); return }
        toggleSet(&state.selectedServiceIds, id: svc.id)
    }

    func toggleServicesSelectAll() {
        let visible = state.filteredIndices.map { state.services[$0] }
        let safeIds = Set(visible.filter(\.canRemove).map(\.id))
        if !safeIds.isEmpty && safeIds.isSubset(of: state.selectedServiceIds) {
            state.selectedServiceIds.subtract(safeIds)
        } else {
            state.selectedServiceIds.formUnion(safeIds)
        }
    }

    func handleServicesDeleteAction() {
        let targets = selectedOrFocusedServices()
        guard !targets.isEmpty else { return }
        requestConfirm(message: "Unload and move \(targets.count) service(s) to Trash? [y/n]") { [weak self] in
            guard let self else { return }
            self.runBusy("Removing \(targets.count) service(s)...") {
                var ok = 0
                var lastErr: String? = nil
                for svc in targets {
                    if Task.isCancelled || self.terminal.shouldTerminate() { break }
                    let res = await ServiceScanner.removeService(svc)
                    if res.success { ok += 1 } else { lastErr = res.message }
                }
                self.redrawIfNeeded()
                self.state.selectedServiceIds.removeAll()
                if ok == targets.count && lastErr == nil {
                    self.state.setStatus("Removed \(ok) service(s) ✓")
                } else if ok > 0 {
                    self.state.setStatus("Removed \(ok)/\(targets.count) service(s); failed: \(lastErr ?? "Remove failed")", isError: true)
                } else {
                    self.state.setStatus(lastErr ?? "Failed to remove service(s)", isError: true)
                }
                guard !Task.isCancelled && !self.terminal.shouldTerminate() else { return }
                await self.loadServices(force: true)
            }
        }
    }

    private func selectedOrFocusedServices() -> [LaunchServiceItem] {
        let list = state.services
        let selected = list.filter { state.selectedServiceIds.contains($0.id) && $0.canRemove }
        if !selected.isEmpty { return selected }
        if let idx = state.resolvedSourceIndex(forScreenRow: state.currentCursor),
           list.indices.contains(idx), list[idx].canRemove {
            return [list[idx]]
        }
        return []
    }

    func buildServicesRenderData(visibleRange: Range<Int>) -> TabRenderData {
        let indices = state.filteredIndices
        let rows = sliceForViewport(indices, range: visibleRange).map { idx -> ListRow in
            let svc = state.services[idx]
            let badge: String
            let color: ANSIColor
            if svc.isSelfProtected {
                badge = "[🔒 self]"
                color = Theme.yellow
            } else if svc.type == .loginItem {
                badge = "[LOGIN]"
                color = Theme.orange
            } else if svc.isInsideAppBundle {
                badge = "[APP-EMB]"
                color = Theme.orange
            } else {
                badge = "[\(svc.type.rawValue.uppercased())]"
                color = svc.type == .daemon ? Theme.red : Theme.cyan
            }
            return ListRow(
                id: svc.id,
                title: sanitizeDisplayName(svc.label),
                subtitle: sanitizeDisplayName(abbreviateHome(svc.path)),
                rightText: svc.statusSummary,
                badge: badge,
                badgeColor: color,
                isSelected: state.selectedServiceIds.contains(svc.id),
                isProtected: !svc.canRemove
            )
        }
        let countLabel = state.filterQuery.isEmpty ? "\(indices.count) service(s)" : "\(indices.count)/\(state.services.count) service(s)"
        return TabRenderData(
            leftInfo: countLabel,
            rightInfo: "User & Global LaunchServices",
            rows: rows,
            isLoading: state.servicesLoading,
            loadingMsg: "Scanning LaunchAgents, LaunchDaemons & XPC services...",
            emptyMsg: !state.filterQuery.isEmpty ? "Nothing matches filter" : "No third-party services found.",
            contextTitle: "Services",
            contextualHints: [
                ControlHint("/", "Filter services"),
                ControlHint("l", "Load / unload focused service"),
                ControlHint("d", "Unload & move selected service(s) to Trash")
            ]
        )
    }
}
