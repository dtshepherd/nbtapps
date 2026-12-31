// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
import Foundation

/// A catalogue source's `v1/index.json`: every package and version it publishes.
public struct CatalogueIndex: Equatable, Sendable {
    public var schema: Int
    public var source: CatalogueSourceInfo
    /// Increases with every publish. An index with a lower serial than the one already held is rejected.
    public var serial: Int64
    public var generated: String?
    public var packages: [CataloguePackage]

    public func package(_ id: String) -> CataloguePackage? { packages.first { $0.id == id } }
}

public struct CatalogueSourceInfo: Equatable, Sendable {
    public var id: String
    public var name: String
}

public struct CataloguePackage: Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var summary = ""
    public var author = ""
    public var category = ""
    /// Path of the list icon, relative to the source's `v1/` folder.
    public var icon: String?
    /// Path of the `PackageDetails` file, relative to the source's `v1/` folder.
    public var details: String?
    /// The stable versions, newest first.
    public var versions = [PackageVersion]()
    /// From an outside developer: published under the index's `community`, reviewed and countersigned by the
    /// source. Set by the parser only.
    public var community = false
    /// The pre-release versions, newest first: the index's `channels.prerelease`. None is also in `versions`.
    public var prereleases = [PackageVersion]()

    public var latest: PackageVersion? { versions.first }
    /// Out only in pre-release versions so far.
    public var prereleaseOnly: Bool { versions.isEmpty && !prereleases.isEmpty }

    /// Whether `version` of this package is a pre-release: one listed among `prereleases`, or one whose version
    /// has a semver pre-release part.
    public func isPrerelease(_ version: String) -> Bool {
        guard let parsed = SemVer(version) else { return false }
        if !parsed.preRelease.isEmpty { return true }
        func lists(_ versions: [PackageVersion]) -> Bool { versions.contains { SemVer($0.version) == parsed } }
        return lists(prereleases) && !lists(versions)
    }

    /// The versions a head unit is offered: the stable ones, and with `prerelease` the pre-releases too, newest first.
    public func offered(prerelease: Bool) -> [PackageVersion] {
        guard prerelease, !prereleases.isEmpty else { return versions }
        return (versions + prereleases).sorted { (SemVer($0.version) ?? SemVer(major: 0, minor: 0, patch: 0)) > (SemVer($1.version) ?? SemVer(major: 0, minor: 0, patch: 0)) }
    }
}

public struct PackageVersion: Equatable, Sendable {
    public var version: String
    public var released: String?
    public var url: String
    public var size: Int64
    /// SHA-256 of the archive file, in hex.
    public var sha256: String
    /// SHA-256 of the exact bytes of the `manifest.json` inside the archive, in hex.
    public var manifestSha256: String
    public var requires = PackageRequirements()
    public var depends = [PackageDependency]()
    /// Risk flags as published. Unknown values are kept.
    public var flags = [String]()
    /// The source's own signature over the archive's `manifest.json`, 128 hex characters, for a version of a
    /// community package. Nil for every other version.
    public var signature: String?

    public init(version: String, released: String? = nil, url: String, size: Int64, sha256: String, manifestSha256: String,
                requires: PackageRequirements = PackageRequirements(), depends: [PackageDependency] = [], flags: [String] = [], signature: String? = nil) {
        self.version = version
        self.released = released
        self.url = url
        self.size = size
        self.sha256 = sha256
        self.manifestSha256 = manifestSha256
        self.requires = requires
        self.depends = depends
        self.flags = flags
        self.signature = signature
    }

    /// The first agent that installs a package with the catalogue's detached signature.
    public static let detachedSignatureAgent = "1.2.0"

    public var detachedSignature: Bool { signature != nil }

    /// The agent versions this version installs on: `requires`, and for one with a detached signature, no agent
    /// below `detachedSignatureAgent`. Nil where any agent will do.
    public var agentRange: String? {
        let trimmed = requires.agent?.trimmingCharacters(in: .whitespaces)
        let published = trimmed.flatMap { $0.isEmpty ? nil : $0 }
        guard detachedSignature else { return published }
        let floor = SemVer(PackageVersion.detachedSignatureAgent)!
        let parts = published?.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init) ?? []
        func bound(_ part: String, _ op: String) -> SemVer? { part.hasPrefix(op) ? SemVer(String(part.dropFirst(op.count))) : nil }
        // A part that already keeps out every agent below the floor.
        let enough = parts.contains { part in
            let at = bound(part, ">=") ?? bound(part, ">") ?? ((part.first?.isNumber ?? false) ? bound(part, "") : bound(part, "="))
            return at.map { $0 >= floor } ?? false
        }
        if enough { return published }
        let kept = parts.filter { part in !((bound(part, ">=") ?? bound(part, ">")).map { $0 < floor } ?? false) }
        return ([">=\(PackageVersion.detachedSignatureAgent)"] + kept).joined(separator: " ")
    }
}

