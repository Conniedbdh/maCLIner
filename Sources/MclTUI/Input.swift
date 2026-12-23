import Foundation
import Darwin

public enum KeyEvent: Equatable, Sendable {
    case up
    case down
    case left
    case right
    case enter
    case space
    case tab
    case backTab
    case escape
    case ctrlC
    case backspace
    case delete
    case pageUp
    case pageDown
    case home
    case end
    case char(Character)
}

public enum InputReader {
    /// Waits up to `timeoutMs` for input on STDIN and parses a key event. Returns `nil` on timeout.
    public static func pollKey(timeoutMs: Int32 = 50) -> KeyEvent? {
        var pfd = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
        let ready = poll(&pfd, 1, timeoutMs)
        guard ready > 0, (pfd.revents & Int16(POLLIN)) != 0 else {
            return nil
        }

        var first: UInt8 = 0
        while true {
            let n = Darwin.read(STDIN_FILENO, &first, 1)
            if n == 1 { break }
            if n < 0 && errno == EINTR { continue }
            return nil
        }

        switch first {
        case 0x03: return .ctrlC
        case 0x09: return .tab
        case 0x0D, 0x0A: return .enter
        case 0x20: return .space
        case 0x7F, 0x08: return .backspace
        case 0x1B:
            return parseEscapeSequence()
        default:
            if first < 0x20 {
                return nil
            }
            // Decode UTF-8 multibyte sequence (supports Cyrillic, accents, etc.)
            var bytes: [UInt8] = [first]
            let expectedLen: Int
            if first & 0x80 == 0 {
                expectedLen = 1
            } else if first & 0xE0 == 0xC0 {
                expectedLen = 2
            } else if first & 0xF0 == 0xE0 {
                expectedLen = 3
            } else if first & 0xF8 == 0xF0 {
                expectedLen = 4
            } else {
                return nil
            }

            if expectedLen > 1 {
                for _ in 1..<expectedLen {
                    guard let b = readByte(timeoutMs: 15) else { break }
                    bytes.append(b)
                }
            }

            if let str = String(bytes: bytes, encoding: .utf8), let ch = str.first {
                return .char(ch)
            }
            return nil
        }
    }

    private static func readByte(timeoutMs: Int32) -> UInt8? {
        let deadline = CFAbsoluteTimeGetCurrent() + Double(max(0, timeoutMs)) / 1000.0
        while true {
            let remainingMs = Int32(max(0, ceil((deadline - CFAbsoluteTimeGetCurrent()) * 1000.0)))
            var pfd = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
            let ready = poll(&pfd, 1, remainingMs)
            if ready < 0 {
                if errno == EINTR && remainingMs > 0 { continue }
                return nil
            }
            guard ready > 0, (pfd.revents & Int16(POLLIN)) != 0 else { return nil }
            var byte: UInt8 = 0
            let n = Darwin.read(STDIN_FILENO, &byte, 1)
            if n == 1 { return byte }
            if n < 0 && errno == EINTR { continue }
            return nil
        }
    }

    private static func parseEscapeSequence() -> KeyEvent? {
        guard let next = readByte(timeoutMs: 20) else {
            return .escape
        }

        if next == UInt8(ascii: "[") {
            guard let code = readByte(timeoutMs: 20) else {
                return nil
            }
            switch code {
            case UInt8(ascii: "A"): return .up
            case UInt8(ascii: "B"): return .down
            case UInt8(ascii: "C"): return .right
            case UInt8(ascii: "D"): return .left
            case UInt8(ascii: "H"): return .home
            case UInt8(ascii: "F"): return .end
            case UInt8(ascii: "Z"): return .backTab
            case 0x30...0x3F:
                // Drain full CSI parameter sequence so unhandled keys don't leak trailing bytes
                var seq: [UInt8] = [code]
                while let b = readByte(timeoutMs: 10) {
                    seq.append(b)
                    if b >= 0x40 && b <= 0x7E {
                        break
                    }
                    if seq.count > 12 { break }
                }
                switch seq {
                case [UInt8(ascii: "1"), UInt8(ascii: "~")], [UInt8(ascii: "7"), UInt8(ascii: "~")]:
                    return .home
                case [UInt8(ascii: "3"), UInt8(ascii: "~")]:
                    return .delete
                case [UInt8(ascii: "4"), UInt8(ascii: "~")], [UInt8(ascii: "8"), UInt8(ascii: "~")]:
                    return .end
                case [UInt8(ascii: "5"), UInt8(ascii: "~")]:
                    return .pageUp
                case [UInt8(ascii: "6"), UInt8(ascii: "~")]:
                    return .pageDown
                default:
                    return nil
                }
            default:
                return nil
            }
        } else if next == UInt8(ascii: "O") {
            guard let code = readByte(timeoutMs: 20) else { return nil }
            switch code {
            case UInt8(ascii: "A"): return .up
            case UInt8(ascii: "B"): return .down
            case UInt8(ascii: "C"): return .right
            case UInt8(ascii: "D"): return .left
            case UInt8(ascii: "H"): return .home
            case UInt8(ascii: "F"): return .end
            default: return nil
            }
        }

        return nil
    }
}
