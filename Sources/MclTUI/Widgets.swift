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
        self.title = sanitizeDisplayName(title)
        self.subtitle = sanitizeDisplayName(subtitle)
        self.rightText = sanitizeDisplayName(rightText)
        self.badge = sanitizeDisplayName(badge)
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
        self.message = sanitizeDisplayName(message)
        self.isDanger = isDanger
    }
}

public struct ControlHint: Sendable {
    public let key: String
    public let description: String

    public init(_ key: String, _ description: String) {
        self.key = key
        self.description = description
    }
}

public enum TUIWidgets {
    private static let spinnerFrames = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]

    public static func spinnerFrame(tick: Int) -> String {
        spinnerFrames[abs(tick) % spinnerFrames.count]
    }

    /// Draws the top navigation bar (rows 0..1) with tabs, help hint, FDA warning, and version.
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
        x += buf.write(x: x, y: 0, text: "macCLIner", style: CellStyle(fg: Theme.white, bg: Theme.surfaceBg, bold: true))
        x += 2

        let verText = "v\(version)"
        let verW = ScreenBuffer.stringDisplayWidth(verText)
        let helpKeyText = "\"h\""
        let helpLabelText = " Help"
        let helpW = ScreenBuffer.stringDisplayWidth(helpKeyText + helpLabelText)
        let fdaWarnText = fda.hasFullDiskAccess ? "" : " ! No FDA "
        let fdaWarnW = ScreenBuffer.stringDisplayWidth(fdaWarnText)
        let rightReserved = verW + helpW + 2 + (fdaWarnW > 0 ? fdaWarnW + 2 : 0) + 2

        for (idx, name) in tabs.enumerated() {
            let label = " \(name) "
            let labelW = ScreenBuffer.stringDisplayWidth(label)
            if x + labelW > w - rightReserved { break }
            let isActive = idx == activeIndex
            let style = isActive
                ? CellStyle(fg: Theme.accentBright, bg: Theme.surfaceBg, bold: true)
                : CellStyle(fg: Theme.muted, bg: Theme.surfaceBg)
            let written = buf.write(x: x, y: 0, text: label, style: style)
            x += written + 1
        }

        // Right side: [FDA warning]  "h" Help  vX.Y
        let verX = w - verW - 1
        if verX > x {
            buf.write(x: verX, y: 0, text: verText, style: CellStyle(fg: Theme.muted, bg: Theme.surfaceBg))
        }
        let helpX = verX - helpW - 2
        if helpX > x {
            let kw = buf.write(x: helpX, y: 0, text: helpKeyText, style: CellStyle(fg: Theme.white, bg: Theme.surfaceBg))
            buf.write(x: helpX + kw, y: 0, text: helpLabelText, style: CellStyle(fg: Theme.muted, bg: Theme.surfaceBg))
        }
        if !fda.hasFullDiskAccess {
            let warnX = helpX - fdaWarnW - 2
            if warnX > x {
                buf.write(x: warnX, y: 0, text: fdaWarnText, style: CellStyle(fg: Theme.yellow, bg: Theme.warnBg, bold: true))
            }
        }

        // Divider line on row 1
        buf.write(x: 0, y: 1, text: String(repeating: "─", count: w), style: CellStyle(fg: Theme.border))
    }

    /// Draws a secondary tab bar (used for Homebrew and Dev submodes switched via `m`).
    public static func drawSubTabBar(
        into buf: ScreenBuffer,
        y: Int,
        tabs: [String],
        activeIndex: Int
    ) {
        let w = buf.width
        buf.fillRect(x: 0, y: y, w: w, h: 1, style: .plain)

        var x = 1
        for (idx, name) in tabs.enumerated() {
            let label = " \(name) "
            let labelW = ScreenBuffer.stringDisplayWidth(label)
            if x + labelW > w - 1 { break }
            let isActive = idx == activeIndex
            let style = isActive
                ? CellStyle(fg: Theme.accentBright, bold: true)
                : CellStyle(fg: Theme.muted)
            let written = buf.write(x: x, y: y, text: label, style: style)
            x += written + 1
        }
    }

    /// Draws the sub-header bar (with optional inline input prompt for Homebrew search/tap).
    public static func drawSubHeader(
        into buf: ScreenBuffer,
        y: Int,
        leftInfo: String,
        inputText: String = "",
        isInputActive: Bool = false,
        rightInfo: String
    ) {
        let w = buf.width
        buf.fillRect(x: 0, y: y, w: w, h: 1, style: .plain)

        var x = 1
        if isInputActive {
            let prefix = " > "
            x += buf.write(x: x, y: y, text: prefix, style: CellStyle(fg: Theme.cyan, bold: true))
            let queryDisplay = inputText + "▌"
            x += buf.write(x: x, y: y, text: queryDisplay, style: CellStyle(fg: Theme.white, bold: true), maxWidth: max(10, w / 2))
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

    /// Draws the bottom status/confirm/busy bar on the last row (`h - 1`), or a clean divider when idle.
    public static func drawBottomBar(
        into buf: ScreenBuffer,
        confirm: ConfirmPrompt?,
        statusMessage: String?,
        statusIsError: Bool,
        isBusy: Bool,
        busyText: String,
        tick: Int
    ) {
        let w = buf.width
        let h = buf.height
        guard h >= 2 else { return }
        let rowY = h - 1

        if let confirm {
            let bg = confirm.isDanger ? Theme.dangerBg : Theme.warnBg
            buf.fillRect(x: 0, y: rowY, w: w, h: 1, style: CellStyle(fg: Theme.white, bg: bg, bold: true))
            buf.write(x: 1, y: rowY, text: "⚠ \(confirm.message)", style: CellStyle(fg: Theme.white, bg: bg, bold: true), maxWidth: w - 2)
        } else if isBusy {
            buf.fillRect(x: 0, y: rowY, w: w, h: 1, style: CellStyle(fg: Theme.cyan, bg: Theme.surfaceBg))
            buf.write(x: 1, y: rowY, text: "\(spinnerFrame(tick: tick)) \(busyText)", style: CellStyle(fg: Theme.cyan, bg: Theme.surfaceBg, bold: true), maxWidth: w - 2)
        } else if let statusMessage, !statusMessage.isEmpty {
            let fg = statusIsError ? Theme.red : Theme.accentBright
            buf.fillRect(x: 0, y: rowY, w: w, h: 1, style: CellStyle(fg: fg, bg: Theme.surfaceBg))
            buf.write(x: 1, y: rowY, text: statusMessage, style: CellStyle(fg: fg, bg: Theme.surfaceBg), maxWidth: w - 2)
        } else {
            buf.write(x: 0, y: rowY, text: String(repeating: "─", count: w), style: CellStyle(fg: Theme.border))
        }
    }

    /// Draws the centered Controls / Help modal overlay (toggled via `h`).
    public static func drawHelpModal(
        into buf: ScreenBuffer,
        contextTitle: String,
        contextualHints: [ControlHint],
        globalHints: [ControlHint]
    ) {
        let contextRows = contextualHints.isEmpty ? 0 : (contextualHints.count + 2)
        let neededH = 6 + contextRows + globalHints.count
        let boxW = min(buf.width - 4, 72)
        let boxH = min(buf.height - 2, max(12, neededH))
        guard boxW >= 40, boxH >= 10 else { return }

        let x = (buf.width - boxW) / 2
        let y = (buf.height - boxH) / 2
        let bg = Theme.surfaceBg

        buf.drawBox(
            x: x, y: y, w: boxW, h: boxH,
            title: "Controls",
            style: CellStyle(fg: Theme.accent, bg: bg),
            bgStyle: CellStyle(fg: Theme.white, bg: bg)
        )

        let keyColW = min(20, max(12, boxW / 3))
        let descX = x + 3 + keyColW + 1
        let descMaxW = max(10, x + boxW - descX - 2)
        let maxContentY = y + boxH - 2

        var drawY = y + 2

        func drawSection(title: String, items: [ControlHint]) {
            guard drawY < maxContentY else { return }
            buf.write(x: x + 2, y: drawY, text: title, style: CellStyle(fg: Theme.accentBright, bg: bg, bold: true), maxWidth: boxW - 4)
            drawY += 1
            for item in items {
                guard drawY < maxContentY else { return }
                buf.write(x: x + 3, y: drawY, text: item.key, style: CellStyle(fg: Theme.cyan, bg: bg, bold: true), maxWidth: keyColW)
                buf.write(x: descX, y: drawY, text: item.description, style: CellStyle(fg: Theme.white, bg: bg), maxWidth: descMaxW)
                drawY += 1
            }
        }

        if !contextualHints.isEmpty {
            drawSection(title: contextTitle, items: contextualHints)
            drawY += 1
        }
        drawSection(title: "Global", items: globalHints)

        let footerY = y + boxH - 2
        buf.write(x: x + 2, y: footerY, text: "\"Esc\" / \"h\" Close", style: CellStyle(fg: Theme.muted, bg: bg), maxWidth: boxW - 4)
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
        let boxH = min(buf.height - 4, 14)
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
            ("App Folders (\(config.customAppFolders.count))", config.customAppFolders.map { sanitizeDisplayName($0) }.joined(separator: ", "), "Custom folders scanned for applications")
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
            buf.write(x: x + 2, y: footerY, text: " Add path: \(sanitizeDisplayName(folderDraft))▌", style: CellStyle(fg: Theme.cyan, bg: Theme.selectedBg, bold: true), maxWidth: boxW - 4)
        } else {
            buf.write(x: x + 2, y: footerY, text: "Config: \(sanitizeDisplayName(abbreviateHome(configPath)))", style: CellStyle(fg: Theme.muted, bg: bg), maxWidth: boxW - 4)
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

/// Deduplicates canonical paths (case-insensitive APFS, trailing slashes stripped) and collapses
/// child paths whose ancestor directory is already present in the same batch, preserving order.
public func deduplicateBatchRelatedFiles(_ files: [AppRelatedFile]) -> [AppRelatedFile] {
    guard !files.isEmpty else { return [] }

    var uniqueEntries: [(file: AppRelatedFile, key: String)] = []
    uniqueEntries.reserveCapacity(files.count)
    var seenKeys = Set<String>()

    for file in files {
        let rawPath = file.url.path
        let normalized = normalizeAbsolutePath(rawPath) ?? {
            var p = file.url.standardizedFileURL.path
            while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
            return p
        }()
        let key = normalized.lowercased()
        if seenKeys.insert(key).inserted {
            uniqueEntries.append((file: file, key: key))
        }
    }

    var result: [AppRelatedFile] = []
    result.reserveCapacity(uniqueEntries.count)

    for entry in uniqueEntries {
        let key = entry.key
        var hasAncestor = false
        var cursor = key
        while let slash = cursor.lastIndex(of: "/"), slash != cursor.startIndex {
            cursor = String(cursor[..<slash])
            if seenKeys.contains(cursor) {
                hasAncestor = true
                break
            }
        }
        if !hasAncestor && key != "/" && seenKeys.contains("/") {
            hasAncestor = true
        }
        if !hasAncestor {
            result.append(entry.file)
        }
    }

    return result
}

/// Validates a custom application folder path added in Settings.
/// Expands tilde, normalizes, rejects root/home/system subtrees, and verifies an existing directory.
public func validateCustomAppFolder(_ rawPath: String) -> (normalizedPath: String?, error: String?) {
    let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
        return (nil, "Folder path cannot be empty")
    }

    let expanded = expandTilde(trimmed)
    guard let normalized = normalizeAbsolutePath(expanded) else {
        return (nil, "Folder path must be an absolute path")
    }

    let homeLower = (normalizeAbsolutePath(homePath) ?? homePath).lowercased()
    let forbiddenRoots = [
        "/system", "/bin", "/sbin", "/usr", "/etc",
        "/private", "/var", "/dev", "/library"
    ]

    func isForbidden(_ path: String) -> String? {
        let lower = path.lowercased()
        if lower == "/" {
            return "Root directory (/) cannot be added as an app folder"
        }
        if lower == homeLower {
            return "Home directory (~) cannot be added as an app folder"
        }
        for root in forbiddenRoots {
            if lower == root || lower.hasPrefix(root + "/") {
                return "System/protected path cannot be added as an app folder: \(sanitizeDisplayName(path))"
            }
        }
        return nil
    }

    if let reason = isForbidden(normalized) {
        return (nil, reason)
    }

    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: normalized, isDirectory: &isDir) else {
        return (nil, "Folder does not exist: \(sanitizeDisplayName(abbreviateHome(normalized)))")
    }
    guard isDir.boolValue else {
        return (nil, "Path is not a directory: \(sanitizeDisplayName(abbreviateHome(normalized)))")
    }

    let resolved = resolvePathIncludingDanglingSymlink(normalized)
    if let reason = isForbidden(resolved) {
        return (nil, reason)
    }

    return (normalized, nil)
}

/// Maps visible filtered row positions (`0..<result.count`) to real indices in `items`.
public func filterRowIndices<T>(
    in items: [T],
    query: String,
    searchableFields: (T) -> [String]
) -> [Int] {
    guard !query.isEmpty else { return Array(items.indices) }
    return items.indices.filter { idx in
        searchableFields(items[idx]).contains { $0.localizedCaseInsensitiveContains(query) }
    }
}
