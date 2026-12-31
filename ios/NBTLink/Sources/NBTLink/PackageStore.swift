// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
import Foundation

/// A package the phone holds, ready to hand to an agent: a verified archive in the store's folder.
public struct StoredPackage: Equatable, Sendable, Codable, Identifiable {
    public var id: String
    public var name: String
    public var version: String
    /// SHA-256 of the archive: its name in the store.
    public var sha256: String
    public var size: Int64
    public var manifestSha256: String
    /// 128 hex characters: the signature that was checked.
    public var signature: String
    /// Hex of the key that verified it.
    public var key: String
    public var detachedSignature: Bool
    public var flags: [String]
    public var depends: [PackageDependency]
    public var requiresAgent: String?
    public var laterFormat: Bool

    public var offer: JobOffer {
        JobOffer(id: id, version: version, sha256: sha256, size: size, manifestSha256: manifestSha256, signature: signature, detached: detachedSignature)
    }
}

/// The phone's packages: each a verified `.nbtpkg` named by its hash, with its manifest's exact bytes and a small
/// record beside it. It mirrors the Android app's `PackageStore`.
public actor PackageStore {
    public let folder: URL
    private let trustedKeys: [Data]
    private var packages = [String: StoredPackage]()

    public init(folder: URL, trustedKeys: [Data]) {
        self.folder = folder
        self.trustedKeys = trustedKeys
        let files = FileManager.default
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        for url in (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            switch url.pathExtension {
            // A download or a copy that never finished.
            case "part": try? files.removeItem(at: url)
            case "json":
                if let data = try? Data(contentsOf: url), let stored = try? JSONDecoder().decode(StoredPackage.self, from: data),
                   files.fileExists(atPath: folder.appendingPathComponent("\(stored.sha256).nbtpkg").path),
                   files.fileExists(atPath: folder.appendingPathComponent("\(stored.sha256).manifest").path) {
                    packages[stored.sha256] = stored
                }
            default: break
            }
        }
    }

    public func all() -> [StoredPackage] { packages.values.sorted { ($0.id, $0.version) < ($1.id, $1.version) } }

    public func find(sha256: String) -> StoredPackage? { packages[sha256] }

    public func find(id: String, version: String) -> StoredPackage? { packages.values.first { $0.id == id && $0.version == version } }

    public func archive(_ package: StoredPackage) -> URL { folder.appendingPathComponent("\(package.sha256).nbtpkg") }

    /// A fresh place for a download to land, inside the store's folder.
    public func temporaryFile() -> URL { folder.appendingPathComponent("\(UUID().uuidString).part") }

    /// The two blobs the agent fetches for `package`: its archive and its manifest.
    public func blobs(_ package: StoredPackage) throws -> [String: Blob] {
        let manifest = try Data(contentsOf: folder.appendingPathComponent("\(package.sha256).manifest"))
        return [package.sha256: .file(archive(package), size: package.size), package.manifestSha256: .bytes(manifest)]
    }

    /// Verifies the archive at `file` and takes it into the store, moving it. With `expected`, it must be the
    /// archive that catalogue entry pins, and the entry's detached signature, if it has one, is the one checked.
    ///
    /// - Throws: `PackageFormatError` if the file is refused. The file is deleted either way.
    @discardableResult
    public func add(file: URL, expected: (packageId: String, version: PackageVersion)? = nil) throws -> StoredPackage {
        defer { try? FileManager.default.removeItem(at: file) }
        let detached = try expected?.version.signature.map { text -> Data in
            guard let bytes = Hex.decodeStrict(text, count: Ed25519.signatureBytes) else {
                throw PackageFormatError("The catalogue's signature for the package isn't 64 bytes long", code: PackageFormatError.badSignature)
            }
            return bytes
        }
        let verified = try PackageArchive.verify(file: file, trustedKeys: trustedKeys, detachedSignature: detached)
        if let expected { try verified.requireMatches(packageId: expected.packageId, version: expected.version) }
        if !AppVersion.takes(verified.manifest.requires.app) {
            throw PackageFormatError("\(verified.manifest.name) \(verified.manifest.version) needs a newer version of this app")
        }
        let stored = StoredPackage(
            id: verified.manifest.id, name: verified.manifest.name, version: verified.manifest.version, sha256: verified.sha256,
            size: verified.size, manifestSha256: verified.manifestSha256, signature: Hex.encode(verified.signature), key: Hex.encode(verified.key),
            detachedSignature: detached != nil, flags: verified.manifest.flags, depends: verified.manifest.depends,
            requiresAgent: verified.manifest.requires.agent, laterFormat: verified.manifest.laterFormat)
        let files = FileManager.default
        let archive = folder.appendingPathComponent("\(stored.sha256).nbtpkg")
        try? files.removeItem(at: archive)
        try files.moveItem(at: file, to: archive)
        try verified.manifestBytes.write(to: folder.appendingPathComponent("\(stored.sha256).manifest"), options: .atomic)
        try JSONEncoder().encode(stored).write(to: folder.appendingPathComponent("\(stored.sha256).json"), options: .atomic)
        packages[stored.sha256] = stored
        return stored
    }

    public func remove(_ package: StoredPackage) {
        packages[package.sha256] = nil
        for suffix in ["nbtpkg", "manifest", "json"] {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent("\(package.sha256).\(suffix)"))
        }
    }

    /// The version `version` of `package` from the catalogue: out of the store if it is held, or else downloaded,
    /// verified and stored.
    public func obtain(package: CataloguePackage, version: PackageVersion, from source: HTTPSCatalogueSource,
                       progress: @Sendable @escaping (Int64) -> Void = { _ in }) async throws -> StoredPackage {
        if let held = packages[version.sha256], held.id == package.id, held.version == version.version { return held }
        let part = temporaryFile()
        do {
            try await source.download(version.url, to: part, limit: version.size, progress: progress)
        } catch {
            try? FileManager.default.removeItem(at: part)
            throw error
        }
        return try add(file: part, expected: (package.id, version))
    }
}

