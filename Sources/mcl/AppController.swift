import Foundation
import Darwin
import MclCore
import MclTUI

enum ScanScope: Hashable {
    case apps, appDetail, orphans, dev, plugins, pkgs, pkgBom, services, homebrew, homebrewMaintenance
}

@MainActor
final class ScanTasks {
    private var tasks: [ScanScope: Task<Void, Never>] = [:]
    private var generations: [ScanScope: UInt64] = [:]
    var onStateChange: (@MainActor () -> Void)?

    func run(_ scope: ScanScope, work: @escaping @MainActor (_ isCurrent: @escaping @MainActor () -> Bool) async -> Void) {
        tasks[scope]?.cancel()
        let gen = (generations[scope] ?? 0) &+ 1
        generations[scope] = gen
        tasks[scope] = Task { [weak self] in
            defer {
                if let self, self.generations[scope] == gen { self.tasks[scope] = nil }
                self?.onStateChange?()
            }
            let isCurrent: @MainActor () -> Bool = { [weak self] in
                guard let self else { return false }
                return !Task.isCancelled && self.generations[scope] == gen
            }
            await work(isCurrent)
        }
    }

    func cancel(_ scope: ScanScope) {
        tasks[scope]?.cancel()
        tasks[scope] = nil
        generations[scope] = (generations[scope] ?? 0) &+ 1
    }

    func wait(_ scope: ScanScope) async {
        await tasks[scope]?.value
    }
}

@MainActor
final class AppController {
    let terminal = Terminal.shared
    let renderer = ScreenRenderer()
    let state = AppStateModel()
    let scans = ScanTasks()
    var shouldQuit = false
    var tick = 0
    var needsRender = true

    func run() async {
        terminal.enterRawMode()
        defer { terminal.exitRawMode() }

        scans.onStateChange = { [weak self] in
            self?.needsRender = true
        }

        if !state.fdaStatus.hasFullDiskAccess {
            state.setStatus(state.fdaStatus.hint, isError: false)
        }

        // Kick off initial Apps scan immediately
        triggerLoadForCurrentTab(force: false)

        var lastSpinnerTick = CFAbsoluteTimeGetCurrent()

        while !shouldQuit && !terminal.shouldTerminate() {
            let resized = terminal.consumeResizeFlag()
            let forceRedraw = resized || terminal.consumeFullRedraw()
            if forceRedraw {
                renderer.invalidate()
                needsRender = true
            }

            let animating = state.isBusy || state.isCurrentTabLoading
            if animating {
                let now = CFAbsoluteTimeGetCurrent()
                if now - lastSpinnerTick >= 0.1 {
                    tick &+= 1
                    lastSpinnerTick = now
                    needsRender = true
                }
            }

            if needsRender {
                render(forceFull: forceRedraw)
                needsRender = false
            }

            // Poll STDIN on a detached thread so Swift concurrency tasks keep making progress!
            let pollMs: Int32 = animating ? 50 : 120
            let key: KeyEvent? = await Task.detached(priority: .userInitiated) {
                InputReader.pollKey(timeoutMs: pollMs)
            }.value

            if let key {
                await handleKey(key)
                needsRender = true
            }
        }
    }

    // MARK: - Key Handling

