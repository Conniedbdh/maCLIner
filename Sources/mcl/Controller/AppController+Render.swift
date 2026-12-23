import Foundation
import MclCore
import MclTUI

extension AppController {
    struct TabRenderData {
        let leftInfo: String
        let rightInfo: String
        let rows: [ListRow]
        let isLoading: Bool
        let loadingMsg: String
        let emptyMsg: String
        let contextTitle: String
        let contextualHints: [ControlHint]
    }

    private static let globalControlHints: [ControlHint] = [
        ControlHint("Tab / Shift+Tab", "Switch tabs"),
        ControlHint("↑↓ / j k", "Move cursor"),
        ControlHint("Space", "Toggle selection"),
        ControlHint("a", "Select / deselect all safe items"),
        ControlHint("r", "Refresh current tab"),
        ControlHint("s", "Open Settings"),
        ControlHint("h", "Open / close Controls menu"),
        ControlHint("q", "Back / Quit")
    ]

    func currentSubTabs() -> (tabs: [String], activeIndex: Int)? {
        switch state.activeTab {
        case .homebrew:
            guard state.brewInstalled else { return nil }
            switch state.brewSubTab {
            case .installed:
                return ([BrewSubTab.installed.title, BrewSubTab.taps.title, BrewSubTab.maintenance.title], 0)
            case .taps:
                return ([BrewSubTab.installed.title, BrewSubTab.taps.title, BrewSubTab.maintenance.title], 1)
            case .maintenance:
                return ([BrewSubTab.installed.title, BrewSubTab.taps.title, BrewSubTab.maintenance.title], 2)
            case .catalog:
                return ([BrewSubTab.installed.title, BrewSubTab.taps.title, BrewSubTab.maintenance.title, BrewSubTab.catalog.title], 3)
            }
        case .dev:
            return (DevSubMode.allCases.map(\.title), state.devMode.rawValue)
        default:
            return nil
        }
    }

    func listGeometry(for terminalHeight: Int) -> (y: Int, height: Int) {
        if currentSubTabs() != nil {
            return (y: 6, height: max(3, terminalHeight - 7))
        }
        return (y: 4, height: max(3, terminalHeight - 5))
    }

    func currentVisibleRowCount() -> Int {
        switch state.activeTab {
        case .apps:
            return state.activeAppDetail != nil ? state.appDetailFiles.count : state.filteredIndices.count
        case .homebrew:
            switch state.brewSubTab {
            case .installed: return state.filteredIndices.count
            case .catalog: return state.brewCatalogResults.count
            case .taps: return state.brewTaps.count
            case .maintenance: return AppStateModel.maintenanceActions.count
            }
        case .orphaned, .dev, .plugins, .services:
            return state.filteredIndices.count
        case .pkgs:
            return state.activePkgDetail != nil ? state.pkgBomFiles.count : state.filteredIndices.count
        }
    }

    func sliceForViewport<T>(_ items: [T], range: Range<Int>) -> ArraySlice<T> {
        guard !items.isEmpty, range.lowerBound < items.count else { return [] }
        let lo = max(0, range.lowerBound)
        let hi = min(items.count, range.upperBound)
        guard lo < hi else { return [] }
        return items[lo..<hi]
    }

