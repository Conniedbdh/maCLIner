import Foundation
import MclCore
import MclTUI

extension AppController {
    func startDevSubModeLoad(force: Bool) {
        let mode = state.devMode
        if !force && state.isCurrentDevSubModeLoaded { return }
        if state.devLoading && !force { return }
        state.devLoading = true
        scans.run(.dev) { [weak self] isCurrent in
            guard let self else { return }
            switch mode {
            case .caches:
                let paths = await DevScanner.scanEnvironmentPaths()
                guard isCurrent() else { return }
                self.state.devPaths = paths
                self.state.devCachesLoaded = true
            case .workspaces:
                let workspaces = await DevScanner.scanOrphanedWorkspaces()
                guard isCurrent() else { return }
                self.state.devWorkspaces = workspaces
                self.state.devWorkspacesLoaded = true
            case .pip:
                let packages = await DevScanner.scanPipPackages()
                guard isCurrent() else { return }
                self.state.devPipPackages = packages
                self.state.devPipLoaded = true
            }
            self.state.devLoading = false
            self.clampCursor(for: .dev, count: self.currentVisibleRowCount())
        }
    }

    func loadDev(force: Bool) async {
        startDevSubModeLoad(force: force)
        await scans.wait(.dev)
    }

    func handleDevKey(_ key: KeyEvent) async {
        switch key {
        case .char("m"), .char("M"):
            state.resetFilter()
            scans.cancel(.dev)
            state.devLoading = false
            state.devMode = (key == .char("m")) ? state.devMode.next() : state.devMode.prev()
            state.cursors[.dev] = 0
            state.scrolls[.dev] = 0
            state.selectedDevIds.removeAll()
            startDevSubModeLoad(force: false)
        case .char("c"), .char("C"):
            // Clear contents only (preserving root folder — Pearcleaner fork fix!)
            if state.devMode == .caches {
                let targets = selectedOrFocusedDevPaths()
                guard !targets.isEmpty else { return }
                let totalBytes = targets.reduce(Int64(0)) { $0 + $1.size }
                let userDataWarn = targets.contains { $0.category == .userData } ? "⚠ USER DATA — " : ""
                requestConfirm(
                    message: "\(userDataWarn)Move contents of \(targets.count) folder(s) (\(formatBytes(totalBytes))) to Trash? [y/n]"
                ) { [weak self] in
                    guard let self else { return }
                    await self.runBusy("Clearing folder contents...") {
                        var cleared = 0
                        var lastErr: String? = nil
                        for item in targets {
                            let res = TrashManager.shared.trashDirectoryContents(at: item.path, bundleName: "Dev-\(item.environmentName)")
                            if res.success {
                                cleared += 1
                            } else {
                                lastErr = res.error ?? lastErr
                            }
                        }
                        self.redrawIfNeeded()
                        self.state.selectedDevIds.removeAll()
                        if cleared == targets.count && lastErr == nil {
                            self.state.setStatus("Cleared contents of \(cleared) folder(s) to Trash ✓")
                        } else if cleared > 0 {
                            self.state.setStatus("Cleared \(cleared)/\(targets.count) folder(s); failed: \(lastErr ?? "Clear failed")", isError: true)
                        } else {
                            self.state.setStatus(lastErr ?? "Failed to clear folder contents", isError: true)
                        }
                        await self.loadDev(force: true)
                    }
                }
            }
        default:
            break
        }
    }

    func toggleDevSelectionAtCursor() {
        guard let idx = state.resolvedSourceIndex(forScreenRow: state.currentCursor) else { return }
        switch state.devMode {
        case .caches:
            guard state.devPaths.indices.contains(idx) else { return }
            toggleSet(&state.selectedDevIds, id: state.devPaths[idx].id)
        case .workspaces:
            guard state.devWorkspaces.indices.contains(idx) else { return }
            toggleSet(&state.selectedDevIds, id: state.devWorkspaces[idx].id)
        case .pip:
            guard state.devPipPackages.indices.contains(idx) else { return }
            let pkg = state.devPipPackages[idx]
            if pkg.isProtected {
                state.setStatus("Protected \(pkg.protectionReason ?? "system") pip package (read-only)", isError: true)
                return
            }
            toggleSet(&state.selectedDevIds, id: pkg.id)
        }
    }

    func toggleDevSelectAll() {
        let safeIds: Set<String>
        switch state.devMode {
        case .caches:
            // Only select safe caches (never userData — matching fork safety!)
            safeIds = Set(state.filteredIndices.map { state.devPaths[$0] }.filter { $0.category == .cache }.map(\.id))
        case .workspaces:
            safeIds = Set(state.filteredIndices.map { state.devWorkspaces[$0].id })
        case .pip:
            safeIds = Set(state.filteredIndices.map { state.devPipPackages[$0] }.filter { !$0.isProtected }.map(\.id))
        }
        if !safeIds.isEmpty && safeIds.isSubset(of: state.selectedDevIds) {
            state.selectedDevIds.subtract(safeIds)
        } else {
            state.selectedDevIds.formUnion(safeIds)
        }
    }