    /// Maps Russian ЙЦУКЕН keyboard layout characters to their physical QWERTY hotkey equivalents.
    /// Not applied during inline text entry so Cyrillic search queries still work natively.
    private static func normalizeHotkey(_ key: KeyEvent) -> KeyEvent {
        guard case .char(let ch) = key else { return key }
        let ruToEn: [Character: Character] = [
            "й": "q", "Й": "Q",
            "ц": "w", "Ц": "W",
            "у": "e", "У": "E",
            "к": "r", "К": "R",
            "е": "t", "Е": "T",
            "н": "y", "Н": "Y",
            "г": "u", "Г": "U",
            "ш": "i", "Ш": "I",
            "щ": "o", "Щ": "O",
            "з": "p", "З": "P",
            "ф": "a", "Ф": "A",
            "ы": "s", "Ы": "S",
            "в": "d", "В": "D",
            "а": "f", "А": "F",
            "п": "g", "П": "G",
            "р": "h", "Р": "H",
            "о": "j", "О": "J",
            "л": "k", "Л": "K",
            "д": "l", "Д": "L",
            "я": "z", "Я": "Z",
            "ч": "x", "Ч": "X",
            "с": "c", "С": "C",
            "м": "v", "М": "V",
            "и": "b", "И": "B",
            "т": "n", "Т": "N",
            "ь": "m", "Ь": "M"
        ]
        if let mapped = ruToEn[ch] {
            return .char(mapped)
        }
        return key
    }

    private func handleKey(_ rawKey: KeyEvent) async {
        // 1. Inline text input & fast `/` search filter receive raw characters (Cyrillic works natively)
        if let inputMode = state.activeInput {
            await handleInlineInput(rawKey, mode: inputMode)
            return
        }
        if state.isSearchInputActive {
            handleSearchFilterInput(rawKey)
            return
        }

        // Normalize Russian layout -> QWERTY for all command hotkeys
        let key = Self.normalizeHotkey(rawKey)

        // 2. Two-step confirmation bar intercepts all keys ([y/n] / Esc / q / Ctrl+C)
        if let confirm = state.pendingConfirm {
            switch key {
            case .char("y"), .char("Y"):
                state.pendingConfirm = nil
                await confirm.onConfirm()
            case .char("n"), .char("N"), .escape, .ctrlC, .char("q"), .char("Q"):
                state.pendingConfirm = nil
                state.setStatus("Cancelled")
            default:
                break
            }
            return
        }

        // 3. Help modal overlay
        if state.showHelp {
            handleHelpKey(key)
            return
        }

        // 4. Settings modal overlay
        if state.showSettings {
            handleSettingsKey(key)
            return
        }

        // 5. Brew package detail popup
        if state.activeTab == .homebrew, state.activeBrewDetail != nil {
            if key == .escape || key == .ctrlC || key == .left || key == .char("q") || key == .char("Q") {
                state.activeBrewDetail = nil
            }
            return
        }

        // 6. Global quit / help / settings / refresh
        switch key {
        case .ctrlC:
            shouldQuit = true
            return
        case .char("q"), .char("Q"):
            if state.activeTab == .apps, state.activeAppDetail != nil {
                exitDrillDown()
            } else if state.activeTab == .pkgs, state.activePkgDetail != nil {
                exitDrillDown()
            } else {
                shouldQuit = true
            }
            return
        case .char("h"), .char("H"):
            state.showHelp = true
            return
        case .char("s"), .char("S"):
            state.showSettings = true
            state.settingsCursor = 0
            return
        case .char("r"), .char("R"):
            state.fdaStatus = FDACheck.check()
            triggerLoadForCurrentTab(force: true)
            return
        case .tab:
            let nextRaw = (state.activeTab.rawValue + 1) % MclTab.allCases.count
            switchTab(MclTab(rawValue: nextRaw) ?? .apps)
            return
        case .backTab:
            let prevRaw = (state.activeTab.rawValue - 1 + MclTab.allCases.count) % MclTab.allCases.count
            switchTab(MclTab(rawValue: prevRaw) ?? .apps)
            return
        default:
            break
        }

        // 7. Navigation & List Actions
        let count = currentVisibleRowCount()
        let viewportH = listGeometry(for: terminal.currentSize().height).height

        switch key {
        case .up, .char("k"):
            if count > 0 {
                state.currentCursor = max(0, state.currentCursor - 1)
                state.currentScroll = TUIWidgets.adjustScroll(cursor: state.currentCursor, scrollOffset: state.currentScroll, viewportHeight: viewportH, totalCount: count)
            }
        case .down, .char("j"):
            if count > 0 {
                state.currentCursor = min(count - 1, state.currentCursor + 1)
                state.currentScroll = TUIWidgets.adjustScroll(cursor: state.currentCursor, scrollOffset: state.currentScroll, viewportHeight: viewportH, totalCount: count)
            }
        case .pageUp:
            if count > 0 {
                state.currentCursor = max(0, state.currentCursor - max(1, viewportH - 1))
                state.currentScroll = TUIWidgets.adjustScroll(cursor: state.currentCursor, scrollOffset: state.currentScroll, viewportHeight: viewportH, totalCount: count)
            }
        case .pageDown:
            if count > 0 {
                state.currentCursor = min(count - 1, state.currentCursor + max(1, viewportH - 1))
                state.currentScroll = TUIWidgets.adjustScroll(cursor: state.currentCursor, scrollOffset: state.currentScroll, viewportHeight: viewportH, totalCount: count)
            }
        case .home:
            if count > 0 {
                state.currentCursor = 0
                state.currentScroll = 0
            }
        case .end:
            if count > 0 {
                state.currentCursor = count - 1
                state.currentScroll = TUIWidgets.adjustScroll(cursor: state.currentCursor, scrollOffset: state.currentScroll, viewportHeight: viewportH, totalCount: count)
            }
        case .escape:
            if state.isSearchInputActive || (!state.filterQuery.isEmpty && state.isFilterSupportedInCurrentView) {
                state.resetFilter()
                clampCursor(for: state.activeTab, count: currentVisibleRowCount())
                state.currentScroll = 0
            } else {
                exitDrillDown()
            }
        case .left:
            exitDrillDown()
        case .char("/"):
            if state.isFilterSupportedInCurrentView {
                state.isSearchInputActive = true
            }
        case .space:
            toggleSelectionAtCursor()
        case .char("a"), .char("A"):
            toggleSelectAll()
        case .enter, .right:
            await handleEnterOrDrillDown()
        case .char("d"), .char("D"), .backspace, .delete:
            await handleDeleteAction()
        default:
            await handleTabSpecificKey(key)
        }
    }

