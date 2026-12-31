// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
import Foundation
import zlib

/// One file of a pull, as it turned out.
public struct PulledFile: Equatable, Sendable {
    public var file: AgentFile
    /// Its name in the ZIP, or nil if it is not in it.
    public var entry: String?
    public var bytes: Int64 = 0
    /// Where in the file the pull began: above 0 where only its end was asked for.
    public var offset: Int64 = 0
    /// The bytes that crossed the link for it.
    public var sent: Int64 = 0
    public var failure: String?
}

/// Fetches a package's log files from the head unit (`files.fetch`, compressed on the way) and puts them in one ZIP
/// with an `info.txt` that says what is in it. It mirrors the Android app's `LogPull`.
public struct LogPull: Sendable {
    public struct About: Sendable {
        public var packageName: String
        public var packageVersion: String?
        public var headUnitName: String
        public var agentVersion: String
        public init(packageName: String, packageVersion: String?, headUnitName: String, agentVersion: String) {
            self.packageName = packageName
            self.packageVersion = packageVersion
            self.headUnitName = headUnitName
            self.agentVersion = agentVersion
        }
    }

    private enum Chunk {
        case data(Data, last: Bool)
        case end(code: String?, message: String)
    }

    private final class Sink: StreamSink, @unchecked Sendable {
        let chunks: AsyncStream<Chunk>
        private let into: AsyncStream<Chunk>.Continuation
        init() { (chunks, into) = AsyncStream.makeStream(of: Chunk.self) }
        func onData(_ payload: Data, last: Bool) async {
            into.yield(.data(payload, last: last))
            if last { into.finish() }
        }
        func onEnd(code: String?, message: String) async {
            into.yield(.end(code: code, message: message))
            into.finish()
        }
    }

    public let client: AgentClient

    public init(client: AgentClient) { self.client = client }

    public static func wanted(_ file: AgentFile, tailBytes: Int64?) -> Int64 { tailBytes.map { min(file.size, $0) } ?? file.size }

    /// Pulls `files` of `package` into the ZIP at `zip`. A file that has gone or shrunk is left out and named in
    /// `info.txt`; the link ending fails the pull as a whole.
    public func run(package: String, files: [AgentFile], tailBytes: Int64? = nil, listingCut: Bool = false, about: About, zip: URL,
                    progress: @Sendable (_ file: Int, _ bytes: Int64, _ total: Int64) -> Void = { _, _, _ in }) async throws -> [PulledFile] {
        let total = files.reduce(0) { $0 + LogPull.wanted($1, tailBytes: tailBytes) }
        var done: Int64 = 0
        var results = [PulledFile]()
        var names = Set<String>()
        var writer = ZipWriter()
        for (index, file) in files.enumerated() {
            try Task.checkCancellation()
            progress(index + 1, done, total)
            let base = done
            let (came, data) = try await fetch(package: package, file: file, tailBytes: tailBytes) { progress(index + 1, base + $0, total) }
            done = base + LogPull.wanted(file, tailBytes: tailBytes)
            var result = came
            if came.failure == nil, let data {
                let entry = LogPull.unique(LogPull.entryName(package: package, path: file.path), &names)
                writer.add(name: entry, data: data, modified: file.modified > 0 ? Date(timeIntervalSince1970: TimeInterval(file.modified)) : Date())
                result.entry = entry
            }
            results.append(result)
        }
        let now = Date()
        writer.add(name: LogPull.unique("info.txt", &names),
                   data: Data(info(package: package, tailBytes: tailBytes, listingCut: listingCut, about: about, at: now, results: results).utf8), modified: now)
        try writer.finish().write(to: zip, options: .atomic)
        return results
    }