/// A package's `v1/details/<id>.json`: the long-form listing, fetched when the detail screen opens.
public struct PackageDetails: Equatable, Sendable {
    public var id: String
    public var description = ""
    public var homepage: String?
    public var screenshots = [String]()
    public var changelog = [ChangelogEntry]()
    public var prereleaseChangelog = [ChangelogEntry]()
}

public struct ChangelogEntry: Equatable, Sendable {
    public var version: String
    public var notes = [String]()
}

/// The catalogue file could be read but not used. The message is shown to the user.
public struct CatalogueFormatError: Error, LocalizedError, CustomStringConvertible {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
    public var errorDescription: String? { message }
}

/// Turns the published catalogue files into models. Unknown fields are ignored.
///
/// Versions that are not valid semver are dropped, along with packages left with no version, and each package's
/// versions come back newest first. The packages of outside developers (`community`) are read each on its own
/// and join the source's own marked `community`: left out are one that is malformed, has an id reserved for the
/// source's own (`org.nbtapp.`) or is listed already, and a community version without the source's signature.
/// The source's own versions never carry one. Pre-release versions are under `channels.prerelease`.
///
/// The index's `app` member, the Android app's own update, is not read: this app is not installed that way.
public enum CatalogueParser {
    public static let supportedSchema = 1
    /// Ids that only the source's own packages may have: the agent lets only its built-in keys sign them.
    public static let reservedPrefix = "org.nbtapp."

    private struct Malformed: Error {}

    // MARK: lenient JSON, as a published file is read

    private static func object(_ value: Any?) throws -> [String: Any] {
        guard let object = value as? [String: Any] else { throw Malformed() }
        return object
    }

    private static func string(_ object: [String: Any], _ key: String) throws -> String {
        guard let text = object[key] as? String else { throw Malformed() }
        return text
    }

    private static func optionalString(_ object: [String: Any], _ key: String) throws -> String? {
        guard let value = object[key], !(value is NSNull) else { return nil }
        guard let text = value as? String else { throw Malformed() }
        return text
    }

    private static func defaultedString(_ object: [String: Any], _ key: String) throws -> String {
        guard let value = object[key] else { return "" }
        guard let text = value as? String else { throw Malformed() }
        return text
    }

    private static func integer(_ value: Any?) throws -> Int64 {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue == number.doubleValue.rounded(), let exact = Int64(exactly: number.doubleValue) ?? Optional(number.int64Value),
              Double(exact) == number.doubleValue else { throw Malformed() }
        return exact
    }

    private static func strings(_ object: [String: Any], _ key: String) throws -> [String] {
        guard let value = object[key] else { return [] }
        guard let list = value as? [Any] else { throw Malformed() }
        return try list.map { item in
            guard let text = item as? String else { throw Malformed() }
            return text
        }
    }

    private static func list<T>(_ object: [String: Any], _ key: String, _ read: (Any) throws -> T) throws -> [T] {
        guard let value = object[key] else { return [] }
        guard let list = value as? [Any] else { throw Malformed() }
        return try list.map(read)
    }

    private static func dependency(_ value: Any) throws -> PackageDependency {
        let object = try object(value)
        return PackageDependency(id: try string(object, "id"), version: try optionalString(object, "version"))
    }

    private static func version(_ value: Any) throws -> PackageVersion {
        let object = try object(value)
        var requires = PackageRequirements()
        if let value = object["requires"] {
            let member = try self.object(value)
            requires = PackageRequirements(agent: try optionalString(member, "agent"), app: try optionalString(member, "app"))
        }
        return PackageVersion(
            version: try string(object, "version"),
            released: try optionalString(object, "released"),
            url: try string(object, "url"),
            size: try integer(object["size"]),
            sha256: try string(object, "sha256"),
            manifestSha256: try string(object, "manifestSha256"),
            requires: requires,
            depends: try list(object, "depends", dependency),
            flags: try strings(object, "flags"),
            signature: try optionalString(object, "signature")
        )
    }

    private static func package(_ value: Any) throws -> CataloguePackage {
        let object = try object(value)
        var package = CataloguePackage(id: try string(object, "id"), name: try string(object, "name"))
        package.summary = try defaultedString(object, "summary")
        package.author = try defaultedString(object, "author")
        package.category = try defaultedString(object, "category")
        package.icon = try optionalString(object, "icon")
        package.details = try optionalString(object, "details")
        package.versions = try list(object, "versions", version)
        return package
    }

