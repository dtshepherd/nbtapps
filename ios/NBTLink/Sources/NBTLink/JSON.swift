// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
import Foundation

/// A value of the strict JSON profile the protocol's messages keep to: integers only, no duplicate keys.
public enum JSONValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case string(String)
    case array([JSONValue])
    case object(JSONObject)

    public var string: String? { if case .string(let value) = self { return value } else { return nil } }
    public var int: Int64? { if case .int(let value) = self { return value } else { return nil } }
    public var bool: Bool? { if case .bool(let value) = self { return value } else { return nil } }
    public var array: [JSONValue]? { if case .array(let value) = self { return value } else { return nil } }
    public var object: JSONObject? { if case .object(let value) = self { return value } else { return nil } }
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral,
    ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int64) { self = .int(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, JSONValue)...) { self = .object(JSONObject(elements)) }
}

/// An object whose members keep the order they were given in, so that a message is written as it was built.
public struct JSONObject: Equatable, Sendable, ExpressibleByDictionaryLiteral {
    public struct Member: Equatable, Sendable {
        public var key: String
        public var value: JSONValue
    }

    public private(set) var members: [Member]

    public init() { members = [] }

    public init(_ elements: [(String, JSONValue)]) {
        members = elements.map { Member(key: $0.0, value: $0.1) }
    }

    public init(dictionaryLiteral elements: (String, JSONValue)...) { self.init(elements) }

    public var isEmpty: Bool { members.isEmpty }

    public subscript(key: String) -> JSONValue? {
        get { members.first { $0.key.utf8.elementsEqual(key.utf8) }?.value }
        set {
            let index = members.firstIndex { $0.key.utf8.elementsEqual(key.utf8) }
            switch (index, newValue) {
            case (let index?, let value?): members[index].value = value
            case (let index?, nil): members.remove(at: index)
            case (nil, let value?): members.append(Member(key: key, value: value))
            case (nil, nil): break
            }
        }
    }
}

/// The text is not JSON of the profile. The link is closed over a message that is not.
public struct JSONProfileError: Error, CustomStringConvertible {
    public let description: String
}

public enum JSON {
    /// The largest size of an integer: 2^53 - 1.
    public static let maxInteger: Int64 = 9_007_199_254_740_991

    // MARK: Writing

    /// `object` as compact UTF-8, its members in their order.
    public static func encode(_ object: JSONObject) -> Data {
        var out = [UInt8]()
        write(.object(object), into: &out, indent: nil, depth: 0)
        return Data(out)
    }

    /// `value` over several lines, for a person to read.
    public static func pretty(_ value: JSONValue) -> String {
        var out = [UInt8]()
        write(value, into: &out, indent: 2, depth: 0)
        return String(decoding: out, as: UTF8.self)
    }

    private static func write(_ value: JSONValue, into out: inout [UInt8], indent: Int?, depth: Int) {
        func newline(_ level: Int) {
            guard let indent else { return }
            out.append(0x0A)
            out.append(contentsOf: repeatElement(0x20, count: indent * level))
        }
        switch value {
        case .null: out.append(contentsOf: Array("null".utf8))
        case .bool(let flag): out.append(contentsOf: Array((flag ? "true" : "false").utf8))
        case .int(let number): out.append(contentsOf: Array(String(number).utf8))
        case .string(let text): write(text, into: &out)
        case .array(let items):
            out.append(UInt8(ascii: "["))
            for (index, item) in items.enumerated() {
                if index > 0 { out.append(UInt8(ascii: ",")) }
                newline(depth + 1)
                write(item, into: &out, indent: indent, depth: depth + 1)
            }
            if !items.isEmpty { newline(depth) }
            out.append(UInt8(ascii: "]"))
        case .object(let object):
            out.append(UInt8(ascii: "{"))
            for (index, member) in object.members.enumerated() {
                if index > 0 { out.append(UInt8(ascii: ",")) }
                newline(depth + 1)
                write(member.key, into: &out)
                out.append(UInt8(ascii: ":"))
                if indent != nil { out.append(0x20) }
                write(member.value, into: &out, indent: indent, depth: depth + 1)
            }
            if !object.members.isEmpty { newline(depth) }
            out.append(UInt8(ascii: "}"))
        }
    }

