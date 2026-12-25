import Foundation
import MclCore
import MclTUI

extension AppController {
    func handleSearchFilterInput(_ key: KeyEvent) {
        let viewportH = listGeometry(for: terminal.currentSize().height).height
        switch key {
        case .escape:
            state.resetFilter()
            state.currentCursor = 0
            state.currentScroll = 0
        case .enter:
            state.isSearchInputActive = false
            clampCursor(for: state.activeTab, count: currentVisibleRowCount())
        case .up:
            state.isSearchInputActive = false
            let count = currentVisibleRowCount()
            if count > 0 {
                state.currentCursor = max(0, min(count - 1, state.currentCursor - 1))
                state.currentScroll = TUIWidgets.adjustScroll(cursor: state.currentCursor, scrollOffset: state.currentScroll, viewportHeight: viewportH, totalCount: count)
            }
        case .down:
            state.isSearchInputActive = false
            let count = currentVisibleRowCount()
            if count > 0 {
                state.currentCursor = min(count - 1, state.currentCursor + 1)
                state.currentScroll = TUIWidgets.adjustScroll(cursor: state.currentCursor, scrollOffset: state.currentScroll, viewportHeight: viewportH, totalCount: count)
            }
        case .backspace:
            if !state.filterQuery.isEmpty {
                state.filterQuery.removeLast()
            }
            state.currentCursor = 0
            state.currentScroll = 0
        case .space:
            state.filterQuery.append(" ")
            state.currentCursor = 0
            state.currentScroll = 0
        case .char(let ch):
            if !ch.isNewline,
               let first = ch.unicodeScalars.first,
               first.value >= 0x20,
               first.value != 0x7F {
                state.filterQuery.append(ch)
                state.currentCursor = 0
                state.currentScroll = 0
            }
        default:
            break
        }
    }

    func handleInlineInput(_ key: KeyEvent, mode: InlineInputPurpose) {
        switch key {
        case .escape:
            state.activeInput = nil
            state.inputDraft = ""
        case .enter:
            let draft = state.inputDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            state.activeInput = nil
            state.inputDraft = ""
            switch mode {
            case .brewSearch:
                if !draft.isEmpty {
                    state.brewSubTab = .catalog
                    state.brewCatalogQuery = draft
                    state.cursors[.homebrew] = 0
                    state.scrolls[.homebrew] = 0
                    runBrewCatalogSearch(query: draft)
                }
            case .brewAddTap:
                if !draft.isEmpty {
                    runBusy("Adding tap \(draft)... (this may take a while)") {
                        let res = await HomebrewService.addTap(draft)
                        self.state.setStatus(res.message, isError: !res.success)
                        guard !Task.isCancelled && !self.terminal.shouldTerminate() else { return }
                        if res.success {
                            self.state.brewTaps = await HomebrewService.listTaps()
                        }
                    }
                }
            case .settingsAddFolder:
                let check = validateCustomAppFolder(draft)
                guard let normalized = check.normalizedPath else {
                    state.setStatus(check.error ?? "Invalid app folder path", isError: true)
                    return
                }
                let displayPath = abbreviateHome(normalized)
                let canonicalKey = normalized.lowercased()
                var alreadyExists = false
                ConfigStore.shared.update { cfg in
                    let exists = cfg.customAppFolders.contains { existing in
                        let expanded = expandTilde(existing)
                        let existingNorm = normalizeAbsolutePath(expanded) ?? expanded
                        return existingNorm.lowercased() == canonicalKey
                    }
                    if exists {
                        alreadyExists = true
                    } else {
                        cfg.customAppFolders.append(displayPath)
                    }
                }
                if alreadyExists {
                    state.setStatus("App folder already configured: \(sanitizeDisplayName(displayPath))")
                } else {
                    state.appsLoaded = false
                    state.orphansLoaded = false
                    state.servicesLoaded = false
                    state.setStatus("Added app folder: \(sanitizeDisplayName(displayPath))")
                }
            }
        case .backspace:
            if !state.inputDraft.isEmpty {
                state.inputDraft.removeLast()
            }
        case .space:
            state.inputDraft.append(" ")
        case .char(let ch):
            state.inputDraft.append(ch)
        default:
            break
        }
    }

    func handleHelpKey(_ key: KeyEvent) {
        switch key {
        case .escape, .char("h"), .char("H"), .char("q"), .char("Q"):
            state.showHelp = false
        default:
            break
        }
    }

    func handleSettingsKey(_ key: KeyEvent) {
        switch key {
        case .escape, .char("s"), .char("S"), .char("q"), .char("Q"):
            state.showSettings = false
            triggerLoadForCurrentTab(force: false)
        case .up:
            state.settingsCursor = max(0, state.settingsCursor - 1)
        case .down:
            state.settingsCursor = min(3, state.settingsCursor + 1)
        case .space, .enter:
            switch state.settingsCursor {
            case 0:
                ConfigStore.shared.update { $0.searchSensitivity = $0.searchSensitivity.next() }
                state.resetDevLoaded()
                state.orphansLoaded = false
                if let activeApp = state.activeAppDetail {
                    startAppDetailScan(for: activeApp)
                }
                state.setStatus("Sensitivity set to \(ConfigStore.shared.current.searchSensitivity.displayName)")
            case 1:
                ConfigStore.shared.update { $0.searchTextContent.toggle() }
                if let activeApp = state.activeAppDetail {
                    startAppDetailScan(for: activeApp)
                }
            case 2:
                ConfigStore.shared.update { $0.brewCleanupOnAppUninstall.toggle() }
            case 3:
                state.activeInput = .settingsAddFolder
                state.inputDraft = ""
            default:
                break
            }
        case .char("d"), .char("D"):
            if state.settingsCursor == 3 {
                let folders = ConfigStore.shared.current.customAppFolders
                guard folders.count > 1, let lastFolder = folders.last else {
                    state.setStatus("Cannot remove the last app folder", isError: true)
                    return
                }
                requestConfirm(message: "Remove app folder '\(sanitizeDisplayName(lastFolder))' from Settings? [y/n]") { [weak self] in
                    guard let self else { return }
                    ConfigStore.shared.update { cfg in
                        if cfg.customAppFolders.count > 1, cfg.customAppFolders.last == lastFolder {
                            cfg.customAppFolders.removeLast()
                        }
                    }
                    self.state.appsLoaded = false
                    self.state.orphansLoaded = false
                    self.state.servicesLoaded = false
                    self.state.setStatus("Removed app folder: \(sanitizeDisplayName(lastFolder))")
                }
            }
        default:
            break
        }
    }
}
