import Foundation

/// JSON.parse and JSON.stringify with the same results as Node for the reporter's inputs.
/// Used by Slim and by cs-report. Strings stay as UTF-16 code units.
public enum JSJSON {
    /// JSON.parse on UTF-8 bytes. nil where JS would throw.
    public static func parse(_ bytes: [UInt8]) -> JSValue? {
        let units = Array(String(decoding: bytes, as: UTF8.self).utf16)
        var parser = Parser(s: units)
        guard let v = parser.value() else { return nil }
        parser.skipWS()
        return parser.i == units.count ? v : nil
    }

    /// JSON.stringify for a value with no `undefined` inside. Output is UTF-16 text; lone surrogates are escaped.
    public static func stringify(_ v: JSValue) -> JSString {
        var out: JSString = []
        write(v, &out)
        return out
    }

    // MARK: - stringify

    private static func write(_ v: JSValue, _ out: inout JSString) {
        switch v {
        case .null:
            out += u16("null")
        case .bool(let b):
            out += u16(b ? "true" : "false")
        case .number(let d):
            out += u16(numberText(d))
        case .string(let s):
            writeString(s, &out)
        case .array(let items):
            out.append(0x5B)
            for (n, item) in items.enumerated() {
                if n > 0 { out.append(0x2C) }
                write(item, &out)
            }
            out.append(0x5D)
        case .object(let pairs):
            out.append(0x7B)
            for (n, pair) in pairs.enumerated() {
                if n > 0 { out.append(0x2C) }
                writeString(pair.key, &out)
                out.append(0x3A)
                write(pair.value, &out)
            }
            out.append(0x7D)
        }
    }

    private static func writeString(_ s: JSString, _ out: inout JSString) {
        out.append(0x22)
        var i = 0
        while i < s.count {
            let c = s[i]
            switch c {
            case 0x22: out += [0x5C, 0x22]
            case 0x5C: out += [0x5C, 0x5C]
            case 0x08: out += u16("\\b")
            case 0x0C: out += u16("\\f")
            case 0x0A: out += u16("\\n")
            case 0x0D: out += u16("\\r")
            case 0x09: out += u16("\\t")
            case 0x00..<0x20:
                out += u16(String(format: "\\u%04x", Int(c)))
            case 0xD800...0xDBFF where i + 1 < s.count && (0xDC00...0xDFFF).contains(s[i + 1]):
                out.append(c)
                out.append(s[i + 1])
                i += 1
            case 0xD800...0xDFFF:
                out += u16(String(format: "\\u%04x", Int(c)))
            default:
                out.append(c)
            }
            i += 1
        }
        out.append(0x22)
    }

    /// Number::toString as JSON.stringify prints it.
    static func numberText(_ d: Double) -> String {
        if !d.isFinite { return "null" }
        if d == 0 { return "0" }
        let (digits, n) = shortestDigits(abs(d))
        let k = digits.count
        let body: String
        if k <= n && n <= 21 {
            body = digits + String(repeating: "0", count: n - k)
        } else if 0 < n && n <= 21 {
            body = String(digits.prefix(n)) + "." + String(digits.dropFirst(n))
        } else if -6 < n && n <= 0 {
            body = "0." + String(repeating: "0", count: -n) + digits
        } else {
            let e = n - 1
            let mantissa = k == 1 ? digits : String(digits.prefix(1)) + "." + String(digits.dropFirst())
            body = mantissa + "e" + (e >= 0 ? "+" : "-") + String(abs(e))
        }
        return (d < 0 ? "-" : "") + body
    }

    /// Shortest round-trip digits and exponent n, so that the value is 0.digits * 10^n.
    private static func shortestDigits(_ a: Double) -> (String, Int) {
        let text = "\(a)"
        var mantissa = Substring(text)
        var exp = 0
        if let eIdx = text.firstIndex(where: { $0 == "e" || $0 == "E" }) {
            mantissa = text[..<eIdx]
            exp = Int(text[text.index(after: eIdx)...]) ?? 0
        }
        let parts = mantissa.split(separator: ".", omittingEmptySubsequences: false)
        let intPart = String(parts[0])
        let frac = parts.count > 1 ? String(parts[1]) : ""
        var digits = intPart + frac
        var point = intPart.count + exp
        while digits.hasPrefix("0") && digits.count > 1 {
            digits.removeFirst()
            point -= 1
        }
        while digits.hasSuffix("0") && digits.count > 1 {
            digits.removeLast()
        }
        return (digits, point)
    }

    // MARK: - parse

    private struct Parser {
        let s: JSString
        var i = 0

        init(s: JSString) {
            self.s = s
        }

