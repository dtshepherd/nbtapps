// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
import Foundation
import NBTLink
import Observation

/// The catalogue as the app holds it, and the packages it has downloaded.
///
/// The index is kept on disk with its signature, and both are checked again each time they are read: the copy on
/// disk is trusted no more than one from the network. A catalogue older than the one held is refused.
@MainActor
@Observable
final class Library {
    private(set) var index: CatalogueIndex?
    private(set) var loading = false
    private(set) var problem: String?
    private(set) var fetchedAt: Date?

    @ObservationIgnored let source = OfficialCatalogue.source()
    @ObservationIgnored let store: PackageStore
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private var details = [String: PackageDetails]()

    /// How old the index may be before it is fetched again unasked, and how soon after a failure.
    private static let staleAfter: TimeInterval = 30 * 60
    private static let retryAfter: TimeInterval = 60
    @ObservationIgnored private var failedAt: Date?

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        folder = support.appendingPathComponent("catalogue")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = PackageStore(folder: support.appendingPathComponent("packages"), trustedKeys: [source.packageKey])
        if let bytes = try? Data(contentsOf: folder.appendingPathComponent("index.json")),
           let signature = try? Data(contentsOf: folder.appendingPathComponent("index.json.sig")),
           let held = try? source.verifiedIndex(bytes, signature: signature) {
            index = held
            fetchedAt = (try? folder.appendingPathComponent("index.json").resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        }
    }

    func refreshIfStale() async {
        if let fetchedAt, Date().timeIntervalSince(fetchedAt) < Library.staleAfter { return }
        if let failedAt, Date().timeIntervalSince(failedAt) < Library.retryAfter { return }
        await refresh()
    }

    func refresh() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let bytes = try await source.fetch(HTTPSCatalogueSource.indexPath)
            let signature = try await source.fetch(HTTPSCatalogueSource.indexSignaturePath)
            index = try source.verifiedIndex(bytes, signature: signature, lastSerial: index?.serial)
            try? bytes.write(to: folder.appendingPathComponent("index.json"), options: .atomic)
            try? signature.write(to: folder.appendingPathComponent("index.json.sig"), options: .atomic)
            fetchedAt = Date()
            failedAt = nil
            problem = nil
            details.removeAll()
        } catch {
            failedAt = Date()
            problem = (error as? CatalogueError)?.message ?? error.localizedDescription
        }
    }

    func details(of package: CataloguePackage) async -> PackageDetails? {
        if let held = details[package.id] { return held }
        let fetched = try? await source.details(package)
        details[package.id] = fetched
        return fetched
    }
}
