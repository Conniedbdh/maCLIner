import Foundation
import MclCore
import MclTUI

extension AppController {
    func loadPkgs(force: Bool) async {
        guard !state.pkgsLoading else { return }
        state.pkgsLoading = true
        state.pkgs = await PKGManager.listPackages()
        state.pkgsLoaded = true
        state.pkgsLoading = false
        clampCursor(for: .pkgs, count: state.activeTab == .pkgs ? currentVisibleRowCount() : state.pkgs.count)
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
            let path = list[cur]
            if !TrashManager.shared.isSafeToDelete(path) { state.setStatus("Protected path", isError: true); return }
            toggleSet(&state.pkgBomSelectedPaths, id: path)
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
            let safe = Set(state.pkgBomFiles.filter { TrashManager.shared.isSafeToDelete($0) })
            state.pkgBomSelectedPaths = state.pkgBomSelectedPaths == safe ? [] : safe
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
        state.pkgBomLoading = true
        Task {
            let files = await PKGManager.loadBOMFiles(for: pkg)
            guard self.state.activePkgDetail?.id == pkg.id else { return }
            let existing = files.filter { FileManager.default.fileExists(atPath: $0) }
            self.state.pkgBomFiles = existing
            self.state.pkgBomSelectedPaths = Set(existing.filter { TrashManager.shared.isSafeToDelete($0) })
            self.state.pkgBomLoading = false
        }
    }

    func handlePkgsDeleteAction() async {
        if let pkg = state.activePkgDetail {
            let files = Array(state.pkgBomSelectedPaths)
            requestConfirm(message: "Move \(files.count) file(s) + PKG receipt '\(pkg.displayName)' to Trash? [y/n]") { [weak self] in
                guard let self else { return }
                await self.runBusy("Uninstalling PKG \(pkg.displayName)...") {
                    let res = await PKGManager.uninstallPackage(pkg, selectedFiles: files)
                    self.redrawIfNeeded()
                    self.state.setStatus(res.success ? "Uninstalled \(pkg.displayName) (\(res.trashedCount) items to Trash) ✓" : (res.error ?? "Uninstall failed"), isError: !res.success)
                    if res.success {
                        self.state.pkgs.removeAll { $0.packageId == pkg.packageId }
                        self.exitDrillDown()
                        self.clampCursor(for: .pkgs, count: self.currentVisibleRowCount())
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
                            } else {
                                lastErr = res.error
                            }
                        }
                        self.redrawIfNeeded()
                        self.state.selectedPkgIds.removeAll()
                        self.clampCursor(for: .pkgs, count: self.currentVisibleRowCount())
                        if okCount > 0 {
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

    func buildPkgsRenderData() -> TabRenderData {
        if let pkg = state.activePkgDetail {
            let files = state.pkgBomFiles
            let rows = files.map { path in
                let safe = TrashManager.shared.isSafeToDelete(path)
                return ListRow(
                    id: path,
                    title: sanitizeDisplayName(URL(fileURLWithPath: path).lastPathComponent),
                    subtitle: sanitizeDisplayName(abbreviateHome(path)),
                    rightText: "",
                    badge: safe ? "[BOM]" : "[🔒]",
                    badgeColor: safe ? Theme.cyan : Theme.yellow,
                    isSelected: state.pkgBomSelectedPaths.contains(path),
                    isProtected: !safe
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
            let list = state.filteredIndices.map { state.pkgs[$0] }
            let rows = list.map { pkg in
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
                ? "\(list.count) installed PKG receipt(s)"
                : "\(list.count)/\(state.pkgs.count) PKG receipt(s)"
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
