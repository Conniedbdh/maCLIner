import Foundation
import MclCore
import MclTUI

extension AppController {
    func startPkgsLoad(force: Bool) {
        if state.pkgsLoading && !force { return }
        state.pkgsLoading = true
        scans.run(.pkgs) { [weak self] isCurrent in
            if force { await SystemInventoryCache.shared.invalidateUserInventory() }
            let scanned = await PKGManager.listPackages()
            guard let self, isCurrent() else { return }
            self.state.pkgs = scanned
            self.state.pkgsLoaded = true
            self.state.pkgsLoading = false
            self.clampCursor(for: .pkgs, count: self.state.activeTab == .pkgs ? self.currentVisibleRowCount() : self.state.pkgs.count)
        }
    }

    func loadPkgs(force: Bool) async {
        startPkgsLoad(force: force)
        await scans.wait(.pkgs)
    }

    func handlePkgsKey(_ key: KeyEvent) {
        if key == .char("f") || key == .char("F"), state.activePkgDetail == nil {
            let list = state.pkgs
            guard let idx = state.resolvedSourceIndex(forScreenRow: state.currentCursor),
                  list.indices.contains(idx) else { return }
            let pkg = list[idx]
            guard !pkg.isProtected else {
                state.setStatus("Blocked: [🔒 self] protected package", isError: true)
                return
            }
            let safeName = sanitizeDisplayName(pkg.displayName)
            requestConfirm(message: "Forget PKG receipt '\(safeName)' (move to Trash)? [y/n]") { [weak self] in
                guard let self else { return }
                await self.runBusy("Forgetting \(safeName)...") {
                    let res = await PKGManager.forgetPackage(pkg)
                    self.redrawIfNeeded()
                    self.state.setStatus(res.success ? "Forgot \(safeName)" : (res.error ?? "Forget failed"), isError: !res.success)
                    if res.success {
                        await SystemInventoryCache.shared.invalidateUserInventory()
                        self.state.pkgs.removeAll { $0.packageId == pkg.packageId }
                        self.clampCursor(for: .pkgs, count: self.currentVisibleRowCount())
                    }
                }
            }
        }
    }

    func togglePkgsSelectionAtCursor() {
        let cur = state.currentCursor
        if state.activePkgDetail != nil {
            let list = state.pkgBomFiles
            guard list.indices.contains(cur) else { return }
            let entry = list[cur]
            if entry.isProtected { state.setStatus("Protected path", isError: true); return }
            toggleSet(&state.pkgBomSelectedPaths, id: entry.path)
        } else {
            let list = state.pkgs
            guard let idx = state.resolvedSourceIndex(forScreenRow: cur),
                  list.indices.contains(idx) else { return }
            let pkg = list[idx]
            if pkg.isProtected { state.setStatus("Blocked: [🔒 self] protected PKG", isError: true); return }
            toggleSet(&state.selectedPkgIds, id: pkg.id)
        }
    }

    func togglePkgsSelectAll() {
        if state.activePkgDetail != nil {
            let safe = Set(state.pkgBomFiles.filter { !$0.isProtected }.map(\.path))
            state.pkgBomSelectedPaths = state.pkgBomSelectedPaths == safe ? [] : safe
        } else {
            let visible = state.filteredIndices.map { state.pkgs[$0] }
            let safeIds = Set(visible.filter { !$0.isProtected }.map(\.id))
            if !safeIds.isEmpty && safeIds.isSubset(of: state.selectedPkgIds) {
                state.selectedPkgIds.subtract(safeIds)
            } else {
                state.selectedPkgIds.formUnion(safeIds)
            }
        }
    }

    func startPkgBomScan(for pkg: PKGInfo) {
        state.pkgBomLoading = true
        scans.run(.pkgBom) { [weak self] isCurrent in
            let files = await PKGManager.loadBOMFiles(for: pkg)
            guard isCurrent() else { return }
            let entries: [PKGBomEntry] = await Task.detached(priority: .userInitiated) {
                let fm = FileManager.default
                return files.compactMap { path in
                    guard !Task.isCancelled, fm.fileExists(atPath: path) || isSymlinkAtPath(path) else { return nil }
                    let safe = TrashManager.shared.isSafeToDelete(path)
                    return PKGBomEntry(path: path, isProtected: !safe, isSelfProtected: !safe && SelfProtection.shared.isProtectedPath(path))
                }
            }.value
            guard let self, isCurrent(), self.state.activePkgDetail?.id == pkg.id else { return }
            self.state.pkgBomFiles = entries
            self.state.pkgBomSelectedPaths = Set(entries.filter { !$0.isProtected }.map(\.path))
            self.state.pkgBomLoading = false
            self.state.pkgBomCursor = entries.isEmpty ? 0 : min(self.state.pkgBomCursor, entries.count - 1)
            if entries.isEmpty { self.state.pkgBomScroll = 0 }
        }
    }

