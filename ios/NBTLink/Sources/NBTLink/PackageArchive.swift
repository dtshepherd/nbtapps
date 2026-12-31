// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
import CryptoKit
import Foundation
import zlib

/// Ed25519 signature verification (RFC 8032). The app only ever verifies: a catalogue index against its source's
/// index key, and a package's manifest against the source's package key.
///
/// CryptoKit does the work. The head-unit agent verifies with TweetNaCl plus a check that the second half of the
/// signature is below the group order. The two agree on every signature an honest signer makes; they can differ
/// on keys and signatures built to sit on the edges. The agent's answer is the one that decides what is
/// installed; for a package the app's check only saves a transfer the agent would refuse.
public enum Ed25519 {
    public static let keyBytes = 32
    public static let signatureBytes = 64

    public static func verify(publicKey: Data, message: Data, signature: Data) -> Bool {
        guard publicKey.count == keyBytes, signature.count == signatureBytes,
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey) else { return false }
        return key.isValidSignature(signature, for: message)
    }

    /// The first 16 hex characters of the SHA-256 of a public key, in four groups: what the app and the car's
    /// prompt both show for a source's key.
    public static func fingerprint(_ publicKey: Data) -> String {
        let hex = Array(Hex.encode(SHA256.hash(data: publicKey)).prefix(16))
        return stride(from: 0, to: hex.count, by: 4).map { String(hex[$0..<min($0 + 4, hex.count)]) }.joined(separator: " ")
    }
}

/// A `.nbtpkg` that passed `PackageArchive.verify`.
public struct VerifiedPackage: Sendable {
    public let manifest: PackageManifest
    /// The exact bytes of `manifest.json`: what `manifestSha256` and `signature` cover, and what the agent fetches.
    public let manifestBytes: Data
    public let manifestSha256: String
    /// SHA-256 of the archive file.
    public let sha256: String
    /// Size of the archive file in bytes.
    public let size: Int64
    /// The 64 bytes of the signature that was checked: the detached one, or else `manifest.sig`.
    public let signature: Data
    /// The trusted key that verified `signature`.
    public let key: Data

    /// Checks that this is the archive the index entry `version` of package `packageId` pins.
    public func requireMatches(packageId: String, version: PackageVersion) throws {
        if size != version.size || sha256 != version.sha256 {
            throw PackageFormatError("The package isn't the file the catalogue lists")
        }
        if manifestSha256 != version.manifestSha256 {
            throw PackageFormatError("The package's manifest isn't the one the catalogue lists")
        }
        if manifest.id != packageId || manifest.version != version.version {
            throw PackageFormatError("The package says it is \(manifest.id) \(manifest.version), not \(packageId) \(version.version)")
        }
    }
}

/// Reads `.nbtpkg` files. A package is a zip archive used as a plain container under a strict profile:
///
///  - `manifest.json` is the first entry and `manifest.sig` the second: the source's Ed25519 signature, 64 bytes,
///    over the exact bytes of the manifest. A catalogue may instead give a detached signature over those bytes:
///    that one is then checked, and `manifest.sig` is not read (it may be missing), though where it is present it
///    is still the second entry
///  - every other file is listed in the manifest's `contents` with its size and the SHA-256 of its uncompressed
///    bytes, and nothing unlisted is present
///  - entries are stored or deflated; no zip64, no encryption, no data descriptor, no duplicate name, no archive
///    comment
///  - each header in front of a file matches the central directory, and entries sit one after another in
///    directory order from the first byte of the file, with nothing between them or after the end record
///  - names are relative, use `/`, have no empty, `.` or `..` segment and are at most 255 bytes long; folder
///    entries are ignored
///
/// The archive is parsed here, not with a zip library, so that anything outside the profile is refused, not
/// tolerated. The head-unit agent (`agent/package.cpp`) and the Android app enforce the same rules in the same
/// order, and all are tested against one set of good and broken packages.
public enum PackageArchive {
    public static let manifestName = "manifest.json"
    public static let signatureName = "manifest.sig"

