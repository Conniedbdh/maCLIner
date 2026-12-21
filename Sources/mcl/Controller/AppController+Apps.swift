import Foundation
import MclCore
import MclTUI

extension AppController {
    func loadApps(force: Bool) async {
        guard !state.appsLoading else { return }
        state.appsLoading = true
        let scanned = await AppScanner.scanApps()
        state.apps = scanned
        state.appsLoaded = true
        state.appsLoading = false
        clampCursor(for: .apps, count: state.activeTab == .apps ? currentVisibleRowCount() : state.apps.count)
    }

    func toggleAppsSelectionAtCursor() {
        let cur = state.currentCursor
        if state.activeAppDetail != nil {
            let files = state.appDetailFiles
            guard files.indices.contains(cur) else { return }
            let item = files[cur]
            if item.isProtected { state.setStatus("Protected item cannot be selected", isError: true); return }
            toggleSet(&state.appDetailSelectedIds, id: item.id)
        } else {
            let list = state.apps
            guard let idx = state.resolvedSourceIndex(forScreenRow: cur),
                  list.indices.contains(idx) else { return }
            let app = list[idx]
            if app.isRestricted { state.setStatus("Protected system/self app", isError: true); return }
            toggleSet(&state.selectedAppIds, id: app.id)
        }
    }

    func toggleAppsSelectAll() {
        if state.activeAppDetail != nil {
            let safeIds = Set(state.appDetailFiles.filter { !$0.isProtected }.map(\.id))
            state.appDetailSelectedIds = state.appDetailSelectedIds == safeIds ? [] : safeIds
        } else {
            let visible = state.filteredIndices.map { state.apps[$0] }
            let safeIds = Set(visible.filter { !$0.isRestricted }.map(\.id))
            if !safeIds.isEmpty && safeIds.isSubset(of: state.selectedAppIds) {
                state.selectedAppIds.subtract(safeIds)
            } else {
                state.selectedAppIds.formUnion(safeIds)
            }
        }
    }

    func handleAppsEnterOrDrillDown() {
        let cur = state.currentCursor
        if state.activeAppDetail != nil {
            toggleSelectionAtCursor()
            return
        }
        let list = state.apps
        guard let idx = state.resolvedSourceIndex(forScreenRow: cur),
              list.indices.contains(idx) else { return }
        let app = list[idx]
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
    }

