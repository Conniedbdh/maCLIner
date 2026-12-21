import Foundation
import MclCore
import MclTUI

extension AppController {
    func loadDev(force: Bool) async {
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

    func handleDevKey(_ key: KeyEvent) async {
        switch key {
        case .char("m"):
            state.devMode = state.devMode.next()
            state.cursors[.dev] = 0
            state.scrolls[.dev] = 0
            state.selectedDevIds.removeAll()
            await loadDevSubModeIfNeeded()
        case .char("M"):
            state.devMode = state.devMode.prev()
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
                let userDataWarn = targets.contains { $0.category == .userData } ? "⚠ USER DATA — " : ""
                requestConfirm(
                    message: "\(userDataWarn)Move contents of \(targets.count) folder(s) (\(formatBytes(totalBytes))) to Trash? [y/n]"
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
    }

    func toggleDevSelectionAtCursor() {
        let cur = state.currentCursor
        switch state.devMode {
        case .caches:
            let list = state.devPaths
            guard list.indices.contains(cur) else { return }
            toggleSet(&state.selectedDevIds, id: list[cur].id)
        case .workspaces:
            let list = state.devWorkspaces
            guard list.indices.contains(cur) else { return }
            toggleSet(&state.selectedDevIds, id: list[cur].id)
        case .pip:
            let list = state.devPipPackages
            guard list.indices.contains(cur) else { return }
            let pkg = list[cur]
            if pkg.isProtected {
                state.setStatus("Protected \(pkg.protectionReason ?? "system") pip package (read-only)", isError: true)
                return
            }
            toggleSet(&state.selectedDevIds, id: pkg.id)
        }
    }

    func toggleDevSelectAll() {
        switch state.devMode {
        case .caches:
            // Only select safe caches (never userData — matching fork safety!)
            let safeIds = Set(state.devPaths.filter { $0.category == .cache }.map(\.id))
            state.selectedDevIds = state.selectedDevIds == safeIds ? [] : safeIds
        case .workspaces:
            let ids = Set(state.devWorkspaces.map(\.id))
            state.selectedDevIds = state.selectedDevIds == ids ? [] : ids
        case .pip:
            let ids = Set(state.devPipPackages.filter { !$0.isProtected }.map(\.id))
            state.selectedDevIds = state.selectedDevIds == ids ? [] : ids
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
                }
            }
        case .pip:
            let targets = selectedOrFocusedPip()
            guard !targets.isEmpty else {
                let list = state.devPipPackages
                if list.indices.contains(state.currentCursor), list[state.currentCursor].isProtected {
                    let reason = list[state.currentCursor].protectionReason ?? "system"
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
                }
            }
        }
    }

    private func selectedOrFocusedDevPaths() -> [DevPathItem] {
        let list = state.devPaths
        let selected = list.filter { state.selectedDevIds.contains($0.id) }
        if !selected.isEmpty { return selected }
        if list.indices.contains(state.currentCursor) { return [list[state.currentCursor]] }
        return []
    }

    private func selectedOrFocusedWorkspaces() -> [OrphanedWorkspaceItem] {
        let list = state.devWorkspaces
        let selected = list.filter { state.selectedDevIds.contains($0.id) }
        if !selected.isEmpty { return selected }
        if list.indices.contains(state.currentCursor) { return [list[state.currentCursor]] }
        return []
    }

    private func selectedOrFocusedPip() -> [PipPackageItem] {
        let list = state.devPipPackages
        let selected = list.filter { state.selectedDevIds.contains($0.id) && !$0.isProtected }
        if !selected.isEmpty { return selected }
        if list.indices.contains(state.currentCursor), !list[state.currentCursor].isProtected {
            return [list[state.currentCursor]]
        }
        return []
    }

    func buildDevRenderData(sensitivity: String) -> TabRenderData {
        let modeHeader = "Sensitivity: \(sensitivity)"
        switch state.devMode {
        case .caches:
            let list = state.devPaths
            let totalSize = list.reduce(Int64(0)) { $0 + $1.size }
            let rows = list.map { item in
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
            return TabRenderData(
                leftInfo: modeHeader,
                rightInfo: "\(list.count) paths · \(formatBytes(totalSize))",
                rows: rows,
                isLoading: state.devLoading,
                loadingMsg: "Scanning developer caches & toolchains...",
                emptyMsg: "No developer cache folders found.",
                contextTitle: "Dev · \(state.devMode.title)",
                contextualHints: [
                    ControlHint("m / Shift+M", "Switch submode"),
                    ControlHint("c", "Clear folder contents"),
                    ControlHint("d / Backspace", "Move selected folder(s) to Trash")
                ]
            )
        case .workspaces:
            let list = state.devWorkspaces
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
            return TabRenderData(
                leftInfo: modeHeader,
                rightInfo: "\(list.count) orphaned · \(formatBytes(totalSize))",
                rows: rows,
                isLoading: state.devLoading,
                loadingMsg: "Scanning VS Code & Cursor workspaceStorage...",
                emptyMsg: "No orphaned IDE workspaces found ✓",
                contextTitle: "Dev · \(state.devMode.title)",
                contextualHints: [
                    ControlHint("m / Shift+M", "Switch submode"),
                    ControlHint("d / Backspace", "Move selected workspace(s) to Trash")
                ]
            )
        case .pip:
            let list = state.devPipPackages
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
                    title: sanitizeDisplayName(pkg.name),
                    subtitle: sanitizeDisplayName(subtitle),
                    rightText: "v\(sanitizeDisplayName(pkg.version))",
                    badge: badge,
                    badgeColor: badgeColor,
                    isSelected: state.selectedDevIds.contains(pkg.id),
                    isProtected: pkg.isProtected
                )
            }
            return TabRenderData(
                leftInfo: modeHeader,
                rightInfo: "\(list.count) pip packages",
                rows: rows,
                isLoading: state.devLoading,
                loadingMsg: "Querying pip3 packages...",
                emptyMsg: "No pip packages found (or pip3 not installed).",
                contextTitle: "Dev · \(state.devMode.title)",
                contextualHints: [
                    ControlHint("m / Shift+M", "Switch submode"),
                    ControlHint("d / Backspace", "Uninstall selected pip package(s)")
                ]
            )
        }
    }
}
