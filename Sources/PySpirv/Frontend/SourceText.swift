//
//  SourceText.swift
//  PySpirv
//
//  What is done to a module's text before PySwiftAST parses it, for what the
//  parser (as of 0.0.3) gets wrong without an error:
//
//  - Number literals. A hex, octal or binary one is 0 where it is a whole
//    argument (`f(0xFF)`), or a float when it has an `e` in it; one that does
//    not fit `Int`, 32 bits wide in WebAssembly, is 0; `1.` and `.5` are
//    syntax errors. They are written in plain decimal here.
//  - `a * 0.5 b`, a forgotten operator, is read as two statements, and `; b`
//    after a one-line block (`if x: a; b`) as a statement after the block.
//    Both are errors here.
//
//  An integer above what a 32-bit `Int` holds goes through the parser as a
//  name, `_int_2654435761`, which the emitter reads back. That is the same on
//  every platform, so that each compiles a shader to the same module.
//

import PySwiftAST

struct SourceText {
    /// A name standing for the integer after it.
    private static let integerPrefix = "_int_"

    /// `source` with its number literals in plain decimal: `0xFF` as `255`,
    /// `.5` as `0.5`. Lines stay as they are.
    static func prepared(_ source: String) throws -> String {
        var text = SourceText(source)
        return try text.prepare()
    }

    /// The integer a name stands for, when it is one of ours.
    static func integer(named name: String) -> Int64? {
        name.hasPrefix(integerPrefix) ? Int64(name.dropFirst(integerPrefix.count)) : nil
    }

    // MARK: - Scanning

    private let text: [UInt8]
    private var out: [UInt8] = []
    private var line = 1
    /// Open brackets: inside them a line break ends nothing, and the parser
    /// misses no operator.
    private var depth = 0
    /// What the last token of this statement was.
    private var previous = Token.start
    /// This line begins a block (`if`, `for`, …), and whether its `:` was passed.
    private var block = Block.none

    private enum Token { case start, operand, string, other }
    private enum Block { case none, header, body }

    private init(_ source: String) {
        text = Array(source.utf8)
        out.reserveCapacity(text.count + 16)
    }

    private func at(_ k: Int) -> UInt8 { k < text.count ? text[k] : 0 }