    private static let endRecordSignature: UInt32 = 0x0605_4b50
    private static let endRecordBytes = 22
    private static let directorySignature: UInt32 = 0x0201_4b50
    private static let directoryHeaderBytes = 46
    private static let localSignature: UInt32 = 0x0403_4b50
    private static let localHeaderBytes = 30
    private static let methodStored = 0
    private static let methodDeflated = 8
    /// Bit 0: encrypted. Bit 6: strong encryption. Bit 13: directory values masked.
    private static let encryptionFlags = 0x2041
    /// Bit 3: the sizes follow the data instead of standing in the header in front of it.
    private static let descriptorFlag = 0x0008
    private static let zip64U16 = 0xFFFF
    private static let zip64U32: Int64 = 0xFFFF_FFFF
    private static let bufferBytes = 64 * 1024

    private final class Entry {
        let name: String
        let nameBytes: [UInt8]
        let flags: Int
        let method: Int
        let crc: UInt32
        let compressedSize: Int64
        let size: Int64
        let localHeaderOffset: Int64
        var sha256 = Data()
        var isFolder: Bool { nameBytes.last == 0x2F }

        init(name: String, nameBytes: [UInt8], flags: Int, method: Int, crc: UInt32, compressedSize: Int64, size: Int64, localHeaderOffset: Int64) {
            self.name = name
            self.nameBytes = nameBytes
            self.flags = flags
            self.method = method
            self.crc = crc
            self.compressedSize = compressedSize
            self.size = size
            self.localHeaderOffset = localHeaderOffset
        }
    }

    private static func fail(_ message: String, _ code: String = PackageFormatError.badArchive) -> PackageFormatError {
        PackageFormatError(message, code: code)
    }

    /// Reads a stretch of the file from front to back. With a hash given, every byte that passes goes into it.
    private struct Cursor {
        let file: FileHandle
        private(set) var at: Int64
        let end: Int64
        var hash: SHA256?
        private var buffer = [UInt8]()
        private var used = 0

        init(_ file: FileHandle, begin: Int64, end: Int64, hash: SHA256?) {
            self.file = file
            self.at = begin
            self.end = end
            self.hash = hash
        }

        /// The next bytes, at most `max` of them: at least one unless the stretch has ended.
        mutating func next(_ max: Int64) throws -> ArraySlice<UInt8> {
            if used == buffer.count {
                let want = Int(Swift.min(end - at, Int64(PackageArchive.bufferBytes)))
                used = 0
                buffer = []
                if want > 0 {
                    try file.seek(toOffset: UInt64(at))
                    var got = [UInt8]()
                    while got.count < want {
                        guard let more = try file.read(upToCount: want - got.count), !more.isEmpty else { break }
                        got.append(contentsOf: more)
                    }
                    if got.count != want { throw CocoaError(.fileReadCorruptFile) }
                    buffer = got
                }
            }
            let count = Int(Swift.min(Int64(buffer.count - used), max))
            let slice = buffer[used..<(used + count)]
            if count > 0 { slice.withUnsafeBytes { hash?.update(bufferPointer: $0) } }
            used += count
            at += Int64(count)
            return slice
        }

        mutating func take(_ count: Int) throws -> [UInt8] {
            var out = [UInt8]()
            out.reserveCapacity(count)
            while out.count < count {
                let slice = try next(Int64(count - out.count))
                if slice.isEmpty { throw CocoaError(.fileReadCorruptFile) }
                out.append(contentsOf: slice)
            }
            return out
        }

        mutating func skip(_ length: Int64) throws {
            var left = length
            while left > 0 {
                let slice = try next(left)
                if slice.isEmpty { throw CocoaError(.fileReadCorruptFile) }
                left -= Int64(slice.count)
            }
        }
    }

    private static func u16(_ bytes: [UInt8], _ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 }
    private static func u32(_ bytes: [UInt8], _ at: Int) -> Int64 { Int64(u16(bytes, at)) | Int64(u16(bytes, at + 2)) << 16 }

