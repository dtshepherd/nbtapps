// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
import Foundation

/// A package version (`major.minor.patch[-prerelease][+build]`), ordered by semver precedence.
///
/// The form is the one `spec/manifest.schema.json` allows and nothing wider, so the app and the head-unit agent
/// agree on what a version is: three numbers of at most nine digits with no leading zero, pre-release and build
/// identifiers of `[0-9A-Za-z-]`, and at most 64 characters in all.
public struct SemVer: Comparable, Hashable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let preRelease: [String]

    public static let maxLength = 64

    public init(major: Int, minor: Int, patch: Int, preRelease: [String] = []) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.preRelease = preRelease
    }

    public init?(_ text: String) {
        guard text.utf16.count <= SemVer.maxLength else { return nil }
        var scanner = Scanner(text)
        guard let version = scanner.version(), scanner.atEnd else { return nil }
        self = version
    }

    public var description: String {
        "\(major).\(minor).\(patch)" + (preRelease.isEmpty ? "" : "-" + preRelease.joined(separator: "."))
    }

    /// Below 0, 0 or above 0, as `self` stands before, with or after `other`.
    public func compare(_ other: SemVer) -> Int {
        for (mine, theirs) in [(major, other.major), (minor, other.minor), (patch, other.patch)] where mine != theirs {
            return mine < theirs ? -1 : 1
        }
        // A release ranks above any of its pre-releases.
        if preRelease.isEmpty || other.preRelease.isEmpty {
            return other.preRelease.count - preRelease.count
        }
        for (mine, theirs) in zip(preRelease, other.preRelease) {
            let order = SemVer.compareIdentifiers(mine, theirs)
            if order != 0 { return order }
        }
        return preRelease.count - other.preRelease.count
    }

    public static func < (a: SemVer, b: SemVer) -> Bool { a.compare(b) < 0 }

    /// Two versions that rank the same are the same version here, whatever their build identifiers were.
    public static func == (a: SemVer, b: SemVer) -> Bool { a.compare(b) == 0 }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(major)
        hasher.combine(minor)
        hasher.combine(patch)
    }

    /// Numeric identifiers compare as numbers, whatever their length, and rank below alphanumeric ones.
    private static func compareIdentifiers(_ a: String, _ b: String) -> Int {
        func isNumber(_ text: String) -> Bool { text.utf8.allSatisfy { $0 >= 0x30 && $0 <= 0x39 } }
        func order(_ x: [UInt8], _ y: [UInt8]) -> Int {
            for (p, q) in zip(x, y) where p != q { return p < q ? -1 : 1 }
            return x.count - y.count
        }
        switch (isNumber(a), isNumber(b)) {
        case (true, true):
            let x = Array(a.utf8.drop { $0 == 0x30 })
            let y = Array(b.utf8.drop { $0 == 0x30 })
            return x.count != y.count ? x.count - y.count : order(x, y)
        case (true, false): return -1
        case (false, true): return 1
        case (false, false): return order(Array(a.utf8), Array(b.utf8))
        }
    }

    /// Reads versions out of a text, for `SemVer` and `VersionRange` alike.
    struct Scanner {
        private let text: [UInt8]
        private(set) var at = 0

        init(_ text: String) { self.text = Array(text.utf8) }

        var atEnd: Bool { at == text.count }

        mutating func skip(_ prefix: String) -> Bool {
            let bytes = Array(prefix.utf8)
            guard at + bytes.count <= text.count, Array(text[at..<(at + bytes.count)]) == bytes else { return false }
            at += bytes.count
            return true
        }

        /// A version starting here; stops at the first character that cannot continue it.
        mutating func version() -> SemVer? {
            var parts = [Int]()
            for index in 0..<3 {
                if index > 0 && !skip(".") { return nil }
                guard let number = number() else { return nil }
                parts.append(number)
            }
            var preRelease = [String]()
            if skip("-") {
                guard let identifiers = identifiers() else { return nil }
                preRelease = identifiers
            }
            if skip("+") {
                guard identifiers() != nil else { return nil }
            }
            return SemVer(major: parts[0], minor: parts[1], patch: parts[2], preRelease: preRelease)
        }

        /// 0, or one to nine digits with no leading zero.
        private mutating func number() -> Int? {
            let start = at
            while at < text.count, text[at] >= 0x30, text[at] <= 0x39 { at += 1 }
            let length = at - start
            if length == 0 || length > 9 || (length > 1 && text[start] == 0x30) { return nil }
            return Int(String(decoding: text[start..<at], as: UTF8.self))
        }

        /// One or more identifiers of `[0-9A-Za-z-]`, separated by dots.
        private mutating func identifiers() -> [String]? {
            var out = [String]()
            while true {
                let start = at
                while at < text.count, SemVer.Scanner.isIdentifier(text[at]) { at += 1 }
                if at == start { return nil }
                out.append(String(decoding: text[start..<at], as: UTF8.self))
                if !skip(".") { return out }
            }
        }

        private static func isIdentifier(_ byte: UInt8) -> Bool {
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A) || byte == 0x2D
        }
    }
}