    private func fetch(package: String, file: AgentFile, tailBytes: Int64?, onBytes: (Int64) -> Void) async throws -> (PulledFile, Data?) {
        let offset = tailBytes.map { max(file.size - $0, 0) } ?? 0
        let sink = Sink()
        let fetch: FileFetch
        do {
            fetch = try await client.filesFetch(package: package, path: file.path, offset: offset > 0 ? offset : nil, sink: sink)
        } catch let error as RemoteError {
            // A file that went or shrank since it was listed. Anything else is about the pull as a whole.
            switch error.code {
            case "not-found": return (PulledFile(file: file, failure: "It is no longer on the head unit"), nil)
            case "out-of-range": return (PulledFile(file: file, failure: "It became shorter after it was listed"), nil)
            default: throw error
            }
        }
        // An empty file: nothing follows, and it goes into the ZIP as it is.
        guard let stream = fetch.stream else { return (PulledFile(file: file, offset: offset), Data()) }

        var open = true
        var inflater = Inflater(raw: fetch.compress == "deflate")
        var out = Data()
        var sent: Int64 = 0
        func failed(_ why: String) -> (PulledFile, Data?) { (PulledFile(file: file, offset: offset, sent: sent, failure: why), nil) }
        func stop() async { if open { try? await client.filesCancel(stream: stream) } }
        for await chunk in sink.chunks {
            if Task.isCancelled {
                await stop()
                throw CancellationError()
            }
            switch chunk {
            case .end(let code, let message):
                open = false
                // The link ended: there is no next file to fetch either.
                if code == nil { throw LinkClosedError(message.isEmpty ? "The link to the head unit was lost" : message) }
                return failed("The head unit couldn't read it to the end")
            case .data(let bytes, let last):
                if last { open = false }
                sent += Int64(bytes.count)
                var damaged = inflater.take(bytes, into: &out, limit: fetch.size)
                if damaged == nil && last && !inflater.finished { damaged = "its compressed data stopped before its end" }
                if let damaged {
                    await stop()
                    return failed("It came damaged: \(damaged)")
                }
                onBytes(Int64(out.count))
                if last {
                    if Int64(out.count) != fetch.size { return failed("It came damaged: \(out.count) bytes of \(fetch.size)") }
                    return (PulledFile(file: file, bytes: Int64(out.count), offset: offset, sent: sent), out)
                }
            }
        }
        throw LinkClosedError("The link to the head unit was lost")
    }

    /// Raw deflate (RFC 1951) taken apart as it comes; or, where the agent sent the file as it is, a plain copy.
    private struct Inflater {
        private final class Stream {
            var z = z_stream()
            let ok: Bool
            init() { ok = inflateInit2_(&z, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK }
            deinit { if ok { inflateEnd(&z) } }
        }
        private let stream: Stream?
        private(set) var finished: Bool

        init(raw: Bool) {
            stream = raw ? Stream() : nil
            finished = !raw
        }

        mutating func take(_ bytes: Data, into out: inout Data, limit: Int64) -> String? {
            guard let stream else {
                out.append(bytes)
                return Int64(out.count) > limit ? "it is longer than the head unit said" : nil
            }
            if bytes.isEmpty { return nil }
            if finished { return "there is more after its end" }
            guard stream.ok else { return "it isn't the data it should be" }
            var input = [UInt8](bytes)
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            var fault: String?
            input.withUnsafeMutableBufferPointer { inputPointer in
                stream.z.next_in = inputPointer.baseAddress
                stream.z.avail_in = uInt(inputPointer.count)
                while fault == nil {
                    let status: Int32 = buffer.withUnsafeMutableBufferPointer { pointer in
                        stream.z.next_out = pointer.baseAddress
                        stream.z.avail_out = uInt(pointer.count)
                        return inflate(&stream.z, Z_NO_FLUSH)
                    }
                    let got = buffer.count - Int(stream.z.avail_out)
                    if status != Z_OK && status != Z_STREAM_END && status != Z_BUF_ERROR {
                        fault = "it isn't the data it should be"
                        break
                    }
                    out.append(contentsOf: buffer[0..<got])
                    if Int64(out.count) > limit { fault = "it is longer than the head unit said" }
                    if status == Z_STREAM_END {
                        finished = true
                        if stream.z.avail_in > 0 { fault = "there is more after its end" }
                        break
                    }
                    if got == 0 && stream.z.avail_in == 0 { break }
                }
            }
            return fault
        }
    }

    private func info(package: String, tailBytes: Int64?, listingCut: Bool, about: About, at: Date, results: [PulledFile]) -> String {
        var lines = [String]()
        let version = about.packageVersion.map { " \($0)" } ?? ""
        lines.append("Logs of \(about.packageName) (\(package)\(version))")
        lines.append("From the head unit \"\(about.headUnitName)\", agent \(about.agentVersion)")
        lines.append("Pulled \(LogPull.time(Int64(at.timeIntervalSince1970))) by the phone's clock, with NBTApps for iOS (as \(AppVersion.ported))")
        lines.append("")
        lines.append("Each file's time is the head unit's clock, which may be wrong.")
        if let tailBytes { lines.append("Of a file larger than \(tailBytes) bytes, only its last \(tailBytes) bytes were asked for.") }
        lines.append("")
        let included = results.filter { $0.entry != nil }
        if !included.isEmpty { lines.append("In this file:") }
        for one in included {
            let part = one.offset > 0 ? "its last \(one.bytes) bytes of \(one.offset + one.bytes)" : "\(one.bytes) bytes"
            lines.append("  \(one.entry ?? "")")
            lines.append("    \(one.file.path): \(part), changed \(LogPull.time(one.file.modified)), \(one.sent) bytes over the link")
        }
        let missing = results.filter { $0.entry == nil }
        if !missing.isEmpty || listingCut {
            lines.append("")
            lines.append("Not in this file:")
            for one in missing { lines.append("  \(one.file.path): \(one.failure ?? "")") }
            if listingCut { lines.append("  Older files: the head unit's list of them was too long to send in one answer.") }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func time(_ seconds: Int64) -> String {
        seconds <= 0 ? "at a time not known" : ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: TimeInterval(seconds)))
    }