    func handlePkgsEnterOrDrillDown() {
        let cur = state.currentCursor
        if state.activePkgDetail != nil {
            toggleSelectionAtCursor()
            return
        }
        let list = state.pkgs
        guard let idx = state.resolvedSourceIndex(forScreenRow: cur),
              list.indices.contains(idx) else { return }
        let pkg = list[idx]
        state.activePkgDetail = pkg
        state.pkgBomFiles = []
        state.pkgBomSelectedPaths = []
        state.pkgBomCursor = 0
        state.pkgBomScroll = 0
        startPkgBomScan(for: pkg)
    }

    func handlePkgsDeleteAction() async {
        if let pkg = state.activePkgDetail {
            guard !pkg.isProtected else {
                state.setStatus("Blocked: [🔒 self] protected PKG", isError: true)
                return
            }
            let files = Array(state.pkgBomSelectedPaths)
            let safeName = sanitizeDisplayName(pkg.displayName)
            let promptMsg = files.isEmpty
                ? "Forget PKG receipt '\(safeName)' (move to Trash)? [y/n]"
                : "Move \(files.count) file(s) + PKG receipt '\(safeName)' to Trash? [y/n]"
            requestConfirm(message: promptMsg) { [weak self] in
                guard let self else { return }
                await self.runBusy(files.isEmpty ? "Forgetting \(safeName)..." : "Uninstalling PKG \(safeName)...") {
                    let res = files.isEmpty
                        ? await PKGManager.forgetPackage(pkg)
                        : await PKGManager.uninstallPackage(pkg, selectedFiles: files)
                    self.redrawIfNeeded()
                    let okMsg = files.isEmpty
                        ? "Forgot \(safeName) ✓"
                        : "Uninstalled \(safeName) (\(res.trashedCount) items to Trash) ✓"
                    self.state.setStatus(res.success ? okMsg : (res.error ?? "Uninstall failed"), isError: !res.success)
                    if res.success {
                        await SystemInventoryCache.shared.invalidateUserInventory()
                        self.state.pkgs.removeAll { $0.packageId == pkg.packageId }
                        if !files.isEmpty {
                            self.state.appsLoaded = false
                            self.state.orphansLoaded = false
                            self.state.servicesLoaded = false
                        }
                        self.exitDrillDown()
                        self.clampCursor(for: .pkgs, count: self.currentVisibleRowCount())
                    }
                }
            }
        } else {
            let targets = selectedOrFocusedPkgs()
            guard !targets.isEmpty else {
                if let idx = state.resolvedSourceIndex(forScreenRow: state.currentCursor),
                   state.pkgs.indices.contains(idx),
                   state.pkgs[idx].isProtected {
                    state.setStatus("Blocked: [🔒 self] protected PKG", isError: true)
                }
                return
            }
            await runBusy("Preparing uninstall for \(targets.count) PKG(s)...") {
                async let appleTask = SystemInventoryCache.shared.appleBOMIndex()
                async let thirdPartyTask = SystemInventoryCache.shared.thirdPartyBOMIndex()
                let (applePaths, thirdPartyIndex) = await (appleTask, thirdPartyTask)
                var remainingThirdPartyIndex = thirdPartyIndex
                let targetIds = Set(targets.map(\.packageId))

                var pkgFiles: [(pkg: PKGInfo, existingFiles: [String])] = []
                var totalFiles = 0
                var keptSharedKeys = Set<String>()
                for pkg in targets {
                    let bom = await PKGManager.loadBOMFiles(for: pkg)
                    let existing: [String] = await Task.detached(priority: .userInitiated) {
                        let fm = FileManager.default
                        return bom.filter { (fm.fileExists(atPath: $0) || isSymlinkAtPath($0)) && TrashManager.shared.isSafeToDelete($0) }
                    }.value
                    let (unshared, _) = PKGManager.filterUnsharedFiles(
                        existing,
                        excludingPackageId: pkg.packageId,
                        sharedBOMIndex: remainingThirdPartyIndex,
                        appleBOMPaths: applePaths
                    )
                    for file in existing {
                        let key = PKGManager.canonicalBOMPathKey(file)
                        if applePaths.contains(key)
                            || thirdPartyIndex[key]?.contains(where: { !targetIds.contains($0) }) == true {
                            keptSharedKeys.insert(key)
                        }
                        remainingThirdPartyIndex[key]?.remove(pkg.packageId)
                    }
                    totalFiles += unshared.count
                    pkgFiles.append((pkg, unshared))
                }
                let names = targets.map(\.displayName).joined(separator: ", ")
                let sharedNote = keptSharedKeys.isEmpty ? "" : " (\(keptSharedKeys.count) shared kept)"
                let promptMsg = totalFiles > 0
                    ? "Move \(totalFiles) file(s)\(sharedNote) + PKG receipt(s) (\(names)) to Trash? [y/n]"
                    : "No unshared files to remove\(sharedNote). Forget PKG receipt(s) (\(names)) to Trash? [y/n]"
                self.requestConfirm(message: promptMsg) { [weak controller = self] in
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
                                await SystemInventoryCache.shared.invalidateUserInventory()
                            } else {
                                lastErr = res.error
                            }
                        }
                        self.redrawIfNeeded()
                        self.state.selectedPkgIds.removeAll()
                        self.clampCursor(for: .pkgs, count: self.currentVisibleRowCount())
                        if okCount > 0 {
                            self.state.appsLoaded = false
                            self.state.orphansLoaded = false
                            self.state.servicesLoaded = false
                            self.state.setStatus("Uninstalled \(okCount)/\(targets.count) PKG(s) to Trash ✓")
                        } else {
                            self.state.setStatus(lastErr ?? "PKG uninstall failed", isError: true)
                        }
                    }
                }
            }
        }
    }

    private func selectedOrFocusedPkgs() -> [PKGInfo] {
        let list = state.pkgs
        let selected = list.filter { state.selectedPkgIds.contains($0.id) && !$0.isProtected }
        if !selected.isEmpty { return selected }
        if let idx = state.resolvedSourceIndex(forScreenRow: state.currentCursor),
           list.indices.contains(idx), !list[idx].isProtected {
            return [list[idx]]
        }
        return []
    }

    func buildPkgsRenderData(visibleRange: Range<Int>) -> TabRenderData {
        if let pkg = state.activePkgDetail {
            let files = state.pkgBomFiles
            let rows = sliceForViewport(files, range: visibleRange).map { entry in
                let badge = entry.isProtected ? (entry.isSelfProtected ? "[🔒 self]" : "[🔒 sys]") : "[BOM]"
                return ListRow(
                    id: entry.path,
                    title: sanitizeDisplayName(URL(fileURLWithPath: entry.path).lastPathComponent),
                    subtitle: sanitizeDisplayName(abbreviateHome(entry.path)),
                    rightText: "",
                    badge: badge,
                    badgeColor: entry.isProtected ? Theme.yellow : Theme.cyan,
                    isSelected: state.pkgBomSelectedPaths.contains(entry.path),
                    isProtected: entry.isProtected
                )
            }
            return TabRenderData(
                leftInfo: "← PKG BOM: \(sanitizeDisplayName(pkg.displayName)) (\(sanitizeDisplayName(pkg.packageId)))",
                rightInfo: "\(state.pkgBomSelectedPaths.count)/\(files.count) existing files",
                rows: rows,
                isLoading: state.pkgBomLoading,
                loadingMsg: "Reading BOM files for \(sanitizeDisplayName(pkg.displayName))...",
                emptyMsg: "No existing files on disk (press Esc, then 'f' to forget receipt).",
                contextTitle: "PKGs · BOM",
                contextualHints: [
                    ControlHint("Esc / ←", "Back to PKGs list"),
                    ControlHint("Enter / Space", "Toggle file selection"),
                    ControlHint("d / Backspace", "Uninstall selected files + receipt")
                ]
            )
        } else {
            let indices = state.filteredIndices
            let rows = sliceForViewport(indices, range: visibleRange).map { idx -> ListRow in
                let pkg = state.pkgs[idx]
                let ver = pkg.version.isEmpty ? "" : "v\(sanitizeDisplayName(pkg.version)) · "
                let dateStr = pkg.installDate.map { formatRelativeDate($0) + " · " } ?? ""
                let right = pkg.totalSizeFromBOM > 0 ? formatBytes(pkg.totalSizeFromBOM) : "\(pkg.totalFilesInBOM) files"
                return ListRow(
                    id: pkg.id,
                    title: sanitizeDisplayName(pkg.displayName),
                    subtitle: "\(ver)\(dateStr)\(sanitizeDisplayName(pkg.packageId))",
                    rightText: right,
                    badge: pkg.isProtected ? "[🔒 self]" : "[PKG]",
                    badgeColor: pkg.isProtected ? Theme.yellow : Theme.blue,
                    isSelected: state.selectedPkgIds.contains(pkg.id),
                    isProtected: pkg.isProtected,
                    isDrillable: true
                )
            }
            let countLabel = state.filterQuery.isEmpty
                ? "\(indices.count) installed PKG receipt(s)"
                : "\(indices.count)/\(state.pkgs.count) PKG receipt(s)"
            return TabRenderData(
                leftInfo: countLabel,
                rightInfo: "",
                rows: rows,
                isLoading: state.pkgsLoading,
                loadingMsg: "Loading macOS package receipts...",
                emptyMsg: !state.filterQuery.isEmpty ? "Nothing matches filter" : "No third-party PKG receipts found.",
                contextTitle: "PKGs",
                contextualHints: [
                    ControlHint("/", "Filter PKG receipts"),
                    ControlHint("Enter / →", "Inspect BOM files"),
                    ControlHint("f", "Forget PKG receipt only"),
                    ControlHint("d / Backspace", "Uninstall files & receipt to Trash")
                ]
            )
        }
    }
}