        mutating func skipWS() {
            while i < s.count, s[i] == 0x20 || s[i] == 0x09 || s[i] == 0x0A || s[i] == 0x0D {
                i += 1
            }
        }

        mutating func value() -> JSValue? {
            skipWS()
            guard i < s.count else { return nil }
            switch s[i] {
            case 0x7B: return object()
            case 0x5B: return array()
            case 0x22: return string().map { JSValue.string($0) }
            case 0x74: return literal("true", .bool(true))
            case 0x66: return literal("false", .bool(false))
            case 0x6E: return literal("null", .null)
            default: return number()
            }
        }

        mutating func literal(_ word: String, _ v: JSValue) -> JSValue? {
            let w = u16(word)
            guard i + w.count <= s.count, Array(s[i..<(i + w.count)]) == w else { return nil }
            i += w.count
            return v
        }

        func isDigit(_ j: Int) -> Bool {
            j < s.count && s[j] >= 0x30 && s[j] <= 0x39
        }

        mutating func number() -> JSValue? {
            let start = i
            if i < s.count && s[i] == 0x2D { i += 1 }
            guard isDigit(i) else { return nil }
            if s[i] == 0x30 {
                i += 1
            } else {
                while isDigit(i) { i += 1 }
            }
            if i < s.count && s[i] == 0x2E {
                i += 1
                guard isDigit(i) else { return nil }
                while isDigit(i) { i += 1 }
            }
            if i < s.count && (s[i] == 0x65 || s[i] == 0x45) {
                i += 1
                if i < s.count && (s[i] == 0x2B || s[i] == 0x2D) { i += 1 }
                guard isDigit(i) else { return nil }
                while isDigit(i) { i += 1 }
            }
            let text = String(decoding: s[start..<i], as: UTF16.self)
            return Double(text).map { JSValue.number($0) }
        }

        func hex4(at j: Int) -> UInt16? {
            var v: UInt16 = 0
            for k in j..<(j + 4) {
                let c = s[k]
                let d: UInt16
                switch c {
                case 0x30...0x39: d = c - 0x30
                case 0x41...0x46: d = c - 0x41 + 10
                case 0x61...0x66: d = c - 0x61 + 10
                default: return nil
                }
                v = v * 16 + d
            }
            return v
        }

        mutating func string() -> JSString? {
            guard i < s.count, s[i] == 0x22 else { return nil }
            i += 1
            var out: JSString = []
            while i < s.count {
                let c = s[i]
                if c == 0x22 {
                    i += 1
                    return out
                }
                if c < 0x20 { return nil }
                if c != 0x5C {
                    out.append(c)
                    i += 1
                    continue
                }
                i += 1
                guard i < s.count else { return nil }
                let e = s[i]
                i += 1
                switch e {
                case 0x22, 0x5C, 0x2F: out.append(e)
                case 0x62: out.append(0x08)
                case 0x66: out.append(0x0C)
                case 0x6E: out.append(0x0A)
                case 0x72: out.append(0x0D)
                case 0x74: out.append(0x09)
                case 0x75:
                    guard i + 4 <= s.count, let v = hex4(at: i) else { return nil }
                    out.append(v)
                    i += 4
                default: return nil
                }
            }
            return nil
        }

        mutating func array() -> JSValue? {
            i += 1
            var items: [JSValue] = []
            skipWS()
            if i < s.count && s[i] == 0x5D {
                i += 1
                return .array(items)
            }
            while true {
                guard let v = value() else { return nil }
                items.append(v)
                skipWS()
                guard i < s.count else { return nil }
                if s[i] == 0x2C {
                    i += 1
                } else if s[i] == 0x5D {
                    i += 1
                    return .array(items)
                } else {
                    return nil
                }
            }
        }

        mutating func object() -> JSValue? {
            i += 1
            var pairs: [JSPair] = []
            skipWS()
            if i < s.count && s[i] == 0x7D {
                i += 1
                return .object(pairs)
            }
            while true {
                skipWS()
                guard let key = string() else { return nil }
                skipWS()
                guard i < s.count, s[i] == 0x3A else { return nil }
                i += 1
                guard let v = value() else { return nil }
                // A repeated key keeps its first position and takes the last value, as JS does.
                if let idx = pairs.firstIndex(where: { $0.key == key }) {
                    pairs[idx].value = v
                } else {
                    pairs.append(JSPair(key: key, value: v))
                }
                skipWS()
                guard i < s.count else { return nil }
                if s[i] == 0x2C {
                    i += 1
                } else if s[i] == 0x7D {
                    i += 1
                    return .object(pairs)
                } else {
                    return nil
                }
            }
        }
    }
}

private func u16(_ s: String) -> JSString { Array(s.utf16) }
