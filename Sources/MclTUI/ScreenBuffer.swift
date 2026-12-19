import Foundation

public enum ANSIColor: Equatable, Sendable {
    case `default`
    case indexed(UInt8)
    case rgb(UInt8, UInt8, UInt8)

    public var fgCode: String {
        switch self {
        case .default: return "39"
        case .indexed(let n): return "38;5;\(n)"
        case .rgb(let r, let g, let b): return "38;2;\(r);\(g);\(b)"
        }
    }

    public var bgCode: String {
        switch self {
        case .default: return "49"
        case .indexed(let n): return "48;5;\(n)"
        case .rgb(let r, let g, let b): return "48;2;\(r);\(g);\(b)"
        }
    }
}

public struct CellStyle: Equatable, Sendable {
    public var fg: ANSIColor
    public var bg: ANSIColor
    public var bold: Bool
    public var dim: Bool
    public var underline: Bool

    public static let plain = CellStyle()

    public init(
        fg: ANSIColor = .default,
        bg: ANSIColor = .default,
        bold: Bool = false,
        dim: Bool = false,
        underline: Bool = false
    ) {
        self.fg = fg
        self.bg = bg
        self.bold = bold
        self.dim = dim
        self.underline = underline
    }

    public func ansiSequence() -> String {
        var parts: [String] = ["0"]
        if bold { parts.append("1") }
        if dim { parts.append("2") }
        if underline { parts.append("4") }
        if fg != .default { parts.append(fg.fgCode) }
        if bg != .default { parts.append(bg.bgCode) }
        return "\u{1B}[\(parts.joined(separator: ";"))m"
    }
}

public enum Theme {
    // Crisp modern pear-green & slate TUI palette (256-color compatible across all macOS terminals)
    public static let accent = ANSIColor.indexed(114)      // Fresh pear green
    public static let accentBright = ANSIColor.indexed(156)
    public static let cyan = ANSIColor.indexed(81)
    public static let blue = ANSIColor.indexed(75)
    public static let yellow = ANSIColor.indexed(221)
    public static let orange = ANSIColor.indexed(215)
    public static let red = ANSIColor.indexed(203)
    public static let muted = ANSIColor.indexed(244)
    public static let border = ANSIColor.indexed(239)
    public static let surfaceBg = ANSIColor.indexed(235)
    public static let selectedBg = ANSIColor.indexed(238)
    public static let activeTabBg = ANSIColor.indexed(29)
    public static let dangerBg = ANSIColor.indexed(52)
    public static let warnBg = ANSIColor.indexed(58)
    public static let white = ANSIColor.indexed(255)
}

public struct ScreenCell: Equatable, Sendable {
    public var text: String
    public var style: CellStyle
    /// True when this cell is the trailing half of a 2-column wide glyph (e.g. emoji `🔒`).
    public var isContinuation: Bool

    public static let empty = ScreenCell(text: " ", style: .plain, isContinuation: false)

    public init(text: String, style: CellStyle = .plain, isContinuation: Bool = false) {
        self.text = text
        self.style = style
        self.isContinuation = isContinuation
    }
}

public final class ScreenBuffer {
    public let width: Int
    public let height: Int
    public var cells: [ScreenCell]

    public init(width: Int, height: Int) {
        self.width = max(1, width)
        self.height = max(1, height)
        self.cells = Array(repeating: .empty, count: self.width * self.height)
    }

    public func clear(style: CellStyle = .plain) {
        let cell = ScreenCell(text: " ", style: style, isContinuation: false)
        for i in 0..<cells.count {
            cells[i] = cell
        }
    }

    public func fillRect(x: Int, y: Int, w: Int, h: Int, style: CellStyle, char: String = " ") {
        let x0 = max(0, x)
        let y0 = max(0, y)
        let x1 = min(width, x + w)
        let y1 = min(height, y + h)
        guard x0 < x1, y0 < y1 else { return }
        let cell = ScreenCell(text: char, style: style)
        for row in y0..<y1 {
            let rowOffset = row * width
            for col in x0..<x1 {
                cells[rowOffset + col] = cell
            }
        }
    }

    public func drawBox(x: Int, y: Int, w: Int, h: Int, title: String? = nil, style: CellStyle = CellStyle(fg: Theme.border), bgStyle: CellStyle = .plain) {
        guard w >= 2, h >= 2 else { return }
        fillRect(x: x, y: y, w: w, h: h, style: bgStyle)
        write(x: x, y: y, text: "╭" + String(repeating: "─", count: max(0, w - 2)) + "╮", style: style, maxWidth: w)
        for row in (y + 1)..<(y + h - 1) {
            write(x: x, y: row, text: "│", style: style, maxWidth: 1)
            write(x: x + w - 1, y: row, text: "│", style: style, maxWidth: 1)
        }
        write(x: x, y: y + h - 1, text: "╰" + String(repeating: "─", count: max(0, w - 2)) + "╯", style: style, maxWidth: w)
        if let title, !title.isEmpty, w > 6 {
            let titleStr = " \(title) "
            write(x: x + 2, y: y, text: titleStr, style: CellStyle(fg: Theme.accentBright, bg: bgStyle.bg, bold: true), maxWidth: w - 4)
        }
    }