    // MARK: - Tab Switching & Dispatch

    private func switchTab(_ tab: MclTab) {
        state.resetFilter()
        state.activeTab = tab
        state.activeBrewDetail = nil
        triggerLoadForCurrentTab(force: false)
    }

    func exitDrillDown() {
        if state.activeTab == .apps, state.activeAppDetail != nil {
            scans.cancel(.appDetail)
            state.appDetailLoading = false
            state.activeAppDetail = nil
            state.appDetailFiles = []
            state.appDetailSelectedIds.removeAll()
        } else if state.activeTab == .homebrew, state.brewSubTab == .catalog {
            state.resetFilter()
            state.brewSubTab = .installed
            state.cursors[.homebrew] = 0
            state.scrolls[.homebrew] = 0
        } else if state.activeTab == .pkgs, state.activePkgDetail != nil {
            scans.cancel(.pkgBom)
            state.pkgBomLoading = false
            state.activePkgDetail = nil
            state.pkgBomFiles = []
            state.pkgBomSelectedPaths.removeAll()
        }
    }

    func triggerLoadForCurrentTab(force: Bool) {
        switch state.activeTab {
        case .apps:
            if let activeApp = state.activeAppDetail, force {
                startAppDetailScan(for: activeApp, force: true)
            } else if !state.appsLoaded || force {
                startAppsLoad(force: force)
            }
        case .homebrew:
            if !state.brewLoaded || force {
                startHomebrewLoad(force: force)
            } else if state.brewSubTab == .maintenance && !state.brewMaintenanceLoaded {
                startHomebrewMaintenanceLoad(force: false)
            }
        case .orphaned:
            if !state.orphansLoaded || force {
                startOrphansLoad(force: force)
            }
        case .dev:
            if !state.isCurrentDevSubModeLoaded || force {
                startDevSubModeLoad(force: force)
            }
        case .plugins:
            if !state.pluginsLoaded || force {
                startPluginsLoad(force: force)
            }
        case .pkgs:
            if let activePkg = state.activePkgDetail, force {
                startPkgBomScan(for: activePkg)
            } else if !state.pkgsLoaded || force {
                startPkgsLoad(force: force)
            }
        case .services:
            if !state.servicesLoaded || force {
                startServicesLoad(force: force)
            }
        }
    }