    /// The versions the package `value` publishes under `channels.prerelease`, each read on its own.
    private static func prereleases(_ value: Any?) -> [PackageVersion] {
        guard let channels = (value as? [String: Any])?["channels"] as? [String: Any],
              let list = channels["prerelease"] as? [Any] else { return [] }
        return list.compactMap { try? version($0) }
    }

    private static func newestFirst(_ versions: [PackageVersion]) -> [(SemVer, PackageVersion)] {
        let parsed = versions.compactMap { version in SemVer(version.version).map { ($0, version) } }
        // A stable sort, as the published order breaks a tie.
        return parsed.enumerated().sorted { a, b in
            let order = a.element.0.compare(b.element.0)
            return order != 0 ? order > 0 : a.offset < b.offset
        }.map(\.element)
    }

    private static func sorted(_ package: CataloguePackage) -> CataloguePackage? {
        let versions = newestFirst(package.versions)
        let prereleases = newestFirst(package.prereleases).filter { pre in !versions.contains { $0.0 == pre.0 } }
        if versions.isEmpty && prereleases.isEmpty { return nil }
        var out = package
        out.versions = versions.map(\.1)
        out.prereleases = prereleases.map(\.1)
        return out
    }

    private static func signed(_ versions: [PackageVersion]) -> [PackageVersion] {
        versions.filter { $0.signature.flatMap { Hex.decodeStrict($0, count: Ed25519.signatureBytes) } != nil }
    }

    private static func unsigned(_ versions: [PackageVersion]) -> [PackageVersion] {
        versions.map { var version = $0; version.signature = nil; return version }
    }

    public static func parseIndex(_ bytes: Data) throws -> CatalogueIndex {
        let malformed = CatalogueFormatError("The catalogue index is malformed")
        guard let tree = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any] else { throw malformed }
        var index: CatalogueIndex
        let published: [Any]
        do {
            let source = try object(tree["source"])
            published = tree["packages"] == nil ? [] : try { guard let list = tree["packages"] as? [Any] else { throw Malformed() }; return list }()
            index = CatalogueIndex(
                schema: Int(try integer(tree["schema"])),
                source: CatalogueSourceInfo(id: try string(source, "id"), name: try string(source, "name")),
                serial: try integer(tree["serial"]),
                generated: try optionalString(tree, "generated"),
                packages: try published.map(package)
            )
        } catch {
            throw malformed
        }
        if index.schema != supportedSchema {
            throw CatalogueFormatError("Catalogue schema \(index.schema) isn't supported by this version of the app")
        }
        let official: [CataloguePackage] = index.packages.enumerated().compactMap { offset, package in
            var package = package
            package.versions = unsigned(package.versions)
            package.prereleases = unsigned(prereleases(published[offset]))
            return sorted(package)
        }
        var listed = Set(official.map(\.id))
        let community: [CataloguePackage] = ((tree["community"] as? [Any]) ?? []).compactMap { element in
            guard var package = try? package(element) else { return nil }
            if !ManifestParser.isPackageId(package.id) || package.id.hasPrefix(reservedPrefix) { return nil }
            package.versions = signed(package.versions)
            package.prereleases = signed(prereleases(element))
            package.community = true
            guard let kept = sorted(package), listed.insert(kept.id).inserted else { return nil }
            return kept
        }
        index.packages = official + community
        return index
    }

    private static func changelog(_ value: Any) throws -> ChangelogEntry {
        let object = try object(value)
        return ChangelogEntry(version: try string(object, "version"), notes: try strings(object, "notes"))
    }

    public static func parseDetails(_ bytes: Data) throws -> PackageDetails {
        let malformed = CatalogueFormatError("The package details is malformed")
        guard let tree = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any] else { throw malformed }
        do {
            var details = PackageDetails(id: try string(tree, "id"))
            details.description = try defaultedString(tree, "description")
            details.homepage = try optionalString(tree, "homepage")
            details.screenshots = try strings(tree, "screenshots")
            details.changelog = try list(tree, "changelog", changelog)
            let notes = ((tree["channels"] as? [String: Any])?["prerelease"] as? [Any]) ?? []
            details.prereleaseChangelog = notes.compactMap { try? changelog($0) }
            return details
        } catch {
            throw malformed
        }
    }
}

public extension Hex {
    /// The bytes `text` spells, or nil unless it is lowercase hex of exactly `count` bytes: the one form the
    /// protocol and the package format use.
    static func decodeStrict(_ text: String, count: Int) -> Data? {
        guard text.utf8.count == count * 2, text.utf8.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }) else { return nil }
        return decode(text, count: count)
    }
}
