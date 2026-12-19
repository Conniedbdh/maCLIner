import Foundation
import MclCore

public struct ListRow: Sendable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let rightText: String
    public let badge: String
    public let badgeColor: ANSIColor
    public let isSelected: Bool
    public let isProtected: Bool
    public let isDrillable: Bool

    public init(
        id: String,
        title: String,
        subtitle: String = "",
        rightText: String = "",
        badge: String = "",
        badgeColor: ANSIColor = Theme.muted,
        isSelected: Bool = false,
        isProtected: Bool = false,
        isDrillable: Bool = false
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.rightText = rightText
        self.badge = badge
        self.badgeColor = badgeColor
        self.isSelected = isSelected
        self.isProtected = isProtected
        self.isDrillable = isDrillable
    }
}

public struct ConfirmPrompt: Sendable {
    public let message: String
    public let isDanger: Bool

    public init(message: String, isDanger: Bool = true) {
        self.message = message
        self.isDanger = isDanger
    }
}

public enum TUIWidgets {
    private static let spinnerFrames = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]

    public static func spinnerFrame(tick: Int) -> String {
        spinnerFrames[abs(tick) % spinnerFrames.count]
    }

    /// Draws the top navigation bar (rows 0..1) with 7 numbered tabs and FDA status.
    public static func drawTopBar(
        into buf: ScreenBuffer,
        tabs: [String],
        activeIndex: Int,
        fda: FDAStatus,
        version: String
    ) {
        let w = buf.width
        buf.fillRect(x: 0, y: 0, w: w, h: 1, style: CellStyle(fg: Theme.white, bg: Theme.surfaceBg))

        var x = 1
        x += buf.write(x: x, y: 0, text: "maCLIner", style: CellStyle(fg: Theme.white, bg: Theme.surfaceBg, bold: true))
        x += 2

        let verText = "v\(version)"
        let verW = ScreenBuffer.stringDisplayWidth(verText)
        let fdaWarnText = fda.hasFullDiskAccess ? "" : " ! No FDA "
        let fdaWarnW = ScreenBuffer.stringDisplayWidth(fdaWarnText)
        let rightReserved = verW + (fdaWarnW > 0 ? fdaWarnW + 1 : 0) + 2

        for (idx, name) in tabs.enumerated() {
            let label = " \(idx + 1):\(name) "
            let isActive = idx == activeIndex
            let style = isActive
                ? CellStyle(fg: Theme.accentBright, bg: Theme.surfaceBg, bold: true)
                : CellStyle(fg: Theme.muted, bg: Theme.surfaceBg)
            let written = buf.write(x: x, y: 0, text: label, style: style)
            x += written + 1
            if x >= w - rightReserved { break }
        }

        // Right side: version (and FDA warning only when missing)
        let verX = w - verW - 1
        if verX > x {
            buf.write(x: verX, y: 0, text: verText, style: CellStyle(fg: Theme.muted, bg: Theme.surfaceBg))
        }
        if !fda.hasFullDiskAccess {
            let warnX = verX - fdaWarnW - 1
            if warnX > x {
                buf.write(x: warnX, y: 0, text: fdaWarnText, style: CellStyle(fg: Theme.yellow, bg: Theme.warnBg, bold: true))
            }
        }

        // Divider line on row 1
        buf.write(x: 0, y: 1, text: String(repeating: "─", count: w), style: CellStyle(fg: Theme.border))
    }

    /// Draws a hint line of `"key" Action | "key" Action` segments in calm dim/muted text.
    public static func drawHintBar(
        into buf: ScreenBuffer,
        y: Int,
        hints: String,
        bg: ANSIColor = .default
    ) {
        let w = buf.width
        buf.fillRect(x: 0, y: y, w: w, h: 1, style: CellStyle(fg: Theme.muted, bg: bg))
        buf.write(x: 1, y: y, text: hints, style: CellStyle(fg: Theme.muted, bg: bg), maxWidth: w - 2)
    }

    /// Draws the sub-header / live filter bar in calm dim/muted text.
    public static func drawSubHeader(
        into buf: ScreenBuffer,
        y: Int,
        leftInfo: String,
        filterText: String,
        isFiltering: Bool,
        rightInfo: String
    ) {
        let w = buf.width
        buf.fillRect(x: 0, y: y, w: w, h: 1, style: .plain)

        var x = 1
        if isFiltering || !filterText.isEmpty {
            let prefix = " / "
            x += buf.write(x: x, y: y, text: prefix, style: CellStyle(fg: Theme.cyan, bold: true))
            let queryDisplay = filterText + (isFiltering ? "▌" : "")
            x += buf.write(x: x, y: y, text: queryDisplay, style: CellStyle(fg: Theme.white, bold: isFiltering), maxWidth: max(10, w / 2))
            x += 2
        }

        if !leftInfo.isEmpty && x < w - 12 {
            let rightW = ScreenBuffer.stringDisplayWidth(rightInfo)
            x += buf.write(x: x, y: y, text: leftInfo, style: CellStyle(fg: Theme.muted), maxWidth: max(0, w - x - rightW - 3))
        }

        if !rightInfo.isEmpty {
            let rw = ScreenBuffer.stringDisplayWidth(rightInfo)
            if w - rw - 1 > x {
                buf.write(x: w - rw - 1, y: y, text: rightInfo, style: CellStyle(fg: Theme.muted))
            }
        }
    }

    /// Draws a virtualized scrollable list inside `[y ..< y + height]`.
    public static func drawVirtualList(
        into buf: ScreenBuffer,
        y: Int,
        height: Int,
        rows: [ListRow],
        cursor: Int,
        scrollOffset: Int,
        emptyMessage: String,
        isLoading: Bool,
        loadingMessage: String,
        tick: Int
    ) {
        let w = buf.width
        buf.fillRect(x: 0, y: y, w: w, h: height, style: .plain)

        if rows.isEmpty {
            let msg = isLoading
                ? "\(spinnerFrame(tick: tick)) \(loadingMessage)"
                : emptyMessage
            let msgW = ScreenBuffer.stringDisplayWidth(msg)
            let cx = max(1, (w - msgW) / 2)
            let cy = y + max(0, height / 2)
            buf.write(x: cx, y: cy, text: msg, style: CellStyle(fg: isLoading ? Theme.cyan : Theme.muted))
            return
        }

        let visibleCount = min(height, max(0, rows.count - scrollOffset))
        for i in 0..<visibleCount {
            let rowIdx = scrollOffset + i
            let row = rows[rowIdx]
            let isFocused = rowIdx == cursor
            let bg: ANSIColor = isFocused ? Theme.selectedBg : .default
            let drawY = y + i

            buf.fillRect(x: 0, y: drawY, w: w, h: 1, style: CellStyle(bg: bg))

            var x = 1
            // Focus indicator
            let arrow = isFocused ? "> " : "  "
            x += buf.write(x: x, y: drawY, text: arrow, style: CellStyle(fg: Theme.accentBright, bg: bg, bold: true))

            // Checkbox / lock indicator
            let checkText: String
            let checkColor: ANSIColor
            if row.isProtected {
                checkText = "[🔒] "
                checkColor = Theme.yellow
            } else if row.isSelected {
                checkText = "[x] "
                checkColor = Theme.accentBright
            } else {
                checkText = "[ ] "
                checkColor = Theme.muted
            }
            x += buf.write(x: x, y: drawY, text: checkText, style: CellStyle(fg: checkColor, bg: bg, bold: row.isSelected))

            // Right side column (size / version / status + drill arrow)
            let drillMark = row.isDrillable ? " ›" : "  "
            let rightFull = row.rightText + drillMark
            let rightW = ScreenBuffer.stringDisplayWidth(rightFull)
            let rightX = max(x + 10, w - rightW - 2)

            // Badge
            let badgeText = row.badge.isEmpty ? "" : " \(row.badge) "
            let badgeW = ScreenBuffer.stringDisplayWidth(badgeText)

            let availForTitleAndSub = max(8, rightX - x - badgeW - 2)

            // Title
            let titleStyle = CellStyle(
                fg: row.isProtected ? Theme.muted : (isFocused ? Theme.white : .default),
                bg: bg,
                bold: isFocused
            )
            let titleMax = row.subtitle.isEmpty ? availForTitleAndSub : min(availForTitleAndSub, max(20, availForTitleAndSub / 2))
            let titleWritten = buf.write(x: x, y: drawY, text: row.title, style: titleStyle, maxWidth: titleMax)
            x += titleWritten

            // Badge right after title
            if !badgeText.isEmpty && x + badgeW + 1 < rightX {
                x += 1
                x += buf.write(x: x, y: drawY, text: row.badge, style: CellStyle(fg: row.badgeColor, bg: bg, bold: true))
            }

            // Subtitle (path / description)
            if !row.subtitle.isEmpty && x + 4 < rightX {
                x += 2
                let subMax = max(0, rightX - x - 1)
                if subMax > 3 {
                    buf.write(x: x, y: drawY, text: row.subtitle, style: CellStyle(fg: Theme.muted, bg: bg), maxWidth: subMax)
                }
            }

            // Right text
            if !row.rightText.isEmpty {
                buf.write(x: rightX, y: drawY, text: row.rightText, style: CellStyle(fg: isFocused ? Theme.accentBright : Theme.cyan, bg: bg))
            }
            if row.isDrillable {
                buf.write(x: rightX + ScreenBuffer.stringDisplayWidth(row.rightText), y: drawY, text: " ›", style: CellStyle(fg: Theme.muted, bg: bg))
            }
        }

        // Subtle scrollbar on rightmost column if list overflows
        if rows.count > height && height > 2 {
            let thumbH = max(1, (height * height) / rows.count)
            let maxScroll = max(1, rows.count - height)
            let thumbY = y + (scrollOffset * (height - thumbH)) / maxScroll
            for row in y..<(y + height) {
                let ch = (row >= thumbY && row < thumbY + thumbH) ? "┃" : "│"
                let col = (row >= thumbY && row < thumbY + thumbH) ? Theme.accent : Theme.border
                buf.write(x: w - 1, y: row, text: ch, style: CellStyle(fg: col))
            }
        }
    }

    /// Draws the bottom status/confirm bar (row `h - 2`) and dim global hints (row `h - 1`).
    public static func drawBottomBar(
        into buf: ScreenBuffer,
        confirm: ConfirmPrompt?,
        statusMessage: String?,
        statusIsError: Bool,
        isBusy: Bool,
        busyText: String,
        globalHints: String,
        tick: Int
    ) {
        let w = buf.width
        let h = buf.height
        guard h >= 3 else { return }

        // Row h-2: confirm bar, spinner, status toast, or clean divider
        if let confirm {
            let bg = confirm.isDanger ? Theme.dangerBg : Theme.warnBg
            buf.fillRect(x: 0, y: h - 2, w: w, h: 1, style: CellStyle(fg: Theme.white, bg: bg, bold: true))
            buf.write(x: 1, y: h - 2, text: "⚠ \(confirm.message)", style: CellStyle(fg: Theme.white, bg: bg, bold: true), maxWidth: w - 2)
        } else if isBusy {
            buf.fillRect(x: 0, y: h - 2, w: w, h: 1, style: CellStyle(fg: Theme.cyan, bg: Theme.surfaceBg))
            buf.write(x: 1, y: h - 2, text: "\(spinnerFrame(tick: tick)) \(busyText)", style: CellStyle(fg: Theme.cyan, bg: Theme.surfaceBg, bold: true), maxWidth: w - 2)
        } else if let statusMessage, !statusMessage.isEmpty {
            let fg = statusIsError ? Theme.red : Theme.accentBright
            buf.fillRect(x: 0, y: h - 2, w: w, h: 1, style: CellStyle(fg: fg, bg: Theme.surfaceBg))
            buf.write(x: 1, y: h - 2, text: statusMessage, style: CellStyle(fg: fg, bg: Theme.surfaceBg), maxWidth: w - 2)
        } else {
            buf.write(x: 0, y: h - 2, text: String(repeating: "─", count: w), style: CellStyle(fg: Theme.border))
        }

        // Row h-1: dim global keybinding hints
        buf.fillRect(x: 0, y: h - 1, w: w, h: 1, style: CellStyle(fg: Theme.muted, bg: Theme.surfaceBg))
        buf.write(x: 1, y: h - 1, text: globalHints, style: CellStyle(fg: Theme.muted, bg: Theme.surfaceBg), maxWidth: w - 2)
    }

    /// Draws the centered Settings modal overlay (toggled via `s`).
    public static func drawSettingsModal(
        into buf: ScreenBuffer,
        config: MclConfig,
        selectedRow: Int,
        configPath: String,
        addingFolder: Bool,
        folderDraft: String
    ) {
        let boxW = min(buf.width - 4, 72)
        let boxH = min(buf.height - 4, 16)
        guard boxW >= 40, boxH >= 12 else { return }

        let x = (buf.width - boxW) / 2
        let y = (buf.height - boxH) / 2
        let bg = Theme.surfaceBg

        buf.drawBox(
            x: x, y: y, w: boxW, h: boxH,
            title: "Settings",
            style: CellStyle(fg: Theme.accent, bg: bg),
            bgStyle: CellStyle(fg: Theme.white, bg: bg)
        )

        let items: [(String, String, String)] = [
            ("Search Sensitivity", config.searchSensitivity.displayName, config.searchSensitivity.description),
            ("Search Text Content", config.searchTextContent ? "[ON]" : "[OFF]", "Inspect plist/text content during deep app scans"),
            ("Brew Cleanup on Uninstall", config.brewCleanupOnAppUninstall ? "[ON]" : "[OFF]", "Sync Homebrew Cask cache after uninstalling an app"),
            ("Confirm Before Delete", config.confirmBeforeDelete ? "[ON]" : "[OFF]", "Two-step [y/n] confirmation bar before moving to Trash"),
            ("App Folders (\(config.customAppFolders.count))", config.customAppFolders.joined(separator: ", "), "Custom folders scanned for applications")
        ]

        var drawY = y + 2
        for (idx, item) in items.enumerated() {
            guard drawY + 1 < y + boxH - 2 else { break }
            let focused = idx == selectedRow
            let rowBg: ANSIColor = focused ? Theme.selectedBg : bg
            buf.fillRect(x: x + 2, y: drawY, w: boxW - 4, h: 1, style: CellStyle(bg: rowBg))

            let prefix = focused ? "> " : "  "
            buf.write(x: x + 2, y: drawY, text: prefix + item.0, style: CellStyle(fg: focused ? Theme.white : .default, bg: rowBg, bold: focused), maxWidth: boxW - 22)

            let valW = ScreenBuffer.stringDisplayWidth(item.1)
            let valX = max(x + 28, x + boxW - min(valW, boxW - 32) - 3)
            let valColor: ANSIColor = item.1 == "[ON]" ? Theme.accentBright : (item.1 == "[OFF]" ? Theme.muted : Theme.cyan)
            buf.write(x: valX, y: drawY, text: item.1, style: CellStyle(fg: valColor, bg: rowBg, bold: true), maxWidth: x + boxW - valX - 2)

            buf.write(x: x + 4, y: drawY + 1, text: item.2, style: CellStyle(fg: Theme.muted, bg: bg), maxWidth: boxW - 6)
            drawY += 2
        }

        let footerY = y + boxH - 2
        if addingFolder {
            buf.fillRect(x: x + 2, y: footerY, w: boxW - 4, h: 1, style: CellStyle(fg: Theme.white, bg: Theme.selectedBg))
            buf.write(x: x + 2, y: footerY, text: " Add path: \(folderDraft)▌", style: CellStyle(fg: Theme.cyan, bg: Theme.selectedBg, bold: true), maxWidth: boxW - 4)
        } else {
            buf.write(x: x + 2, y: footerY, text: "Config: \(abbreviateHome(configPath))", style: CellStyle(fg: Theme.muted, bg: bg), maxWidth: boxW - 4)
        }
    }

    /// Helper to keep `scrollOffset` synchronized with `cursor` inside a viewport of `height`.
    public static func adjustScroll(cursor: Int, scrollOffset: Int, viewportHeight: Int, totalCount: Int) -> Int {
        guard totalCount > 0, viewportHeight > 0 else { return 0 }
        var offset = max(0, min(scrollOffset, max(0, totalCount - viewportHeight)))
        if cursor < offset {
            offset = cursor
        } else if cursor >= offset + viewportHeight {
            offset = cursor - viewportHeight + 1
        }
        return max(0, offset)
    }
}