    private mutating func prepare() throws -> String {
        var i = 0
        while i < text.count {
            let c = text[i]
            var end = i + 1
            switch c {
            case UInt8(ascii: "#"):
                while end < text.count, text[end] != UInt8(ascii: "\n") { end += 1 }
            case UInt8(ascii: "\""), UInt8(ascii: "'"):
                end = endOfString(i)
                if previous != .string { try operand(i, end) }   // 'a' 'b' is one string
                previous = .string
            case _ where Self.isDigit(c) || (c == UInt8(ascii: ".") && Self.isDigit(at(i + 1))):
                end = endOfNumber(i)
                try operand(i, end)
                out += try number(String(decoding: text[i..<end], as: UTF8.self)).utf8
                i = end
                continue
            case _ where Self.isWord(c):
                while end < text.count, Self.isWord(text[end]) { end += 1 }
                let isStringPrefix = end - i <= 2 && (at(end) == UInt8(ascii: "\"") || at(end) == UInt8(ascii: "'"))
                if !isStringPrefix { try word(i, end) }
            case UInt8(ascii: "\n"):
                if depth == 0 { (previous, block) = (.start, .none) }
            case UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "\r"):
                break
            case UInt8(ascii: "("), UInt8(ascii: "["), UInt8(ascii: "{"):
                depth += 1
                previous = .other
            case UInt8(ascii: ")"), UInt8(ascii: "]"), UInt8(ascii: "}"):
                depth = max(0, depth - 1)
                previous = .operand
            case UInt8(ascii: ":") where depth == 0:
                if block == .header { block = .body }
                previous = .other
            case UInt8(ascii: ";") where depth == 0:
                if block == .body, !isLineOver(after: end) {
                    throw PySpirvError("a block on one line holds one statement here; put each on a line of its own", line: line)
                }
                previous = .other
            default:
                previous = .other
            }
            for k in i..<end where text[k] == UInt8(ascii: "\n") { line += 1 }
            out += text[i..<end]
            i = end
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static let blocks: Swift.Set<String> = ["if", "elif", "else", "for", "while", "def", "class", "with", "try", "except", "finally", "case"]
    /// The words that are no operand, so may stand beside one.
    private static let keywords: Swift.Set<String> = blocks.subtracting(["case"]).union([
        "and", "as", "assert", "async", "await", "break", "continue", "del", "from", "global", "import", "in", "is",
        "lambda", "nonlocal", "not", "or", "pass", "raise", "return", "yield",
    ])

    private mutating func word(_ start: Int, _ end: Int) throws {
        let word = String(decoding: text[start..<end], as: UTF8.self)
        if previous == .start, Self.blocks.contains(word) { block = .header }
        if Self.keywords.contains(word) || (previous == .start && ["match", "case", "type"].contains(word)) {
            previous = .other
        } else {
            try operand(start, end)
        }
    }

    private mutating func operand(_ start: Int, _ end: Int) throws {
        if depth == 0, previous == .operand || previous == .string {
            let token = String(decoding: text[start..<end], as: UTF8.self)
            throw PySpirvError("expected an operator or the end of the line before `\(token)`", line: line)
        }
        previous = .operand
    }

    private func isLineOver(after start: Int) -> Bool {
        var k = start
        while at(k) == UInt8(ascii: " ") || at(k) == UInt8(ascii: "\t") { k += 1 }
        return k >= text.count || at(k) == UInt8(ascii: "\n") || at(k) == UInt8(ascii: "#")
    }

    private static func isDigit(_ c: UInt8) -> Bool { c >= UInt8(ascii: "0") && c <= UInt8(ascii: "9") }

    /// A byte of a name or a number, non-ASCII letters included.
    private static func isWord(_ c: UInt8) -> Bool {
        isDigit(c) || c == UInt8(ascii: "_") || c >= 0x80
            || (c | 0x20 >= UInt8(ascii: "a") && c | 0x20 <= UInt8(ascii: "z"))
    }

    /// The index after the string literal whose opening quote is at `start`.
    private func endOfString(_ start: Int) -> Int {
        let quote = text[start]
        let isTriple = at(start + 1) == quote && at(start + 2) == quote
        var k = start + (isTriple ? 3 : 1)
        while k < text.count {
            if text[k] == UInt8(ascii: "\\") {
                k += 2
            } else if text[k] == quote, !isTriple || (at(k + 1) == quote && at(k + 2) == quote) {
                return k + (isTriple ? 3 : 1)
            } else if text[k] == UInt8(ascii: "\n"), !isTriple {
                return k   // unterminated: a string is an error in a shader anyway
            } else {
                k += 1
            }
        }
        return text.count
    }

    // MARK: - Numbers

    private func endOfNumber(_ start: Int) -> Int {
        var k = start
        func digits() { while Self.isDigit(at(k)) || (at(k) == UInt8(ascii: "_") && Self.isDigit(at(k + 1))) { k += 1 } }
        if at(k) == UInt8(ascii: "0"), "xob".utf8.contains(at(k + 1) | 0x20) {
            k += 2
            while Self.isWord(at(k)) { k += 1 }
            return k
        }
        digits()
        if at(k) == UInt8(ascii: ".") {
            k += 1
            digits()
        }
        if at(k) | 0x20 == UInt8(ascii: "e") {
            let sign = at(k + 1) == UInt8(ascii: "+") || at(k + 1) == UInt8(ascii: "-") ? 1 : 0
            if Self.isDigit(at(k + 1 + sign)) {
                k += 1 + sign
                digits()
            }
        }
        if at(k) | 0x20 == UInt8(ascii: "j") { k += 1 }
        return k
    }

    private func number(_ literal: String) throws -> String {
        let plain = literal.filter { $0 != "_" }
        if plain.last == "j" || plain.last == "J" {
            throw PySpirvError("complex numbers are not available in shader code", line: line)
        }
        let radix = ["0x": 16, "0o": 8, "0b": 2][plain.prefix(2).lowercased()]
        if radix == nil, plain.contains(where: { $0 == "." || $0 == "e" || $0 == "E" }) {
            guard let dot = plain.firstIndex(of: ".") else { return plain }
            let after = plain[plain.index(after: dot)...]
            return "\(dot == plain.startIndex ? "0" : plain[..<dot]).\(after.first?.isNumber == true ? "" : "0")\(after)"
        }
        let digits = radix == nil ? plain[...] : plain.dropFirst(2)
        guard !digits.isEmpty, digits.allSatisfy({ $0.hexDigitValue.map { $0 < radix ?? 10 } ?? false }) else {
            throw PySpirvError("`\(literal)` is not a number", line: line)
        }
        if radix == nil, digits.first == "0", digits.contains(where: { $0 != "0" }) {
            throw PySpirvError("`\(literal)` starts with a zero; an octal number is written `0o…`", line: line)
        }
        guard let value = UInt32(digits, radix: radix ?? 10) else {
            throw PySpirvError("`\(literal)` does not fit in 32 bits" + (radix == nil ? "; as a float it is `\(plain).0`" : ""), line: line)
        }
        return value > UInt32(Int32.max) ? Self.integerPrefix + String(value) : String(value)
    }
}

extension Expression {
    /// The value of an integer literal.
    var integerLiteral: Int64? {
        switch self {
        case .constant(let c):
            if case .int(let v) = c.value { return Int64(v) }
            return nil
        case .name(let n): return SourceText.integer(named: n.id)
        default: return nil
        }
    }
}
