import Foundation
import MclCore
import MclTUI

extension AppController {
    func startAppsLoad(force: Bool) {
        if state.appsLoading && !force { return }
        state.appsLoading = true
        scans.run(.apps) { [weak self] isCurrent in
            if force { await SystemInventoryCache.shared.invalidateUserInventory() }
            let scanned = await AppScanner.scanApps()
            guard let self, isCurrent() else { return }
            self.state.apps = scanned
            self.state.appsLoaded = true
            self.state.appsLoading = false
            self.clampCursor(for: .apps, count: self.state.activeTab == .apps ? self.currentVisibleRowCount() : self.state.apps.count)
        }
    }

    func loadApps(force: Bool) async {
        startAppsLoad(force: force)
        await scans.wait(.apps)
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

    func startAppDetailScan(for app: AppInfo, force: Bool = false) {
        let appsSnapshot = state.apps
        state.appDetailLoading = true
        scans.run(.appDetail) { [weak self] isCurrent in
            if force { await SystemInventoryCache.shared.invalidateUserInventory() }
            let steamGames = await SystemInventoryCache.shared.steamGames()
            guard isCurrent() else { return }
            let files: [AppRelatedFile] = await Task.detached(priority: .userInitiated) {
                let fetcher = AppPathsFetcher(appInfo: app, allApps: appsSnapshot, steamGames: steamGames)
                return await fetcher.findRelatedFiles()
            }.value
            guard let self, isCurrent(), self.state.activeAppDetail?.id == app.id else { return }
            self.state.appDetailFiles = files
            self.state.appDetailSelectedIds = Set(files.filter { !$0.isProtected }.map(\.id))
            self.state.appDetailLoading = false
            self.state.appDetailCursor = files.isEmpty ? 0 : min(self.state.appDetailCursor, files.count - 1)
            if files.isEmpty { self.state.appDetailScroll = 0 }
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
        startAppDetailScan(for: app)
    }

    func handleAppsDeleteAction() {
        if let app = state.activeAppDetail {
            let selectedFiles = deduplicateBatchRelatedFiles(
                state.appDetailFiles.filter { state.appDetailSelectedIds.contains($0.id) && !$0.isProtected }
            )
            guard !selectedFiles.isEmpty else { state.setStatus("No files selected", isError: true); return }
            let removingAppBundle = containsApplicationBundle(selectedFiles)
            let totalSize = selectedFiles.reduce(Int64(0)) { $0 + $1.size }
            let safeAppName = sanitizeDisplayName(app.appName)
            let runningWarn = (removingAppBundle && app.isRunning) ? "⚠ RUNNING (\(safeAppName)) — " : ""
            requestConfirm(message: "\(runningWarn)Move \(selectedFiles.count) file(s) (\(formatBytes(totalSize))) to Trash? [y/n]") { [weak self] in
                guard let self else { return }
                self.runBusy("Moving \(safeAppName) files to Trash...") {
                    let urls = selectedFiles.map(\.url)
                    let hasReceipts = urls.contains {
                        let lower = $0.path.lowercased()
                        return lower.hasPrefix("/private/var/db/receipts/") || lower.hasPrefix("/var/db/receipts/")
                    }
                    let appPath = app.path.path
                    let appName = app.appName
                    let res = await Task.detached(priority: .userInitiated) {
                        if removingAppBundle {
                            AppScanner.terminateRunningAppAndWait(bundlePath: appPath)
                        }
                        let preCmd = prepareLaunchServiceBootout(for: urls)
                        return TrashManager.shared.moveToTrash(
                            urls: urls,
                            bundleName: appName,
                            preCommand: preCmd,
                            allowThirdPartyPkgReceipts: hasReceipts
                        )
                    }.value
                    self.redrawIfNeeded()
                    let trashedKeys = Set(res.trashedURLs.map { $0.standardizedFileURL.path.lowercased() })
                    if !trashedKeys.isEmpty {
                        await SystemInventoryCache.shared.invalidateUserInventory()
                        self.state.orphansLoaded = false
                        self.state.servicesLoaded = false
                        if hasReceipts { self.state.pkgsLoaded = false }
                    }
                    guard !Task.isCancelled && !self.terminal.shouldTerminate() else { return }
                    if removingAppBundle {
                        let appBundleRemoved = res.success || trashedKeys.contains(app.path.standardizedFileURL.path.lowercased())
                        if appBundleRemoved {
                            if ConfigStore.shared.current.brewCleanupOnAppUninstall, let cask = app.cask {
                                await HomebrewService.cleanupCaskMetadata(caskName: cask)
                            }
                            self.state.pkgsLoaded = false
                            if app.cask != nil { self.state.brewLoaded = false }
                            self.state.selectedAppIds.remove(app.id)
                            if res.success {
                                self.state.setStatus("Moved \(res.trashedCount) file(s) of \(safeAppName) to Trash ✓")
                            } else {
                                self.state.setStatus("Moved \(res.trashedCount) file(s); failed: \(res.error ?? "Trash error")", isError: true)
                            }
                            self.exitDrillDown()
                            guard !Task.isCancelled && !self.terminal.shouldTerminate() else { return }
                            await self.loadApps(force: true)
                        } else {
                            self.state.setStatus(res.error ?? "Trash failed", isError: true)
                        }
                    } else {
                        if !trashedKeys.isEmpty {
                            self.state.appDetailFiles.removeAll { trashedKeys.contains($0.url.standardizedFileURL.path.lowercased()) }
                            self.state.appDetailSelectedIds = self.state.appDetailSelectedIds.filter { id in
                                self.state.appDetailFiles.contains(where: { $0.id == id })
                            }
                            let count = self.state.appDetailFiles.count
                            self.state.appDetailCursor = count == 0 ? 0 : min(self.state.appDetailCursor, count - 1)
                        }
                        if res.success {
                            self.state.setStatus("Moved \(res.trashedCount) file(s) of \(safeAppName) to Trash ✓")
                        } else if res.trashedCount > 0 {
                            self.state.setStatus("Moved \(res.trashedCount)/\(selectedFiles.count) file(s); failed: \(res.error ?? "Trash error")", isError: true)
                        } else {
                            self.state.setStatus(res.error ?? "Trash failed", isError: true)
                        }
                    }
                }
            }
        } else {
            let targets = selectedOrFocusedApps()
            guard !targets.isEmpty else { return }
            let appsSnapshot = state.apps
            runBusy("Scanning related files for \(targets.count) app(s)...") {
                let steamGames = await SystemInventoryCache.shared.steamGames()
                guard !Task.isCancelled && !self.terminal.shouldTerminate() else { return }
                let allFiles: [AppRelatedFile] = await Task.detached(priority: .userInitiated) {
                    var collected: [AppRelatedFile] = []
                    for app in targets {
                        if Task.isCancelled { break }
                        let fetcher = AppPathsFetcher(appInfo: app, allApps: appsSnapshot, steamGames: steamGames)
                        collected.append(contentsOf: await fetcher.findRelatedFiles())
                    }
                    return collected
                }.value
                guard !Task.isCancelled && !self.terminal.shouldTerminate() else { return }
                let safeFiles = deduplicateBatchRelatedFiles(allFiles.filter { !$0.isProtected })
                guard !safeFiles.isEmpty else {
                    self.state.setStatus("No removable files found", isError: true)
                    return
                }
                let totalBytes = safeFiles.reduce(Int64(0)) { $0 + $1.size }
                let appLabel: String
                if targets.count > 3 {
                    appLabel = "\(targets.count) apps"
                } else {
                    let joined = targets.map { sanitizeDisplayName($0.appName) }.joined(separator: ", ")
                    appLabel = joined.count > 36 ? String(joined.prefix(35)) + "…" : joined
                }
                let runningCount = targets.filter(\.isRunning).count
                let runningWarn = runningCount > 0 ? "⚠ RUNNING (\(runningCount)) — " : ""
                self.requestConfirm(message: "\(runningWarn)Move \(safeFiles.count) file(s) (\(formatBytes(totalBytes))) for \(appLabel) to Trash? [y/n]") { [weak controller = self] in
                    guard let self = controller else { return }
                    self.runBusy("Removing \(targets.count) app(s)...") {
                        let urls = safeFiles.map(\.url)
                        let hasReceipts = urls.contains {
                            let lower = $0.path.lowercased()
                            return lower.hasPrefix("/private/var/db/receipts/") || lower.hasPrefix("/var/db/receipts/")
                        }
                        let bundlePaths = targets.map(\.path.path)
                        let bundleName = targets.count == 1 ? targets[0].appName : "Apps(\(targets.count))"
                        let res = await Task.detached(priority: .userInitiated) {
                            for path in bundlePaths {
                                AppScanner.terminateRunningAppAndWait(bundlePath: path)
                            }
                            let preCmd = prepareLaunchServiceBootout(for: urls)
                            return TrashManager.shared.moveToTrash(
                                urls: urls,
                                bundleName: bundleName,
                                preCommand: preCmd,
                                allowThirdPartyPkgReceipts: hasReceipts
                            )
                        }.value
                        self.redrawIfNeeded()
                        if res.success || res.trashedCount > 0 {
                            let trashedKeys = Set(res.trashedURLs.map { $0.standardizedFileURL.path.lowercased() })
                            if ConfigStore.shared.current.brewCleanupOnAppUninstall {
                                for app in targets where trashedKeys.contains(app.path.standardizedFileURL.path.lowercased()) {
                                    if Task.isCancelled || self.terminal.shouldTerminate() { break }
                                    if let cask = app.cask { await HomebrewService.cleanupCaskMetadata(caskName: cask) }
                                }
                            }
                            await SystemInventoryCache.shared.invalidateUserInventory()
                            self.state.orphansLoaded = false
                            self.state.servicesLoaded = false
                            self.state.pkgsLoaded = false
                            if targets.contains(where: { $0.cask != nil }) { self.state.brewLoaded = false }
                            self.state.selectedAppIds.removeAll()
                            if res.success {
                                self.state.setStatus("Moved \(res.trashedCount) file(s) to Trash ✓")
                            } else {
                                self.state.setStatus("Moved \(res.trashedCount) file(s); failed: \(res.error ?? "Trash error")", isError: true)
                            }
                            guard !Task.isCancelled && !self.terminal.shouldTerminate() else { return }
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

    func buildAppsRenderData(visibleRange: Range<Int>) -> TabRenderData {
        if let app = state.activeAppDetail {
            let files = state.appDetailFiles
            let selSize = files.filter { state.appDetailSelectedIds.contains($0.id) }.reduce(Int64(0)) { $0 + $1.size }
            let safeAppName = sanitizeDisplayName(app.appName)
            let safeBundleId = sanitizeDisplayName(app.bundleIdentifier)
            let runningTag = app.isRunning ? " [RUNNING]" : ""
            let rows = sliceForViewport(files, range: visibleRange).map { file in
                let protBadge = file.isSelfProtected ? "[🔒 self]" : "[🔒 sys]"
                let dirPart = abbreviateHome(file.url.deletingLastPathComponent().path)
                let sub = file.matchReason.map { "\(dirPart) · \($0)" } ?? dirPart
                return ListRow(
                    id: file.id,
                    title: sanitizeDisplayName(file.url.lastPathComponent),
                    subtitle: sanitizeDisplayName(sub),
                    rightText: formatBytes(file.size),
                    badge: file.isProtected ? protBadge : "[\(file.category.shortTag)]",
                    badgeColor: file.isProtected ? Theme.yellow : (file.category == .application ? Theme.accentBright : Theme.cyan),
                    isSelected: state.appDetailSelectedIds.contains(file.id),
                    isProtected: file.isProtected
                )
            }
            return TabRenderData(
                leftInfo: "← \(safeAppName)\(runningTag) (\(safeBundleId))",
                rightInfo: "\(state.appDetailSelectedIds.count)/\(files.count) selected · \(formatBytes(selSize))",
                rows: rows,
                isLoading: state.appDetailLoading,
                loadingMsg: "Scanning files for \(safeAppName)...",
                emptyMsg: "No related files found.",
                contextTitle: "Apps · Files",
                contextualHints: [
                    ControlHint("Esc / ←", "Back to Apps list"),
                    ControlHint("Enter / Space", "Toggle file selection"),
                    ControlHint("d", "Move selected files to Trash")
                ]
            )
        } else {
            let indices = state.filteredIndices
            let totalSize = indices.reduce(Int64(0)) { $0 + state.apps[$1].bundleSize }
            let rows = sliceForViewport(indices, range: visibleRange).map { idx -> ListRow in
                let app = state.apps[idx]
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
            let countLabel = state.filterQuery.isEmpty ? "\(indices.count) apps" : "\(indices.count)/\(state.apps.count) apps"
            return TabRenderData(
                leftInfo: countLabel,
                rightInfo: "Total: \(formatBytes(totalSize))",
                rows: rows,
                isLoading: state.appsLoading,
                loadingMsg: "Scanning installed applications...",
                emptyMsg: !state.filterQuery.isEmpty ? "Nothing matches filter" : "No applications found in configured folders.",
                contextTitle: "Apps",
                contextualHints: [
                    ControlHint("/", "Filter apps"),
                    ControlHint("Enter / →", "Inspect related files"),
                    ControlHint("d", "Uninstall selected app(s) to Trash")
                ]
            )
        }
    }
}
