// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
import Foundation

/// The official catalogue: where it is, and the keys it signs with. The same values as the Android app's.
public enum OfficialCatalogue {
    public static let address = "https://catalogue.nbtapps.com/v1/"
    /// Signs `index.json`.
    public static let indexKey = "8479c681125f7689611afb2d1cc185ba462fe51d4c52562a25b1a11f491ce208"
    /// Signs every package's manifest.
    public static let packageKey = "9ee0f6384ee29cdb6db26bd135d0391722134f849e9e42ab982cf93afb13051a"

    public static func source() -> HTTPSCatalogueSource {
        HTTPSCatalogueSource(base: URL(string: address)!, indexKey: Hex.decode(indexKey, count: 32)!, packageKey: Hex.decode(packageKey, count: 32)!)
    }
}

/// The catalogue could not be fetched or is not to be trusted. The message is shown to the user.
public struct CatalogueError: Error, LocalizedError, CustomStringConvertible {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
    public var errorDescription: String? { message }
}

/// A catalogue read over HTTPS: its index, checked against the source's index key, its details files, and its
/// archives.
///
///  - HTTPS only, redirects included, and at most five of those.
///  - A catalogue file is at most 4 MiB.
///  - A path is made of segments of `[A-Za-z0-9._-]`, none of them `.` or `..`.
///  - An index with a lower serial than the one already held is refused: a source does not go back.
public final class HTTPSCatalogueSource: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    public static let indexPath = "index.json"
    public static let indexSignaturePath = "index.json.sig"
    public static let maxFileBytes = 4 * 1024 * 1024
    public static let maxRedirects = 5
    public static let userAgent = "NBTApps"

    public let base: URL
    public let indexKey: Data
    public let packageKey: Data
    private var session: URLSession!
    private let lock = NSLock()
    private var redirects = [Int: Int]()

    public init(base: URL, indexKey: Data, packageKey: Data) {
        self.base = base
        self.indexKey = indexKey
        self.packageKey = packageKey
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.httpAdditionalHeaders = ["User-Agent": HTTPSCatalogueSource.userAgent]
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest) async -> URLRequest? {
        let count = lock.withLock { () -> Int in
            redirects[task.taskIdentifier, default: 0] += 1
            return redirects[task.taskIdentifier] ?? 0
        }
        return request.url?.scheme?.lowercased() == "https" && count <= HTTPSCatalogueSource.maxRedirects ? request : nil
    }

    private static func isPath(_ path: String) -> Bool {
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        return !segments.isEmpty && segments.allSatisfy { segment in
            !segment.isEmpty && segment != "." && segment != ".." && segment.utf8.allSatisfy { c in
                (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x2E || c == 0x5F || c == 0x2D
            }
        }
    }

    private func request(_ url: URL) throws -> URLRequest {
        guard url.scheme?.lowercased() == "https" else { throw CatalogueError("The catalogue names an address that isn't HTTPS") }
        return URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 30)
    }

    /// One file of the catalogue, by its path under the source's `v1/` folder.
    public func fetch(_ path: String) async throws -> Data {
        guard HTTPSCatalogueSource.isPath(path) else { throw CatalogueError("The catalogue names a path that isn't allowed: \(path)") }
        let url = base.appendingPathComponent(path)
        let (bytes, response): (URLSession.AsyncBytes, URLResponse)
        do {
            (bytes, response) = try await session.bytes(for: try request(url))
        } catch let error as CatalogueError {
            throw error
        } catch {
            throw CatalogueError("Couldn't reach \(url.host ?? "the catalogue"): \(error.localizedDescription)")
        }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw CatalogueError("\(url.host ?? "The catalogue") answered \((response as? HTTPURLResponse)?.statusCode ?? 0) for \(path)")
        }
        if response.expectedContentLength > Int64(HTTPSCatalogueSource.maxFileBytes) { throw CatalogueError("\(path) is too large to be a catalogue file") }
        var data = Data()
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count > HTTPSCatalogueSource.maxFileBytes { throw CatalogueError("\(path) is too large to be a catalogue file") }
            }
        } catch let error as CatalogueError {
            throw error
        } catch {
            throw CatalogueError("Couldn't reach \(url.host ?? "the catalogue"): \(error.localizedDescription)")
        }
        return data
    }

    /// The index, fetched and checked: signed by the source's index key over its exact bytes, and not older than
    /// `lastSerial`.
    public func index(lastSerial: Int64? = nil) async throws -> (index: CatalogueIndex, bytes: Data) {
        let bytes = try await fetch(HTTPSCatalogueSource.indexPath)
        let signature = try await fetch(HTTPSCatalogueSource.indexSignaturePath)
        return (try verifiedIndex(bytes, signature: signature, lastSerial: lastSerial), bytes)
    }

    /// Checks an index's bytes against its signature and reads it.
    public func verifiedIndex(_ bytes: Data, signature: Data, lastSerial: Int64? = nil) throws -> CatalogueIndex {
        guard Ed25519.verify(publicKey: indexKey, message: bytes, signature: signature) else {
            throw CatalogueError("The catalogue's signature doesn't match. It was not used.")
        }
        let index: CatalogueIndex
        do {
            index = try CatalogueParser.parseIndex(bytes)
        } catch let error as CatalogueFormatError {
            throw CatalogueError(error.message)
        }
        if let lastSerial, index.serial < lastSerial {
            throw CatalogueError("The catalogue is older than the one this app already has. It was not used.")
        }
        return index
    }

    public func details(_ package: CataloguePackage) async throws -> PackageDetails {
        let path = package.details ?? "details/\(package.id).json"
        do {
            let details = try CatalogueParser.parseDetails(try await fetch(path))
            guard details.id == package.id else { throw CatalogueError("The package details are for another package") }
            return details
        } catch let error as CatalogueFormatError {
            throw CatalogueError(error.message)
        }
    }

    /// The address of a file the catalogue names: absolute, or relative to the source's `v1/` folder.
    public func resolve(_ address: String) throws -> URL {
        guard let url = URL(string: address, relativeTo: base)?.absoluteURL, url.scheme?.lowercased() == "https" else {
            throw CatalogueError("The catalogue names an address that isn't HTTPS")
        }
        return url
    }

    /// Downloads the archive at `address` to `destination`, at most `limit` bytes of it, telling `progress` how many
    /// have come.
    public func download(_ address: String, to destination: URL, limit: Int64, progress: @Sendable @escaping (Int64) -> Void = { _ in }) async throws {
        let url = try resolve(address)
        let (bytes, response): (URLSession.AsyncBytes, URLResponse)
        do {
            (bytes, response) = try await session.bytes(for: try request(url))
        } catch let error as CatalogueError {
            throw error
        } catch {
            throw CatalogueError("Couldn't reach \(url.host ?? "the catalogue"): \(error.localizedDescription)")
        }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw CatalogueError("\(url.host ?? "The catalogue") answered \((response as? HTTPURLResponse)?.statusCode ?? 0) for the package")
        }
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let file = try FileHandle(forWritingTo: destination)
        defer { try? file.close() }
        var buffer = Data()
        buffer.reserveCapacity(64 * 1024)
        var total: Int64 = 0
        do {
            for try await byte in bytes {
                buffer.append(byte)
                if buffer.count == 64 * 1024 {
                    total += Int64(buffer.count)
                    if total > limit { throw CatalogueError("The package is larger than the catalogue says") }
                    try file.write(contentsOf: buffer)
                    buffer.removeAll(keepingCapacity: true)
                    progress(total)
                }
            }
            total += Int64(buffer.count)
            if total > limit { throw CatalogueError("The package is larger than the catalogue says") }
            try file.write(contentsOf: buffer)
            progress(total)
        } catch let error as CatalogueError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw CatalogueError("The download stopped: \(error.localizedDescription)")
        }
    }
}