    /// Checks `file` against the container profile, its signature against `trustedKeys` and its files against its
    /// own manifest, reading every byte of it.
    ///
    /// A package that passes is intact, self-consistent and signed by one of the keys. Whether it is the one a
    /// catalogue lists is a separate question: see `VerifiedPackage.requireMatches`. With `detachedSignature`,
    /// that is the signature checked over the manifest, in place of `manifest.sig`.
    ///
    /// - Throws: `PackageFormatError` if the file is refused; another error if it cannot be read.
    public static func verify(file url: URL, trustedKeys: [Data], detachedSignature: Data? = nil) throws -> VerifiedPackage {
        let archive = try FileHandle(forReadingFrom: url)
        defer { try? archive.close() }

        // 1. The container. With no archive comment the end record is exactly the last 22 bytes.
        let length = Int64(try archive.seekToEnd())
        if length < Int64(endRecordBytes) { throw fail("The file is too short to be a package") }
        try archive.seek(toOffset: UInt64(length - Int64(endRecordBytes)))
        let end = [UInt8](try archive.read(upToCount: endRecordBytes) ?? Data())
        if end.count != endRecordBytes || UInt32(u32(end, 0)) != endRecordSignature {
            throw fail("The file isn't a package, or it is cut short")
        }
        let disk = u16(end, 4)
        let directoryDisk = u16(end, 6)
        let entriesOnDisk = u16(end, 8)
        let entryCount = u16(end, 10)
        let directoryBytes = u32(end, 12)
        let directoryOffset = u32(end, 16)
        let commentBytes = u16(end, 20)
        if entryCount == zip64U16 || directoryBytes == zip64U32 || directoryOffset == zip64U32 {
            throw fail("The package uses zip64, which isn't allowed")
        }
        if disk != 0 || directoryDisk != 0 || entriesOnDisk != entryCount || commentBytes != 0 {
            throw fail("The package's archive layout isn't allowed")
        }
        if directoryOffset + directoryBytes != length - Int64(endRecordBytes) { throw fail("The package's file list is damaged") }

        let entries = try readDirectory(archive, offset: directoryOffset, bytes: directoryBytes, count: entryCount)
        let read = try readEntries(archive, entries, directoryOffset: directoryOffset, length: length)

        // 2. The manifest is the first entry.
        if entries.isEmpty || entries[0].name != manifestName { throw fail("The package doesn't start with its manifest") }
        if entries[0].size > Int64(ManifestParser.maxManifestBytes) {
            throw fail("The package's manifest is too large", PackageFormatError.badManifest)
        }
        guard let manifestBytes = read.manifest else { throw fail("The package doesn't start with its manifest") }

        // 3. The signature is the second, and is checked before the manifest is parsed. A detached one is checked
        //    in its place, and manifest.sig is then not read; where it is present, it is still the second entry.
        let hasSignature = entries.count >= 2 && entries[1].name == signatureName
        if !hasSignature && entries.contains(where: { $0.name == signatureName }) {
            throw fail("The package's signature isn't where it belongs")
        }
        let signature: Data
        if let detachedSignature {
            guard detachedSignature.count == Ed25519.signatureBytes else {
                throw fail("The catalogue's signature for the package isn't 64 bytes long", PackageFormatError.badSignature)
            }
            signature = detachedSignature
        } else if !hasSignature {
            throw fail("The package isn't signed", PackageFormatError.badSignature)
        } else {
            guard let own = read.signature else { throw fail("The package's signature isn't 64 bytes long", PackageFormatError.badSignature) }
            signature = own
        }
        guard let key = trustedKeys.first(where: { Ed25519.verify(publicKey: $0, message: manifestBytes, signature: signature) }) else {
            throw fail("The package isn't signed by a key this app trusts", PackageFormatError.badSignature)
        }

        // 4. The manifest.
        let manifest = try ManifestParser.parse(manifestBytes)

        // 5. The files are exactly the ones the manifest lists.
        var files = [[UInt8]: Entry]()
        for entry in entries.dropFirst(hasSignature ? 2 : 1) where !entry.isFolder { files[entry.nameBytes] = entry }
        for content in manifest.contents {
            guard let entry = files[Array(content.path.utf8)] else {
                throw fail("The package's manifest lists \(content.path), which isn't in the package")
            }
            if entry.size != content.size || Hex.encode(entry.sha256) != content.sha256 {
                throw fail("\(content.path) isn't the file the package's manifest describes")
            }
        }
        if files.count != manifest.contents.count {
            let listed = Set(manifest.contents.map { Array($0.path.utf8) })
            let extra = files.values.first { !listed.contains($0.nameBytes) }?.name ?? "a file"
            throw fail("The package holds \(extra), which its manifest doesn't list")
        }

        return VerifiedPackage(
            manifest: manifest,
            manifestBytes: manifestBytes,
            manifestSha256: Hex.encode(entries[0].sha256),
            sha256: read.archiveSha256,
            size: length,
            signature: signature,
            key: key
        )
    }