    func handleAppsDeleteAction() async {
        if let app = state.activeAppDetail {
            let selectedFiles = deduplicateBatchRelatedFiles(
                state.appDetailFiles.filter { state.appDetailSelectedIds.contains($0.id) && !$0.isProtected }
            )
            guard !selectedFiles.isEmpty else { state.setStatus("No files selected", isError: true); return }
            let totalSize = selectedFiles.reduce(Int64(0)) { $0 + $1.size }
            let safeAppName = sanitizeDisplayName(app.appName)
            let runningWarn = app.isRunning ? "⚠ RUNNING (\(safeAppName)) — " : ""
            requestConfirm(message: "\(runningWarn)Move \(selectedFiles.count) file(s) (\(formatBytes(totalSize))) to Trash? [y/n]") { [weak self] in
                guard let self else { return }
                await self.runBusy("Moving \(safeAppName) files to Trash...") {
                    let urls = selectedFiles.map(\.url)
                    AppScanner.terminateRunningAppAndWait(bundlePath: app.path.path)
                    let preCmd = prepareLaunchServiceBootout(for: urls)
                    let res = TrashManager.shared.moveToTrash(
                        urls: urls,
                        bundleName: app.appName,
                        preCommand: preCmd
                    )
                    self.redrawIfNeeded()
                    if res.success {
                        if ConfigStore.shared.current.brewCleanupOnAppUninstall, let cask = app.cask {
                            await HomebrewService.cleanupCaskMetadata(caskName: cask)
                        }
                        self.state.setStatus("Moved \(res.trashedCount) file(s) of \(safeAppName) to Trash ✓")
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
                let safeFiles = deduplicateBatchRelatedFiles(allFiles.filter { !$0.isProtected })
                guard !safeFiles.isEmpty else {
                    self.state.setStatus("No removable files found", isError: true)
                    return
                }
                let totalBytes = safeFiles.reduce(Int64(0)) { $0 + $1.size }
                let appNames = targets.map { sanitizeDisplayName($0.appName) }.joined(separator: ", ")
                let runningCount = targets.filter(\.isRunning).count
                let runningWarn = runningCount > 0 ? "⚠ RUNNING (\(runningCount)) — " : ""
                self.requestConfirm(message: "\(runningWarn)Move \(safeFiles.count) file(s) (\(formatBytes(totalBytes))) for \(appNames) to Trash? [y/n]") { [weak controller = self] in
                    guard let self = controller else { return }
                    await self.runBusy("Removing \(targets.count) app(s)...") {
                        for app in targets {
                            AppScanner.terminateRunningAppAndWait(bundlePath: app.path.path)
                        }
                        let urls = safeFiles.map(\.url)
                        let preCmd = prepareLaunchServiceBootout(for: urls)
                        let res = TrashManager.shared.moveToTrash(
                            urls: urls,
                            bundleName: targets.count == 1 ? targets[0].appName : "Apps(\(targets.count))",
                            preCommand: preCmd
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
    }

    private func selectedOrFocusedApps() -> [AppInfo] {
        let list = state.apps
        let selected = list.filter { state.selectedAppIds.contains($0.id) && !$0.isRestricted }
        if !selected.isEmpty { return selected }
        if let idx = state.resolvedSourceIndex(forScreenRow: state.currentCursor),
           list.indices.contains(idx), !list[idx].isRestricted {
            return [list[idx]]
        }
        return []
    }

    func buildAppsRenderData(sensitivity: String) -> TabRenderData {
        if let app = state.activeAppDetail {
            let files = state.appDetailFiles
            let selSize = files.filter { state.appDetailSelectedIds.contains($0.id) }.reduce(Int64(0)) { $0 + $1.size }
            let safeAppName = sanitizeDisplayName(app.appName)
            let safeBundleId = sanitizeDisplayName(app.bundleIdentifier)
            let runningTag = app.isRunning ? " [RUNNING]" : ""
            let rows = files.map { file in
                ListRow(
                    id: file.id,
                    title: sanitizeDisplayName(file.url.lastPathComponent),
                    subtitle: sanitizeDisplayName(abbreviateHome(file.url.deletingLastPathComponent().path)),
                    rightText: formatBytes(file.size),
                    badge: file.isProtected ? "[🔒 self]" : "[\(file.category.shortTag)]",
                    badgeColor: file.isProtected ? Theme.yellow : (file.category == .application ? Theme.accentBright : Theme.cyan),
                    isSelected: state.appDetailSelectedIds.contains(file.id),
                    isProtected: file.isProtected
                )
            }
            return TabRenderData(
                leftInfo: "← \(safeAppName)\(runningTag) (\(safeBundleId)) · \(sensitivity)",
                rightInfo: "\(state.appDetailSelectedIds.count)/\(files.count) selected · \(formatBytes(selSize))",
                rows: rows,
                isLoading: state.appDetailLoading,
                loadingMsg: "Scanning files for \(safeAppName)...",
                emptyMsg: "No related files found.",
                contextTitle: "Apps · Files",
                contextualHints: [
                    ControlHint("Esc / ←", "Back to Apps list"),
                    ControlHint("Enter / Space", "Toggle file selection"),
                    ControlHint("d / Backspace", "Move selected files to Trash")
                ]
            )
        } else {
            let list = state.filteredIndices.map { state.apps[$0] }
            let totalSize = list.reduce(Int64(0)) { $0 + $1.bundleSize }
            let rows = list.map { app in
                var badgeParts: [String] = []
                var badgeColor: ANSIColor = Theme.muted
                if app.isRunning {
                    badgeParts.append("[RUNNING]")
                    badgeColor = Theme.red
                }
                if app.isRestricted {
                    badgeParts.append("[🔒]")
                    if !app.isRunning { badgeColor = Theme.yellow }
                } else if app.cask != nil {
                    badgeParts.append("[BREW]")
                    if !app.isRunning { badgeColor = Theme.orange }
                } else if app.isAppStore {
                    badgeParts.append("[MAS]")
                    if !app.isRunning { badgeColor = Theme.blue }
                }
                let ver = app.appVersion.isEmpty ? "" : "v\(sanitizeDisplayName(app.appVersion)) · "
                return ListRow(
                    id: app.id,
                    title: sanitizeDisplayName(app.appName),
                    subtitle: "\(ver)\(sanitizeDisplayName(app.bundleIdentifier))",
                    rightText: formatBytes(app.bundleSize),
                    badge: badgeParts.joined(separator: " "),
                    badgeColor: badgeColor,
                    isSelected: state.selectedAppIds.contains(app.id),
                    isProtected: app.isRestricted,
                    isDrillable: true
                )
            }
            let countLabel = state.filterQuery.isEmpty ? "\(list.count) apps" : "\(list.count)/\(state.apps.count) apps"
            return TabRenderData(
                leftInfo: "\(countLabel) · Mode: \(sensitivity)",
                rightInfo: "Total: \(formatBytes(totalSize))",
                rows: rows,
                isLoading: state.appsLoading,
                loadingMsg: "Scanning installed applications...",
                emptyMsg: !state.filterQuery.isEmpty ? "Nothing matches filter" : "No applications found in configured folders.",
                contextTitle: "Apps",
                contextualHints: [
                    ControlHint("/", "Filter apps"),
                    ControlHint("Enter / →", "Inspect related files"),
                    ControlHint("d / Backspace", "Uninstall selected app(s) to Trash")
                ]
            )
        }
    }
}