    /// A file's name in the ZIP: under the package's id, with the folder variable as a folder and `system` for an
    /// absolute path, and with nothing a ZIP reader could take for a way out of its folder.
    public static func entryName(package: String, path: String) -> String {
        var rest = path
        if path.hasPrefix("${"), let close = path.firstIndex(of: "}"), path[path.index(after: close)...].hasPrefix("/") {
            rest = String(path[path.index(path.startIndex, offsetBy: 2)..<close]) + String(path[path.index(after: close)...])
        } else if path.hasPrefix("/") {
            rest = "system" + path
        }
        func safe(_ part: Substring) -> String {
            String(String.UnicodeScalarView(part.unicodeScalars.map { $0.value < 0x20 || $0 == "\\" || $0 == ":" || $0.value == 0x7F ? "_" : $0 }))
        }
        return ([Substring(package)] + rest.split(separator: "/", omittingEmptySubsequences: false)).map(safe)
            .filter { !$0.isEmpty && $0 != "." && $0 != ".." }.joined(separator: "/")
    }

    private static func unique(_ name: String, _ taken: inout Set<String>) -> String {
        var candidate = name
        var n = 2
        while !taken.insert(candidate).inserted {
            let slash = name.lastIndex(of: "/").map { name.index(after: $0) } ?? name.startIndex
            let dot = name[slash...].dropFirst().lastIndex(of: ".") ?? name.endIndex
            candidate = "\(name[..<dot])-\(n)\(name[dot...])"
            n += 1
        }
        return candidate
    }
}

/// Writes a ZIP archive of stored (uncompressed) entries: what a pull hands to the share sheet.
struct ZipWriter {
    private var body = Data()
    private var directory = Data()
    private var count = 0

    private static func le16(_ value: Int) -> [UInt8] { [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF)] }
    private static func le32(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8((value >> (8 * UInt32($0))) & 0xFF) } }

    mutating func add(name: String, data: Data, modified: Date) {
        let nameBytes = Array(name.utf8)
        let parts = Calendar(identifier: .gregorian).dateComponents(in: TimeZone(identifier: "UTC")!, from: modified)
        let year = max((parts.year ?? 1980) - 1980, 0)
        let date = (year << 9) | ((parts.month ?? 1) << 5) | (parts.day ?? 1)
        let time = ((parts.hour ?? 0) << 11) | ((parts.minute ?? 0) << 5) | ((parts.second ?? 0) / 2)
        let crc = data.withUnsafeBytes { UInt32(truncatingIfNeeded: crc32(crc32(0, nil, 0), $0.bindMemory(to: UInt8.self).baseAddress, uInt($0.count))) }
        let size = UInt32(data.count)
        // Version 2.0, names in UTF-8 (bit 11), stored.
        let common = ZipWriter.le16(20) + ZipWriter.le16(0x0800) + ZipWriter.le16(0) + ZipWriter.le16(time) + ZipWriter.le16(date)
            + ZipWriter.le32(crc) + ZipWriter.le32(size) + ZipWriter.le32(size) + ZipWriter.le16(nameBytes.count) + ZipWriter.le16(0)
        let offset = UInt32(body.count)
        body.append(contentsOf: ZipWriter.le32(0x0403_4b50) + common + nameBytes)
        body.append(data)
        directory.append(contentsOf: ZipWriter.le32(0x0201_4b50) + ZipWriter.le16(20) + common + ZipWriter.le16(0) + ZipWriter.le16(0) + ZipWriter.le16(0)
            + ZipWriter.le32(0) + ZipWriter.le32(offset) + nameBytes)
        count += 1
    }

    func finish() -> Data {
        var out = body
        out.append(directory)
        out.append(contentsOf: ZipWriter.le32(0x0605_4b50) + ZipWriter.le16(0) + ZipWriter.le16(0) + ZipWriter.le16(count) + ZipWriter.le16(count)
            + ZipWriter.le32(UInt32(directory.count)) + ZipWriter.le32(UInt32(body.count)) + ZipWriter.le16(0))
        return out
    }
}