    func render(forceFull: Bool) {
        let size = terminal.currentSize()
        let buf = ScreenBuffer(width: size.width, height: size.height)

        TUIWidgets.drawTopBar(
            into: buf,
            tabs: MclTab.titles,
            activeIndex: state.activeTab.rawValue,
            fda: state.fdaStatus,
            version: MclMeta.version
        )

        let subTabs = currentSubTabs()
        let geom = listGeometry(for: size.height)
        let listY = geom.y
        let listH = geom.height

        let totalCount = currentVisibleRowCount()
        let clampedCursor = totalCount == 0 ? 0 : min(state.currentCursor, totalCount - 1)
        let adjustedScroll = TUIWidgets.adjustScroll(cursor: clampedCursor, scrollOffset: state.currentScroll, viewportHeight: listH, totalCount: totalCount)
        let visibleRange = adjustedScroll ..< min(totalCount, adjustedScroll + listH)

        let tabData = buildTabRenderData(visibleRange: visibleRange)

        var nextY = 2
        if let subTabs {
            TUIWidgets.drawSubTabBar(into: buf, y: nextY, tabs: subTabs.tabs, activeIndex: subTabs.activeIndex)
            nextY += 1
            buf.write(x: 0, y: nextY, text: String(repeating: "─", count: size.width), style: CellStyle(fg: Theme.border))
            nextY += 1
        }

        // Inline input overrides sub-header if searching brew / adding tap / filtering list
        let inputDisplay: String
        let isInputActive: Bool
        var effectiveLeftInfo = tabData.leftInfo
        if state.activeInput == .brewSearch {
            inputDisplay = "brew search: \(sanitizeDisplayName(state.inputDraft))"
            isInputActive = true
        } else if state.activeInput == .brewAddTap {
            inputDisplay = "brew tap: \(sanitizeDisplayName(state.inputDraft))"
            isInputActive = true
        } else if state.isSearchInputActive {
            inputDisplay = "Filter: /\(sanitizeDisplayName(state.filterQuery))"
            isInputActive = true
        } else {
            inputDisplay = ""
            isInputActive = false
            if !state.filterQuery.isEmpty && state.isFilterSupportedInCurrentView {
                effectiveLeftInfo = "Filter: /\(sanitizeDisplayName(state.filterQuery)) (Esc clear) · \(tabData.leftInfo)"
            }
        }

        // Sub-header / active view info / inline input
        TUIWidgets.drawSubHeader(
            into: buf,
            y: nextY,
            leftInfo: effectiveLeftInfo,
            inputText: inputDisplay,
            isInputActive: isInputActive,
            rightInfo: tabData.rightInfo
        )
        nextY += 1
        // Divider before list
        buf.write(x: 0, y: nextY, text: String(repeating: "─", count: size.width), style: CellStyle(fg: Theme.border))

        TUIWidgets.drawVirtualList(
            into: buf,
            y: listY,
            height: listH,
            rows: tabData.rows,
            totalCount: totalCount,
            cursor: clampedCursor,
            scrollOffset: adjustedScroll,
            emptyMessage: tabData.emptyMsg,
            isLoading: tabData.isLoading,
            loadingMessage: tabData.loadingMsg,
            tick: tick
        )

        // Overlay Brew detail modal if open
        if state.activeTab == .homebrew, let pkg = state.activeBrewDetail {
            drawBrewDetailModal(into: buf, pkg: pkg)
        }

        // Overlay Settings modal if open
        if state.showSettings {
            TUIWidgets.drawSettingsModal(
                into: buf,
                config: ConfigStore.shared.current,
                selectedRow: state.settingsCursor,
                configPath: ConfigStore.shared.configFileURL.path,
                addingFolder: state.activeInput == .settingsAddFolder,
                folderDraft: state.inputDraft
            )
        }

        // Overlay Controls / Help modal if open
        if state.showHelp {
            TUIWidgets.drawHelpModal(
                into: buf,
                contextTitle: tabData.contextTitle,
                contextualHints: tabData.contextualHints,
                globalHints: Self.globalControlHints
            )
        }

        TUIWidgets.drawBottomBar(
            into: buf,
            confirm: state.pendingConfirm?.prompt,
            statusMessage: state.statusMessage,
            statusIsError: state.statusIsError,
            isBusy: state.isBusy,
            busyText: state.busyText,
            tick: tick,
            showBusySpinner: state.activeTab != .homebrew
        )

        renderer.flush(buf, to: terminal, forceFull: forceFull)
    }

    private func buildTabRenderData(visibleRange: Range<Int>) -> TabRenderData {
        let sensitivity = ConfigStore.shared.current.searchSensitivity.displayName
        switch state.activeTab {
        case .apps: return buildAppsRenderData(sensitivity: sensitivity, visibleRange: visibleRange)
        case .homebrew: return buildHomebrewRenderData(visibleRange: visibleRange)
        case .orphaned: return buildOrphanedRenderData(sensitivity: sensitivity, visibleRange: visibleRange)
        case .dev: return buildDevRenderData(sensitivity: sensitivity, visibleRange: visibleRange)
        case .plugins: return buildPluginsRenderData(visibleRange: visibleRange)
        case .pkgs: return buildPkgsRenderData(visibleRange: visibleRange)
        case .services: return buildServicesRenderData(visibleRange: visibleRange)
        }
    }

    private func drawBrewDetailModal(into buf: ScreenBuffer, pkg: BrewPackage) {
        let boxW = min(buf.width - 6, 76)
        let boxH = min(buf.height - 6, 16)
        guard boxW >= 40, boxH >= 10 else { return }
        let x = (buf.width - boxW) / 2
        let y = (buf.height - boxH) / 2
        let bg = Theme.surfaceBg

        buf.drawBox(
            x: x, y: y, w: boxW, h: boxH,
            title: "\(sanitizeDisplayName(pkg.name)) (\(pkg.isCask ? "Cask" : "Formula"))",
            style: CellStyle(fg: Theme.cyan, bg: bg),
            bgStyle: CellStyle(fg: Theme.white, bg: bg)
        )

        var row = y + 2
        func line(_ k: String, _ v: String, color: ANSIColor = Theme.white) {
            guard row < y + boxH - 2, !v.isEmpty else { return }
            let kw = buf.write(x: x + 2, y: row, text: "\(k): ", style: CellStyle(fg: Theme.muted, bg: bg, bold: true))
            buf.write(x: x + 2 + kw, y: row, text: sanitizeDisplayName(v), style: CellStyle(fg: color, bg: bg), maxWidth: boxW - 4 - kw)
            row += 1
        }

        line("Version", pkg.isOutdated ? "\(pkg.installedVersion) → \(pkg.latestVersion) (outdated)" : pkg.installedVersion, color: pkg.isOutdated ? Theme.orange : Theme.accentBright)
        line("Tap", pkg.tap)
        line("Homepage", pkg.homepage, color: Theme.blue)
        line("Description", pkg.description)
        if !pkg.dependencies.isEmpty {
            line("Dependencies", pkg.dependencies.joined(separator: ", "), color: Theme.cyan)
        }
        if pkg.isSelfProtected {
            line("Protection", "[🔒 self] Cannot be uninstalled from macCLIner", color: Theme.yellow)
        }
        if let caveats = pkg.caveats, !caveats.isEmpty {
            line("Caveats", caveats.replacingOccurrences(of: "\n", with: " "), color: Theme.yellow)
        }

        buf.write(x: x + 2, y: y + boxH - 2, text: "\"Esc\" / \"←\" Close", style: CellStyle(fg: Theme.white, bg: bg), maxWidth: boxW - 4)
    }
}
