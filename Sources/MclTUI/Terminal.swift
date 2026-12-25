import Foundation
import Darwin
import MclCore

public struct TerminalSize: Equatable, Sendable {
    public let width: Int
    public let height: Int

    public init(width: Int, height: Int) {
        self.width = max(40, width)
        self.height = max(12, height)
    }
}

// Global atomic flags for POSIX signal handlers (must be async-signal-safe).
nonisolated(unsafe) private var gResizePending: sig_atomic_t = 0
nonisolated(unsafe) private var gTerminatePending: sig_atomic_t = 0
nonisolated(unsafe) private var gOriginalTermios = termios()
nonisolated(unsafe) private var gHasOriginalTermios: Bool = false
nonisolated(unsafe) private var gInRawMode: Bool = false

private func handleSigWinch(_ sig: Int32) {
    gResizePending = 1
}

private func handleSigTerm(_ sig: Int32) {
    gTerminatePending = 1
}

private func emergencyRestoreTerminal() {
    if gInRawMode && gHasOriginalTermios {
        var orig = gOriginalTermios
        tcsetattr(STDIN_FILENO, TCSAFLUSH, &orig)
        let seq = "\u{1B}[?25h\u{1B}[0m\u{1B}[?1049l"
        _ = seq.withCString { ptr in
            Darwin.write(STDOUT_FILENO, ptr, strlen(ptr))
        }
        gInRawMode = false
    }
}

public final class Terminal: SudoTTYDelegate, @unchecked Sendable {
    public static let shared = Terminal()

    private let lock = NSLock()
    private var active: Bool = false
    public private(set) var needsFullRedraw: Bool = true

    public init() {}

    public var isTTY: Bool {
        isatty(STDIN_FILENO) != 0 && isatty(STDOUT_FILENO) != 0
    }

    public var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return active
    }

    public func currentSize() -> TerminalSize {
        var ws = winsize()
        if ioctl(STDOUT_FILENO, TIOCGWINSZ, &ws) == 0, ws.ws_col > 0, ws.ws_row > 0 {
            return TerminalSize(width: Int(ws.ws_col), height: Int(ws.ws_row))
        }
        return TerminalSize(width: 100, height: 30)
    }

    public func consumeResizeFlag() -> Bool {
        if gResizePending != 0 {
            gResizePending = 0
            return true
        }
        return false
    }

    public func shouldTerminate() -> Bool {
        gTerminatePending != 0
    }

    public func consumeFullRedraw() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let val = needsFullRedraw
        needsFullRedraw = false
        return val
    }

    public func markNeedsFullRedraw() {
        lock.lock()
        needsFullRedraw = true
        lock.unlock()
    }

    public func enterRawMode() {
        lock.lock()
        defer { lock.unlock() }
        guard !active, isTTY, gTerminatePending == 0 else { return }

        if !gHasOriginalTermios {
            var orig = termios()
            if tcgetattr(STDIN_FILENO, &orig) == 0 {
                gOriginalTermios = orig
                gHasOriginalTermios = true
                atexit(emergencyRestoreTerminal)
            }
        }

        var raw = gOriginalTermios
        // Enter raw mode: disable canonical mode, echo, extended input processing, and terminal signals (ISIG)
        // so raw mode and the alternate screen stay intact until exiting via `q` or SIGTERM.
        raw.c_iflag &= ~tcflag_t(BRKINT | ICRNL | INPCK | ISTRIP | IXON)
        raw.c_oflag |= tcflag_t(OPOST)
        raw.c_cflag |= tcflag_t(CS8)
        raw.c_lflag &= ~tcflag_t(ECHO | ICANON | IEXTEN | ISIG)
        // Non-blocking read controlled via poll()
        withUnsafeMutablePointer(to: &raw.c_cc) { ccPtr in
            ccPtr.withMemoryRebound(to: cc_t.self, capacity: Int(NCCS)) { buf in
                buf[Int(VMIN)] = 0
                buf[Int(VTIME)] = 0
            }
        }

        tcsetattr(STDIN_FILENO, TCSAFLUSH, &raw)
        gInRawMode = true
        active = true
        needsFullRedraw = true

        signal(SIGWINCH, handleSigWinch)
        signal(SIGTERM, handleSigTerm)

        // Enter alternate screen, hide cursor, clear screen
        writeRaw("\u{1B}[?1049h\u{1B}[?25l\u{1B}[2J\u{1B}[H")
    }

    @discardableResult
    private func exitRawModeIfActive() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard active else { return false }

        // Show cursor, reset attributes, leave alternate screen
        writeRaw("\u{1B}[?25h\u{1B}[0m\u{1B}[?1049l")

        if gHasOriginalTermios {
            var orig = gOriginalTermios
            tcsetattr(STDIN_FILENO, TCSAFLUSH, &orig)
        }
        gInRawMode = false
        active = false
        return true
    }

    public func exitRawMode() {
        _ = exitRawModeIfActive()
    }

    /// Cleanly suspends raw mode & alternate screen, runs `body` with real TTY (e.g. native `sudo`),
    /// then restores raw mode and forces a full redraw.
    /// `lock` is strictly released BEFORE `body()` executes so `@MainActor` can inspect `isActive`
    /// and `writeRawIfActive` without blocking during interactive password prompts.
    public func runInCookedMode<T: Sendable>(_ body: @Sendable () -> T) -> T {
        let wasActive = exitRawModeIfActive()
        defer {
            if wasActive {
                enterRawMode()
            }
        }
        return body()
    }

    /// Writes `string` to STDOUT only while raw TUI mode is active, serialized against
    /// `enterRawMode()` / `exitRawMode()` so TUI frames can never interleave with cooked-mode TTY I/O.
    @discardableResult
    public func writeRawIfActive(_ string: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard active else { return false }
        writeRaw(string)
        return true
    }

    internal func setActiveForTest(_ value: Bool) {
        lock.lock()
        active = value
        lock.unlock()
    }

    internal static func setTerminatePendingForTest(_ value: Bool) {
        gTerminatePending = value ? 1 : 0
    }

    public func writeRaw(_ string: String) {
        let bytes = Array(string.utf8)
        bytes.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            var remaining = buf.count
            var offset = 0
            while remaining > 0 {
                let written = Darwin.write(STDOUT_FILENO, base.advanced(by: offset), remaining)
                if written > 0 {
                    offset += written
                    remaining -= written
                } else if written < 0 && (errno == EINTR || errno == EAGAIN) {
                    continue
                } else {
                    break
                }
            }
        }
    }
}