    func handleDevDeleteAction() {
        switch state.devMode {
        case .caches:
            let targets = selectedOrFocusedDevPaths()
            guard !targets.isEmpty else { return }
            let totalBytes = targets.reduce(Int64(0)) { $0 + $1.size }
            let userDataWarn = targets.contains { $0.category == .userData } ? "⚠ USER DATA — " : ""
            requestConfirm(message: "\(userDataWarn)Move \(targets.count) Dev folder(s) (\(formatBytes(totalBytes))) to Trash? [y/n]") { [weak self] in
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
            requestConfirm(message: "Move \(targets.count) orphaned workspace(s) (\(formatBytes(totalBytes))) to Trash? [y/n]") { [weak self] in
                guard let self else { return }
                await self.runBusy("Cleaning orphaned workspaces...") {
                    let res = TrashManager.shared.moveToTrash(urls: targets.map { URL(fileURLWithPath: $0.path) }, bundleName: "Workspaces")
                    self.redrawIfNeeded()
                    self.state.selectedDevIds.removeAll()
                    self.state.setStatus(res.success ? "Cleaned \(res.trashedCount) workspace(s) ✓" : (res.error ?? "Failed"), isError: !res.success)
                    self.state.devWorkspaces = await DevScanner.scanOrphanedWorkspaces()
                    self.state.devWorkspacesLoaded = true
                    self.clampCursor(for: .dev, count: self.currentVisibleRowCount())
                }
            }
        case .pip:
            let targets = selectedOrFocusedPip()
            guard !targets.isEmpty else {
                if let idx = state.resolvedSourceIndex(forScreenRow: state.currentCursor),
                   state.devPipPackages.indices.contains(idx),
                   state.devPipPackages[idx].isProtected {
                    let reason = state.devPipPackages[idx].protectionReason ?? "system"
                    state.setStatus("Blocked: bundled with \(reason) (read-only)", isError: true)
                }
                return
            }
            let needsBreak = DevScanner.isExternallyManagedPipEnvironment()
            let breakFlagNote = needsBreak ? " [--break-system-packages]" : ""
            requestConfirm(message: "Uninstall \(targets.count) pip package(s)\(breakFlagNote)? [y/n]") { [weak self] in
                guard let self else { return }
                await self.runBusy("Uninstalling \(targets.count) pip package(s)...") {
                    let res = await DevScanner.uninstallPipPackages(
                        targets.map(\.name),
                        allowBreakSystemPackages: needsBreak
                    )
                    self.state.selectedDevIds.removeAll()
                    self.state.setStatus(res.success ? "Uninstalled \(targets.count) pip package(s) ✓" : res.output, isError: !res.success)
                    self.state.devPipPackages = await DevScanner.scanPipPackages()
                    self.state.devPipLoaded = true
                    self.clampCursor(for: .dev, count: self.currentVisibleRowCount())
                }
            }
        }
    }

    private func selectedOrFocusedDevPaths() -> [DevPathItem] {
        let list = state.devPaths
        let selected = list.filter { state.selectedDevIds.contains($0.id) }
        if !selected.isEmpty { return selected }
        if let idx = state.resolvedSourceIndex(forScreenRow: state.currentCursor), list.indices.contains(idx) {
            return [list[idx]]
        }
        return []
    }

    private func selectedOrFocusedWorkspaces() -> [OrphanedWorkspaceItem] {
        let list = state.devWorkspaces
        let selected = list.filter { state.selectedDevIds.contains($0.id) }
        if !selected.isEmpty { return selected }
        if let idx = state.resolvedSourceIndex(forScreenRow: state.currentCursor), list.indices.contains(idx) {
            return [list[idx]]
        }
        return []
    }

    private func selectedOrFocusedPip() -> [PipPackageItem] {
        let list = state.devPipPackages
        let selected = list.filter { state.selectedDevIds.contains($0.id) && !$0.isProtected }
        if !selected.isEmpty { return selected }
        if let idx = state.resolvedSourceIndex(forScreenRow: state.currentCursor),
           list.indices.contains(idx), !list[idx].isProtected {
            return [list[idx]]
        }
        return []
    }

    func buildDevRenderData(sensitivity: String, visibleRange: Range<Int>) -> TabRenderData {
        let modeHeader = "Sensitivity: \(sensitivity)"
        switch state.devMode {
        case .caches:
            let indices = state.filteredIndices
            let totalSize = indices.reduce(Int64(0)) { $0 + state.devPaths[$1].size }
            let rows = sliceForViewport(indices, range: visibleRange).map { idx -> ListRow in
                let item = state.devPaths[idx]
                let isUserData = item.category == .userData
                let badge = isUserData ? "⚠ USER DATA" : "[CACHE]"
                let color = isUserData ? Theme.red : Theme.accent
                var subParts: [String] = []
                if isUserData, let label = item.badgeLabel, !label.isEmpty {
                    subParts.append(sanitizeDisplayName(label))
                }
                if item.isEmpty {
                    subParts.append("Empty folder")
                }
                return ListRow(
                    id: item.id,
                    title: "\(sanitizeDisplayName(item.environmentName)) — \(sanitizeDisplayName(abbreviateHome(item.path)))",
                    subtitle: subParts.joined(separator: " · "),
                    rightText: formatBytes(item.size),
                    badge: badge,
                    badgeColor: color,
                    isSelected: state.selectedDevIds.contains(item.id)
                )
            }
            let countLabel = state.filterQuery.isEmpty ? "\(indices.count) paths" : "\(indices.count)/\(state.devPaths.count) paths"
            return TabRenderData(
                leftInfo: modeHeader,
                rightInfo: "\(countLabel) · \(formatBytes(totalSize))",
                rows: rows,
                isLoading: state.devLoading,
                loadingMsg: "Scanning developer caches & toolchains...",
                emptyMsg: !state.filterQuery.isEmpty ? "Nothing matches filter" : "No developer cache folders found.",
                contextTitle: "Dev · \(state.devMode.title)",
                contextualHints: [
                    ControlHint("/", "Filter dev paths"),
                    ControlHint("m / Shift+M", "Switch submode"),
                    ControlHint("c", "Clear folder contents"),
                    ControlHint("d / Backspace", "Move selected folder(s) to Trash")
                ]
            )
        case .workspaces:
            let indices = state.filteredIndices
            let totalSize = indices.reduce(Int64(0)) { $0 + state.devWorkspaces[$1].size }
            let rows = sliceForViewport(indices, range: visibleRange).map { idx -> ListRow in
                let ws = state.devWorkspaces[idx]
                return ListRow(
                    id: ws.id,
                    title: "[\(ws.ideName)] \(ws.missingFolderPath)",
                    subtitle: ws.name,
                    rightText: formatBytes(ws.size),
                    badge: "[ORPHAN]",
                    badgeColor: Theme.orange,
                    isSelected: state.selectedDevIds.contains(ws.id)
                )
            }
            let countLabel = state.filterQuery.isEmpty ? "\(indices.count) orphaned" : "\(indices.count)/\(state.devWorkspaces.count) orphaned"
            return TabRenderData(
                leftInfo: modeHeader,
                rightInfo: "\(countLabel) · \(formatBytes(totalSize))",
                rows: rows,
                isLoading: state.devLoading,
                loadingMsg: "Scanning IDE workspaceStorage...",
                emptyMsg: !state.filterQuery.isEmpty ? "Nothing matches filter" : "No orphaned IDE workspaces found ✓",
                contextTitle: "Dev · \(state.devMode.title)",
                contextualHints: [
                    ControlHint("/", "Filter orphaned workspaces"),
                    ControlHint("m / Shift+M", "Switch submode"),
                    ControlHint("d / Backspace", "Move selected workspace(s) to Trash")
                ]
            )
        case .pip:
            let indices = state.filteredIndices
            let rows = sliceForViewport(indices, range: visibleRange).map { idx -> ListRow in
                let pkg = state.devPipPackages[idx]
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
                    title: sanitizeDisplayName(pkg.name),
                    subtitle: sanitizeDisplayName(subtitle),
                    rightText: "v\(sanitizeDisplayName(pkg.version))",
                    badge: badge,
                    badgeColor: badgeColor,
                    isSelected: state.selectedDevIds.contains(pkg.id),
                    isProtected: pkg.isProtected
                )
            }
            let countLabel = state.filterQuery.isEmpty ? "\(indices.count) pip packages" : "\(indices.count)/\(state.devPipPackages.count) pip packages"
            return TabRenderData(
                leftInfo: modeHeader,
                rightInfo: countLabel,
                rows: rows,
                isLoading: state.devLoading,
                loadingMsg: "Querying pip3 packages...",
                emptyMsg: !state.filterQuery.isEmpty ? "Nothing matches filter" : "No pip packages found (or pip3 not installed).",
                contextTitle: "Dev · \(state.devMode.title)",
                contextualHints: [
                    ControlHint("/", "Filter pip packages"),
                    ControlHint("m / Shift+M", "Switch submode"),
                    ControlHint("d / Backspace", "Uninstall selected pip package(s)")
                ]
            )
        }
    }
}
