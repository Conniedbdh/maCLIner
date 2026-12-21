import Foundation
import MclCore
import MclTUI

extension AppController {
    // MARK: - Orphaned

    func loadOrphans(force: Bool) async {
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
        clampCursor(for: .orphaned, count: state.activeTab == .orphaned ? currentVisibleRowCount() : state.orphans.count)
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
            await self.runBusy("Moving orphaned files to Trash...") {
                let urls = targets.map(\.url)
                let preCmd = prepareLaunchServiceBootout(for: urls)
                let res = TrashManager.shared.moveToTrash(
                    urls: urls,
                    bundleName: "Orphaned",
                    preCommand: preCmd
                )
                self.redrawIfNeeded()
                if res.success {
                    let deletedIds = Set(targets.map(\.id))
                    self.state.orphans.removeAll { deletedIds.contains($0.id) }
                    self.state.selectedOrphanIds.removeAll()
                    self.clampCursor(for: .orphaned, count: self.currentVisibleRowCount())
                    self.state.setStatus("Moved \(res.trashedCount) orphaned item(s) to Trash ✓")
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

    func buildOrphanedRenderData(sensitivity: String) -> TabRenderData {
        let list = state.filteredIndices.map { state.orphans[$0] }
        let totalSize = list.reduce(Int64(0)) { $0 + $1.size }
        let rows = list.map { item in
            ListRow(
                id: item.id,
                title: sanitizeDisplayName(item.name),
                subtitle: sanitizeDisplayName(abbreviateHome(item.url.deletingLastPathComponent().path)),
                rightText: formatBytes(item.size),
                badge: item.isProtected ? "[🔒 self]" : "[\(item.category.shortTag)]",
                badgeColor: item.isProtected ? Theme.yellow : Theme.orange,
                isSelected: state.selectedOrphanIds.contains(item.id),
                isProtected: item.isProtected
            )
        }
        let countLabel = state.filterQuery.isEmpty ? "\(list.count) orphaned item(s)" : "\(list.count)/\(state.orphans.count) orphaned item(s)"
        return TabRenderData(
            leftInfo: "\(countLabel) · Mode: \(sensitivity)",
            rightInfo: "Reclaimable: \(formatBytes(totalSize))",
            rows: rows,
            isLoading: state.orphansLoading,
            loadingMsg: "Scanning Library folders for orphaned leftovers...",
            emptyMsg: !state.filterQuery.isEmpty ? "Nothing matches filter" : "No orphaned leftover files found ✓",
            contextTitle: "Orphaned",
            contextualHints: [
                ControlHint("/", "Filter orphaned items"),
                ControlHint("d / Backspace", "Move selected item(s) to Trash")
            ]
        )
    }

    // MARK: - Plugins

    func loadPlugins(force: Bool) async {
        guard !state.pluginsLoading else { return }
        state.pluginsLoading = true
        state.plugins = await PluginScanner.scan()
        state.pluginsLoaded = true
        state.pluginsLoading = false
        clampCursor(for: .plugins, count: state.plugins.count)
    }

    func togglePluginsSelectionAtCursor() {
        let list = state.plugins
        guard list.indices.contains(state.currentCursor) else { return }
        let item = list[state.currentCursor]
        if item.isProtected { state.setStatus("Protected plugin", isError: true); return }
        toggleSet(&state.selectedPluginIds, id: item.id)
    }

    func togglePluginsSelectAll() {
        let safeIds = Set(state.plugins.filter { !$0.isProtected }.map(\.id))
        state.selectedPluginIds = state.selectedPluginIds == safeIds ? [] : safeIds
    }

    func handlePluginsDeleteAction() {
        let targets = selectedOrFocusedPlugins()
        guard !targets.isEmpty else { return }
        let totalBytes = targets.reduce(Int64(0)) { $0 + $1.size }
        requestConfirm(message: "Move \(targets.count) plugin(s) (\(formatBytes(totalBytes))) to Trash? [y/n]") { [weak self] in
            guard let self else { return }
            await self.runBusy("Moving plugins to Trash...") {
                let res = TrashManager.shared.moveToTrash(urls: targets.map { URL(fileURLWithPath: $0.path) }, bundleName: "Plugins")
                self.redrawIfNeeded()
                if res.success {
                    let ids = Set(targets.map(\.id))
                    self.state.plugins.removeAll { ids.contains($0.id) }
                    self.state.selectedPluginIds.removeAll()
                    self.clampCursor(for: .plugins, count: self.state.plugins.count)
                    self.state.setStatus("Moved \(res.trashedCount) plugin(s) to Trash ✓")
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
        if list.indices.contains(state.currentCursor), !list[state.currentCursor].isProtected {
            return [list[state.currentCursor]]
        }
        return []
    }

    func buildPluginsRenderData() -> TabRenderData {
        let list = state.plugins
        let totalSize = list.reduce(Int64(0)) { $0 + $1.size }
        let rows = list.map { item in
            ListRow(
                id: item.id,
                title: sanitizeDisplayName(item.name),
                subtitle: sanitizeDisplayName(abbreviateHome(item.path)),
                rightText: formatBytes(item.size),
                badge: item.isProtected ? "[🔒 self]" : "[\(sanitizeDisplayName(item.category))]",
                badgeColor: item.isProtected ? Theme.yellow : Theme.cyan,
                isSelected: state.selectedPluginIds.contains(item.id),
                isProtected: item.isProtected
            )
        }
        return TabRenderData(
            leftInfo: "\(list.count) plugin(s)",
            rightInfo: "Total: \(formatBytes(totalSize))",
            rows: rows,
            isLoading: state.pluginsLoading,
            loadingMsg: "Scanning macOS plugins (Audio, QuickLook, Fonts, PrefPanes...)...",
            emptyMsg: "No third-party plugins found.",
            contextTitle: "Plugins",
            contextualHints: [
                ControlHint("d / Backspace", "Move selected plugin(s) to Trash")
            ]
        )
    }

    // MARK: - Services

    func loadServices(force: Bool) async {
        guard !state.servicesLoading else { return }
        state.servicesLoading = true
        state.services = await ServiceScanner.scan()
        state.servicesLoaded = true
        state.servicesLoading = false
        clampCursor(for: .services, count: state.services.count)
    }

    func handleServicesKey(_ key: KeyEvent) async {
        switch key {
        case .char("l"), .char("L"):
            let list = state.services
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
    }

    func toggleServicesSelectionAtCursor() {
        let list = state.services
        guard list.indices.contains(state.currentCursor) else { return }
        let svc = list[state.currentCursor]
        if !svc.canRemove { state.setStatus("Service cannot be removed directly", isError: true); return }
        toggleSet(&state.selectedServiceIds, id: svc.id)
    }

    func toggleServicesSelectAll() {
        let safeIds = Set(state.services.filter(\.canRemove).map(\.id))
        state.selectedServiceIds = state.selectedServiceIds == safeIds ? [] : safeIds
    }

    func handleServicesDeleteAction() {
        let targets = selectedOrFocusedServices()
        guard !targets.isEmpty else { return }
        requestConfirm(message: "Unload and move \(targets.count) service(s) to Trash? [y/n]") { [weak self] in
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

    private func selectedOrFocusedServices() -> [LaunchServiceItem] {
        let list = state.services
        let selected = list.filter { state.selectedServiceIds.contains($0.id) && $0.canRemove }
        if !selected.isEmpty { return selected }
        if list.indices.contains(state.currentCursor), list[state.currentCursor].canRemove {
            return [list[state.currentCursor]]
        }
        return []
    }

    func buildServicesRenderData() -> TabRenderData {
        let list = state.services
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
                title: sanitizeDisplayName(svc.label),
                subtitle: sanitizeDisplayName(abbreviateHome(svc.path)),
                rightText: svc.statusSummary,
                badge: badge,
                badgeColor: color,
                isSelected: state.selectedServiceIds.contains(svc.id),
                isProtected: !svc.canRemove
            )
        }
        return TabRenderData(
            leftInfo: "\(list.count) service(s)",
            rightInfo: "User & Global LaunchServices",
            rows: rows,
            isLoading: state.servicesLoading,
            loadingMsg: "Scanning LaunchAgents, LaunchDaemons & XPC services...",
            emptyMsg: "No third-party services found.",
            contextTitle: "Services",
            contextualHints: [
                ControlHint("l", "Load / unload focused service"),
                ControlHint("d / Backspace", "Unload & move selected service(s) to Trash")
            ]
        )
    }
}