/// A version range: comparators separated by one space, all of which must hold, such as `>=2.0.0 <3.0.0`.
/// A comparator is a version with an optional operator in front (`>=`, `>`, `<=`, `<`, `=`); none means `=`.
public struct VersionRange: Sendable {
    private enum Op { case equal, less, lessEqual, greater, greaterEqual }
    private let comparators: [(op: Op, version: SemVer)]

    public static let maxLength = 256

    public init?(_ text: String) {
        guard text.utf16.count <= VersionRange.maxLength else { return nil }
        var scanner = SemVer.Scanner(text)
        var comparators = [(op: Op, version: SemVer)]()
        while true {
            let op: Op
            if scanner.skip(">=") { op = .greaterEqual }
            else if scanner.skip("<=") { op = .lessEqual }
            else if scanner.skip(">") { op = .greater }
            else if scanner.skip("<") { op = .less }
            else {
                _ = scanner.skip("=")
                op = .equal
            }
            guard let version = scanner.version() else { return nil }
            comparators.append((op, version))
            if scanner.atEnd { break }
            if !scanner.skip(" ") { return nil }
        }
        self.comparators = comparators
    }

    public func matches(_ version: SemVer) -> Bool {
        comparators.allSatisfy { comparator in
            let order = version.compare(comparator.version)
            switch comparator.op {
            case .equal: return order == 0
            case .less: return order < 0
            case .lessEqual: return order <= 0
            case .greater: return order > 0
            case .greaterEqual: return order >= 0
            }
        }
    }

    /// Whether `version` is inside `range`, for strings as a manifest or an index gives them. No range matches
    /// every version; a version or a range that does not parse matches nothing.
    public static func matches(_ version: String, range: String?) -> Bool {
        guard let parsed = SemVer(version) else { return false }
        guard let range, !range.isEmpty else { return true }
        return VersionRange(range)?.matches(parsed) ?? false
    }
}

/// The version of the phone app that a package's `requires.app` is held against.
///
/// A package names the versions of the NBTApps phone app that may install it. This port follows the Android
/// app, so it answers with the version of that app whose behavior it has: `ported`. While `current` is nil,
/// nothing is ruled out.
public enum AppVersion {
    /// The Android app version this port's behavior was taken from.
    public static let ported = "0.11.0"

    private static let lock = NSLock()
    nonisolated(unsafe) private static var value: String? = ported

    public static var current: String? {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }

    /// Whether this app is one that `range`, a package's `requires.app`, takes in. No range takes every version.
    public static func takes(_ range: String?) -> Bool {
        guard let version = current else { return true }
        return VersionRange.matches(version, range: range)
    }
}