/// Works out what must be installed along with a package: its dependencies that are neither installed nor already
/// chosen, each at the newest version that fits. It mirrors the Android app's `Resolver`, without its pre-release
/// advice: a dependency only a pre-release satisfies counts as unavailable unless pre-releases are switched on.
public enum Resolver {
    public struct Needed: Equatable, Sendable {
        public var package: CataloguePackage
        public var version: PackageVersion
        public init(package: CataloguePackage, version: PackageVersion) {
            self.package = package
            self.version = version
        }
    }

    public struct Resolution: Sendable {
        /// What to install, dependencies first and the target last.
        public var needed: [Needed]
        public var unavailable: [PlanMissing]
    }

    public static func suitsAgent(_ version: PackageVersion, agentVersion: String?) -> Bool {
        guard let agentVersion else { return true }
        return VersionRange.matches(agentVersion, range: version.agentRange)
    }

    public static func suits(_ version: PackageVersion, agentVersion: String?) -> Bool {
        AppVersion.takes(version.requires.app) && suitsAgent(version, agentVersion: agentVersion)
    }

    /// The newest version of `package` on offer that this app and that agent take.
    public static func best(_ package: CataloguePackage, agentVersion: String?, prerelease: Bool = false) -> PackageVersion? {
        package.offered(prerelease: prerelease).first { suits($0, agentVersion: agentVersion) }
    }

    public static func resolve(index: CatalogueIndex, target: Needed, installed: [InstalledPackage], agentVersion: String?,
                               prereleases: Set<String> = []) -> Resolution {
        var order = [String]()
        var chosen = [String: Needed]()
        var unavailable = [PlanMissing]()
        var visiting = Set<String>()

        func pick(_ package: CataloguePackage, range: String?, installed: SemVer?) -> PackageVersion? {
            package.offered(prerelease: prereleases.contains(package.id)).first { candidate in
                guard let version = SemVer(candidate.version) else { return false }
                return VersionRange.matches(candidate.version, range: range) && suits(candidate, agentVersion: agentVersion)
                    && (installed.map { version >= $0 } ?? true)
            }
        }

        func visit(_ item: Needed) {
            // A cycle is the agent's to refuse; here it must only not loop.
            guard visiting.insert(item.package.id).inserted else { return }
            for dependency in item.version.depends {
                let installedVersion = installed.first { $0.id == dependency.id }?.version
                if let have = chosen[dependency.id]?.version.version ?? installedVersion, VersionRange.matches(have, range: dependency.version) { continue }
                guard let package = index.package(dependency.id),
                      let version = pick(package, range: dependency.version, installed: installedVersion.flatMap { SemVer($0) }) else {
                    unavailable.append(PlanMissing(id: dependency.id, version: dependency.version, requiredBy: item.package.id))
                    continue
                }
                let needed = Needed(package: package, version: version)
                visit(needed)
                if chosen[dependency.id] == nil { order.append(dependency.id) }
                chosen[dependency.id] = needed
            }
            visiting.remove(item.package.id)
        }

        visit(target)
        let dependencies = order.filter { $0 != target.package.id }.compactMap { chosen[$0] }
        return Resolution(needed: dependencies + [target], unavailable: unavailable)
    }
}