    private static func write(_ text: String, into out: inout [UInt8]) {
        out.append(UInt8(ascii: "\""))
        for byte in text.utf8 {
            switch byte {
            case UInt8(ascii: "\""): out.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "\"")])
            case UInt8(ascii: "\\"): out.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "\\")])
            case 0..<0x20: out.append(contentsOf: Array("\\u00".utf8) + Array(Hex.encode([byte]).utf8))
            default: out.append(byte)
            }
        }
        out.append(UInt8(ascii: "\""))
    }

    // MARK: Reading

    /// The object `data` holds.
    ///
    /// - Throws: `JSONProfileError` for anything outside the profile (`headunit/spec/json-profile.vectors`).
    public static func parseObject(_ data: Data) throws -> JSONObject {
        var parser = Parser(bytes: [UInt8](data))
        parser.skipWhitespace()
        guard parser.peek() == UInt8(ascii: "{") else { throw JSONProfileError(description: "the top level is not an object") }
        let object = try parser.object(depth: 0)
        parser.skipWhitespace()
        guard parser.at == parser.bytes.count else { throw JSONProfileError(description: "something follows the object") }
        return object
    }

    private struct Parser {
        let bytes: [UInt8]
        var at = 0

        /// The profile's limit: at most 16 levels of objects and arrays, the top one counted.
        static let maxDepth = 16

        func peek() -> UInt8? { at < bytes.count ? bytes[at] : nil }

        mutating func skipWhitespace() {
            while let byte = peek(), byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D { at += 1 }
        }

        func fail(_ what: String) -> JSONProfileError { JSONProfileError(description: "\(what) at byte \(at)") }

        mutating func expect(_ byte: UInt8) throws {
            guard peek() == byte else { throw fail("expected '\(Character(UnicodeScalar(byte)))'") }
            at += 1
        }

        mutating func value(depth: Int) throws -> JSONValue {
            guard let first = peek() else { throw fail("no value") }
            switch first {
            case UInt8(ascii: "{"): return .object(try object(depth: depth))
            case UInt8(ascii: "["): return .array(try array(depth: depth))
            case UInt8(ascii: "\""): return .string(try string())
            case UInt8(ascii: "t"): try literal("true"); return .bool(true)
            case UInt8(ascii: "f"): try literal("false"); return .bool(false)
            case UInt8(ascii: "n"): try literal("null"); return .null
            case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"): return .int(try number())
            default: throw fail("no value")
            }
        }

        mutating func literal(_ word: String) throws {
            for byte in word.utf8 {
                guard peek() == byte else { throw fail("an unknown literal") }
                at += 1
            }
            if let next = peek(), isWordByte(next) { throw fail("an unknown literal") }
        }

        func isWordByte(_ byte: UInt8) -> Bool {
            (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z")) || (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z"))
                || (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")) || byte == UInt8(ascii: "_")
        }

        mutating func number() throws -> Int64 {
            var negative = false
            if peek() == UInt8(ascii: "-") {
                negative = true
                at += 1
            }
            let start = at
            var size: Int64 = 0
            while let byte = peek(), byte >= UInt8(ascii: "0"), byte <= UInt8(ascii: "9") {
                size = size * 10 + Int64(byte - UInt8(ascii: "0"))
                guard size <= JSON.maxInteger else { throw fail("a number too large") }
                at += 1
            }
            guard at > start else { throw fail("a number with no digits") }
            if at - start > 1 && bytes[start] == UInt8(ascii: "0") { throw fail("a number with a leading zero") }
            if let next = peek(), next == UInt8(ascii: ".") || next == UInt8(ascii: "e") || next == UInt8(ascii: "E") || isWordByte(next) {
                throw fail("a number that is not a plain integer")
            }
            return negative ? -size : size
        }

        mutating func string() throws -> String {
            try expect(UInt8(ascii: "\""))
            var out = [UInt8]()
            while true {
                guard let byte = peek() else { throw fail("a string with no end") }
                at += 1
                switch byte {
                case UInt8(ascii: "\""):
                    guard Parser.isUTF8(out) else { throw fail("a string that is not UTF-8") }
                    return String(decoding: out, as: UTF8.self)
                case UInt8(ascii: "\\"):
                    guard let escape = peek() else { throw fail("a string with no end") }
                    at += 1
                    switch escape {
                    case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): out.append(escape)
                    case UInt8(ascii: "b"): out.append(0x08)
                    case UInt8(ascii: "f"): out.append(0x0C)
                    case UInt8(ascii: "n"): out.append(0x0A)
                    case UInt8(ascii: "r"): out.append(0x0D)
                    case UInt8(ascii: "t"): out.append(0x09)
                    case UInt8(ascii: "u"):
                        var unit = try hex4()
                        if unit >= 0xDC00 && unit <= 0xDFFF { throw fail("a low surrogate alone") }
                        if unit >= 0xD800 && unit <= 0xDBFF {
                            guard peek() == UInt8(ascii: "\\"), at + 1 < bytes.count, bytes[at + 1] == UInt8(ascii: "u") else {
                                throw fail("a high surrogate alone")
                            }
                            at += 2
                            let low = try hex4()
                            guard low >= 0xDC00 && low <= 0xDFFF else { throw fail("a high surrogate alone") }
                            unit = 0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00)
                        }
                        guard let scalar = UnicodeScalar(unit) else { throw fail("an escape that is no character") }
                        out.append(contentsOf: Array(String(Character(scalar)).utf8))
                    default: throw fail("an unknown escape")
                    }
                case 0..<0x20: throw fail("a control character in a string")
                default: out.append(byte)
                }
            }
        }

        /// Whether `bytes` are well-formed UTF-8: no overlong forms, no surrogates, nothing above U+10FFFF.
        static func isUTF8(_ bytes: [UInt8]) -> Bool {
            var iterator = bytes.makeIterator()
            var decoder = UTF8()
            while true {
                switch decoder.decode(&iterator) {
                case .scalarValue: continue
                case .emptyInput: return true
                case .error: return false
                }
            }
        }

        mutating func hex4() throws -> UInt32 {
            guard at + 4 <= bytes.count else { throw fail("an escape cut short") }
            var unit: UInt32 = 0
            for _ in 0..<4 {
                let byte = bytes[at]
                let digit: UInt32
                switch byte {
                case UInt8(ascii: "0")...UInt8(ascii: "9"): digit = UInt32(byte - UInt8(ascii: "0"))
                case UInt8(ascii: "a")...UInt8(ascii: "f"): digit = UInt32(byte - UInt8(ascii: "a")) + 10
                case UInt8(ascii: "A")...UInt8(ascii: "F"): digit = UInt32(byte - UInt8(ascii: "A")) + 10
                default: throw fail("an escape with a digit that is not hex")
                }
                unit = unit << 4 | digit
                at += 1
            }
            return unit
        }

        mutating func array(depth: Int) throws -> [JSONValue] {
            guard depth < Parser.maxDepth else { throw fail("nested too deeply") }
            try expect(UInt8(ascii: "["))
            var items = [JSONValue]()
            skipWhitespace()
            if peek() == UInt8(ascii: "]") {
                at += 1
                return items
            }
            while true {
                skipWhitespace()
                items.append(try value(depth: depth + 1))
                skipWhitespace()
                if peek() == UInt8(ascii: ",") {
                    at += 1
                    continue
                }
                try expect(UInt8(ascii: "]"))
                return items
            }
        }

        mutating func object(depth: Int) throws -> JSONObject {
            guard depth < Parser.maxDepth else { throw fail("nested too deeply") }
            try expect(UInt8(ascii: "{"))
            var members = [(String, JSONValue)]()
            var seen = Set<[UInt8]>()
            skipWhitespace()
            if peek() == UInt8(ascii: "}") {
                at += 1
                return JSONObject()
            }
            while true {
                skipWhitespace()
                guard peek() == UInt8(ascii: "\"") else { throw fail("a member with no key") }
                let key = try string()
                guard seen.insert(Array(key.utf8)).inserted else { throw fail("a key given twice") }
                skipWhitespace()
                try expect(UInt8(ascii: ":"))
                skipWhitespace()
                members.append((key, try value(depth: depth + 1)))
                skipWhitespace()
                if peek() == UInt8(ascii: ",") {
                    at += 1
                    continue
                }
                try expect(UInt8(ascii: "}"))
                return JSONObject(members)
            }
        }
    }
}