    /// Reads the central directory, refusing everything the profile leaves out.
    private static func readDirectory(_ archive: FileHandle, offset: Int64, bytes: Int64, count: Int) throws -> [Entry] {
        let damaged = "The package's file list is damaged"
        let end = offset + bytes
        var cursor = Cursor(archive, begin: offset, end: end, hash: nil)
        var names = Set<[UInt8]>()
        var entries = [Entry]()
        for _ in 0..<count {
            if cursor.at + Int64(directoryHeaderBytes) > end { throw fail(damaged) }
            let header = try cursor.take(directoryHeaderBytes)
            let flags = u16(header, 8)
            let method = u16(header, 10)
            let crc = UInt32(u32(header, 16))
            let compressedSize = u32(header, 20)
            let size = u32(header, 24)
            let nameBytes = u16(header, 28)
            let extraBytes = u16(header, 30)
            let entryCommentBytes = u16(header, 32)
            let startDisk = u16(header, 34)
            let localHeaderOffset = u32(header, 42)
            if UInt32(u32(header, 0)) != directorySignature || cursor.at + Int64(nameBytes + extraBytes + entryCommentBytes) > end {
                throw fail(damaged)
            }
            if nameBytes > ManifestParser.maxPathBytes { throw fail("The package holds a path longer than 255 bytes") }
            let rawName = try cursor.take(nameBytes)
            try cursor.skip(Int64(extraBytes + entryCommentBytes))

            guard let name = String(validatingUTF8Bytes: rawName) else { throw fail("The package holds a file name that isn't valid text") }
            let folder = rawName.last == 0x2F
            if !ManifestParser.isRelativePath(name, folder: folder) { throw fail("The package holds a path that isn't allowed: \(name)") }
            if !names.insert(rawName).inserted { throw fail("The package holds \(name) twice") }
            if flags & encryptionFlags != 0 { throw fail("\(name) is encrypted, which isn't allowed") }
            if flags & descriptorFlag != 0 { throw fail("\(name) has its sizes after its data, which isn't allowed") }
            if method != methodStored && method != methodDeflated { throw fail("\(name) uses a compression that isn't allowed") }
            if compressedSize == zip64U32 || size == zip64U32 || localHeaderOffset == zip64U32 {
                throw fail("The package uses zip64, which isn't allowed")
            }
            if startDisk != 0 { throw fail("The package's archive layout isn't allowed") }
            if folder && (method != methodStored || compressedSize != 0 || size != 0) { throw fail("The folder entry \(name) holds data") }
            entries.append(Entry(name: name, nameBytes: rawName, flags: flags, method: method, crc: crc,
                                 compressedSize: compressedSize, size: size, localHeaderOffset: localHeaderOffset))
        }
        if cursor.at != end { throw fail(damaged) }
        return entries
    }

    /// Walks the entries from byte 0 to the directory, checking each header against the directory and each file
    /// against its size and CRC, and takes every file's SHA-256 on the way.
    private static func readEntries(
        _ archive: FileHandle, _ entries: [Entry], directoryOffset: Int64, length: Int64
    ) throws -> (manifest: Data?, signature: Data?, archiveSha256: String) {
        var cursor = Cursor(archive, begin: 0, end: directoryOffset, hash: SHA256())
        var manifest: Data?
        var signature: Data?
        var expected: Int64 = 0
        for (index, entry) in entries.enumerated() {
            let damaged = "\(entry.name) is damaged"
            if entry.localHeaderOffset != expected { throw fail("\(entry.name) isn't where the file before it ends") }
            if expected + Int64(localHeaderBytes) > directoryOffset { throw fail(damaged) }
            let header = try cursor.take(localHeaderBytes)
            let nameBytes = u16(header, 26)
            let extraBytes = u16(header, 28)
            let dataOffset = expected + Int64(localHeaderBytes + nameBytes + extraBytes)
            if UInt32(u32(header, 0)) != localSignature || dataOffset + entry.compressedSize > directoryOffset { throw fail(damaged) }
            let localName = try cursor.take(nameBytes)
            // Readers that trust this header and readers that trust the directory must see the same file.
            if u16(header, 6) != entry.flags || u16(header, 8) != entry.method || UInt32(u32(header, 14)) != entry.crc
                || u32(header, 18) != entry.compressedSize || u32(header, 22) != entry.size || localName != entry.nameBytes {
                throw fail("\(entry.name) is described in two different ways")
            }
            try cursor.skip(Int64(extraBytes))

            // The manifest and its signature are the only entries kept in memory, and only at sizes that can be right.
            let keepManifest = index == 0 && entry.name == manifestName && entry.size <= Int64(ManifestParser.maxManifestBytes)
            let keepSignature = index == 1 && entry.name == signatureName && entry.size == Int64(Ed25519.signatureBytes)
            var kept: Data? = keepManifest || keepSignature ? Data() : nil
            entry.sha256 = try readData(entry, &cursor, keep: &kept)
            if index == 0 { manifest = kept }
            if index == 1 { signature = kept }
            expected = dataOffset + entry.compressedSize
        }
        if expected != directoryOffset { throw fail("The package holds bytes that belong to no file") }

        // The rest of the archive's own hash: the directory and the end record.
        var rest = Cursor(archive, begin: directoryOffset, end: length, hash: cursor.hash)
        try rest.skip(length - directoryOffset)
        return (manifest, signature, Hex.encode(rest.hash!.finalize()))
    }