    private func handleTabSpecificKey(_ key: KeyEvent) async {
        switch state.activeTab {
        case .homebrew: await handleHomebrewKey(key)
        case .dev: await handleDevKey(key)
        case .pkgs: handlePkgsKey(key)
        case .services: await handleServicesKey(key)
        default: break
        }
    }

    func toggleSelectionAtCursor() {
        switch state.activeTab {
        case .apps: toggleAppsSelectionAtCursor()
        case .homebrew: toggleHomebrewSelectionAtCursor()
        case .orphaned: toggleOrphanedSelectionAtCursor()
        case .dev: toggleDevSelectionAtCursor()
        case .plugins: togglePluginsSelectionAtCursor()
        case .pkgs: togglePkgsSelectionAtCursor()
        case .services: toggleServicesSelectionAtCursor()
        }
    }

    private func toggleSelectAll() {
        switch state.activeTab {
        case .apps: toggleAppsSelectAll()
        case .homebrew: toggleHomebrewSelectAll()
        case .orphaned: toggleOrphanedSelectAll()
        case .dev: toggleDevSelectAll()
        case .plugins: togglePluginsSelectAll()
        case .pkgs: togglePkgsSelectAll()
        case .services: toggleServicesSelectAll()
        }
    }

    private func handleEnterOrDrillDown() async {
        switch state.activeTab {
        case .apps: handleAppsEnterOrDrillDown()
        case .homebrew: await handleHomebrewEnter()
        case .pkgs: handlePkgsEnterOrDrillDown()
        default: toggleSelectionAtCursor()
        }
    }

    private func handleDeleteAction() async {
        switch state.activeTab {
        case .apps: await handleAppsDeleteAction()
        case .homebrew: handleHomebrewDeleteAction()
        case .orphaned: handleOrphanedDeleteAction()
        case .dev: handleDevDeleteAction()
        case .plugins: handlePluginsDeleteAction()
        case .pkgs: await handlePkgsDeleteAction()
        case .services: handleServicesDeleteAction()
        }
    }

    // MARK: - Shared Controller Utilities

    func clampCursor(for tab: MclTab, count: Int) {
        let cur = state.cursors[tab] ?? 0
        state.cursors[tab] = count == 0 ? 0 : min(cur, count - 1)
    }

    func toggleSet(_ set: inout Set<String>, id: String) {
        if set.contains(id) { set.remove(id) } else { set.insert(id) }
    }

    /// Confirmation is always mandatory and cannot be bypassed via config.
    func requestConfirm(message: String, isDanger: Bool = true, action: @escaping @MainActor () async -> Void) {
        state.pendingConfirm = PendingConfirmation(
            prompt: ConfirmPrompt(message: message, isDanger: isDanger),
            onConfirm: action
        )
    }

    func redrawIfNeeded() {
        if terminal.consumeFullRedraw() {
            renderer.invalidate()
            render(forceFull: true)
        }
    }

    func runBusy(_ text: String, _ work: @escaping @MainActor () async -> Void) async {
        state.isBusy = true
        state.busyText = sanitizeDisplayName(text)
        render(forceFull: false)
        defer {
            tcflush(STDIN_FILENO, TCIFLUSH)
            state.isBusy = false
            state.busyText = ""
            needsRender = true
        }
        await work()
    }
}