    @discardableResult
    public func write(x: Int, y: Int, text: String, style: CellStyle = .plain, maxWidth: Int? = nil) -> Int {
        guard y >= 0, y < height, x < width else { return 0 }
        let limit = min(width - max(0, x), maxWidth ?? (width - max(0, x)))
        guard limit > 0 else { return 0 }

        var col = 0
        let rowOffset = y * width
        let sanitized = text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\t", with: " ")

        for ch in sanitized {
            let cw = Self.displayWidth(of: ch)
            if cw == 0 { continue }
            if col + cw > limit {
                // If truncating and space permits, place ellipsis on last column
                if col > 0 && limit >= 4 {
                    let prevIdx = rowOffset + x + col - 1
                    if prevIdx >= rowOffset && prevIdx < rowOffset + width && !cells[prevIdx].isContinuation {
                        cells[prevIdx] = ScreenCell(text: "…", style: style)
                    }
                }
                break
            }
            let targetX = x + col
            if targetX >= 0 && targetX < width {
                cells[rowOffset + targetX] = ScreenCell(text: String(ch), style: style, isContinuation: false)
                if cw == 2 && targetX + 1 < width {
                    cells[rowOffset + targetX + 1] = ScreenCell(text: "", style: style, isContinuation: true)
                }
            }
            col += cw
        }
        return col
    }

    public static func displayWidth(of ch: Character) -> Int {
        guard let first = ch.unicodeScalars.first else { return 0 }
        let v = first.value
        if v < 0x20 || v == 0x7F { return 0 }
        // Emoji & wide pictographs
        if v >= 0x1F300 && v <= 0x1FAFF { return 2 }
        if v >= 0x2600 && v <= 0x26FF {
            // Check emoji presentation selector or known wide symbols
            if ch.unicodeScalars.contains(where: { $0.value == 0xFE0F }) { return 2 }
            if v == 0x26A0 { return 1 } // ⚠ without VS16
        }
        // CJK / Fullwidth
        if (v >= 0x1100 && v <= 0x115F) ||
           (v >= 0x2E80 && v <= 0xA4CF) ||
           (v >= 0xAC00 && v <= 0xD7A3) ||
           (v >= 0xF900 && v <= 0xFAFF) ||
           (v >= 0xFE10 && v <= 0xFE6F) ||
           (v >= 0xFF00 && v <= 0xFF60) ||
           (v >= 0xFFE0 && v <= 0xFFE6) {
            return 2
        }
        return 1
    }

    public static func stringDisplayWidth(_ text: String) -> Int {
        text.reduce(0) { $0 + displayWidth(of: $1) }
    }
}

public final class ScreenRenderer {
    private var previous: ScreenBuffer?

    public init() {}

    public func invalidate() {
        previous = nil
    }

    public func flush(_ current: ScreenBuffer, to terminal: Terminal, forceFull: Bool = false) {
        let full = forceFull || previous == nil || previous?.width != current.width || previous?.height != current.height

        var out = ""
        out.reserveCapacity(current.width * current.height * 2)
        // Synchronized update start (prevents tearing in iTerm2/Ghostty/Warp/Kitty/Terminal)
        out += "\u{1B}[?2026h"
        if full {
            out += "\u{1B}[H"
        }

        var lastStyle: CellStyle? = nil

        for y in 0..<current.height {
            let rowStart = y * current.width
            if !full, let prev = previous {
                var rowChanged = false
                for x in 0..<current.width {
                    if prev.cells[rowStart + x] != current.cells[rowStart + x] {
                        rowChanged = true
                        break
                    }
                }
                if !rowChanged { continue }
            }

            out += "\u{1B}[\(y + 1);1H"
            for x in 0..<current.width {
                let cell = current.cells[rowStart + x]
                if cell.isContinuation { continue }
                if lastStyle != cell.style {
                    out += cell.style.ansiSequence()
                    lastStyle = cell.style
                }
                out += cell.text
            }
        }

        out += "\u{1B}[0m\u{1B}[?2026l"
        terminal.writeRaw(out)

        // Snapshot into previous buffer
        let copy = ScreenBuffer(width: current.width, height: current.height)
        copy.cells = current.cells
        previous = copy
    }
}