    /// Reads the data of `entry` from `cursor` and returns the SHA-256 of its uncompressed bytes.
    private static func readData(_ entry: Entry, _ cursor: inout Cursor, keep: inout Data?) throws -> Data {
        let damaged = fail("\(entry.name) is damaged")
        var hash = SHA256()
        var crc: uLong = crc32(0, nil, 0)
        var produced: Int64 = 0
        var remaining = entry.compressedSize
        func emit(_ bytes: UnsafeBufferPointer<UInt8>, _ keep: inout Data?) throws {
            produced += Int64(bytes.count)
            if produced > entry.size { throw damaged }
            hash.update(bufferPointer: UnsafeRawBufferPointer(bytes))
            crc = crc32(crc, bytes.baseAddress, uInt(bytes.count))
            keep?.append(bytes)
        }

        if entry.method == methodStored {
            if entry.compressedSize != entry.size { throw damaged }
            while remaining > 0 {
                let slice = try cursor.next(remaining)
                if slice.isEmpty { throw CocoaError(.fileReadCorruptFile) }
                remaining -= Int64(slice.count)
                try slice.withUnsafeBufferPointer { try emit($0, &keep) }
            }
        } else {
            var stream = z_stream()
            guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw damaged }
            defer { inflateEnd(&stream) }
            var output = [UInt8](repeating: 0, count: bufferBytes)
            var done = false
            while !done {
                // The stream must end exactly where the entry does: not before its last byte and not after it.
                if remaining == 0 { throw damaged }
                let slice = try cursor.next(remaining)
                if slice.isEmpty { throw CocoaError(.fileReadCorruptFile) }
                remaining -= Int64(slice.count)
                var input = Array(slice)
                try input.withUnsafeMutableBufferPointer { inputPointer in
                    stream.next_in = inputPointer.baseAddress
                    stream.avail_in = uInt(inputPointer.count)
                    while true {
                        let status: Int32 = output.withUnsafeMutableBufferPointer { outputPointer in
                            stream.next_out = outputPointer.baseAddress
                            stream.avail_out = uInt(outputPointer.count)
                            return inflate(&stream, Z_NO_FLUSH)
                        }
                        let got = output.count - Int(stream.avail_out)
                        if status != Z_OK && status != Z_STREAM_END && status != Z_BUF_ERROR { throw damaged }
                        if got > 0 { try output.withUnsafeBufferPointer { try emit(UnsafeBufferPointer(rebasing: $0[0..<got]), &keep) } }
                        if status == Z_STREAM_END {
                            if stream.avail_in != 0 || remaining != 0 { throw damaged }
                            done = true
                            break
                        }
                        if stream.avail_in == 0 && stream.avail_out != 0 { break }
                        if got == 0 { throw damaged }
                    }
                }
            }
        }
        if produced != entry.size || UInt32(truncatingIfNeeded: crc) != entry.crc { throw damaged }
        return Data(hash.finalize())
    }
}

extension String {
    /// The text `bytes` spell, or nil unless they are well-formed UTF-8.
    init?(validatingUTF8Bytes bytes: [UInt8]) {
        var decoder = UTF8()
        var iterator = bytes.makeIterator()
        var scalars = String.UnicodeScalarView()
        while true {
            switch decoder.decode(&iterator) {
            case .scalarValue(let scalar): scalars.append(scalar)
            case .emptyInput:
                self = String(scalars)
                return
            case .error: return nil
            }
        }
    }
}
