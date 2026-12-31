// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
import Foundation

/// Something the agent may fetch from the phone, named by the SHA-256 of its bytes.
public enum Blob: Sendable {
    /// A package's `manifest.json`, held in memory.
    case bytes(Data)
    /// A package's archive, read from the phone's store as it is sent.
    case file(URL, size: Int64)

    public var size: Int64 {
        switch self {
        case .bytes(let data): return Int64(data.count)
        case .file(_, let size): return size
        }
    }
}

/// Answers the agent's `blob.fetch`: the one request the agent makes of the phone, by which it takes a package's
/// manifest and archive during a job. It mirrors the Android app's `BlobServer`.
///
///  - Only the blobs of the latest plan's offers and of a running job are served.
///  - One stream at a time. A second `blob.fetch` while one is open is refused with `busy`.
///  - The reply `{stream, size}` goes out before the first DATA frame. Frames are of the link's frame size, the last
///    one flagged; the stream stops counting as open before its last frame goes, since the agent may ask for the next
///    blob the moment it has read that frame.
///  - Stream numbers count from 1 to `ProtocolConstants.streamLast` and start again; channels have the numbers above.
///  - A stream that cannot go on is ended with the event `blob.error {stream, code, message}`.
public actor BlobServer {
    private var planned = [String: Blob]()
    private var running = [String: Blob]()
    private var open: (number: Int, task: Task<Void, Never>)?
    private var nextStream: Int

    public init(firstStream: Int = 1) {
        precondition((1...ProtocolConstants.streamLast).contains(firstStream))
        nextStream = firstStream
    }

    /// The blobs of the plan just made: what `job.plan` offered.
    public func offer(_ blobs: [String: Blob]) { planned = blobs }

    /// The job of the latest plan was started: its blobs stay served until it ends, whatever is planned meanwhile.
    public func jobStarted() { running = planned }

    public func jobEnded() { running = [:] }

    /// Whether this phone holds what a job that names these hashes needs.
    public func holds(_ hashes: [String]) -> Bool { hashes.allSatisfy { running[$0] != nil || planned[$0] != nil } }

    public func fetch(peer: Peer, id: Int64, params: JSONObject) async {
        let hash = params["sha256"]?.string
        let offset = params["offset"]?.int
        let length = params["length"]?.int
        guard let hash, let offset, offset >= 0, params["length"] == nil || (length ?? 0) >= 1 else {
            try? await peer.respondError(id: id, code: "bad-request", message: "blob.fetch takes sha256, offset and an optional length")
            return
        }
        if open != nil {
            try? await peer.respondError(id: id, code: "busy", message: "a stream is open")
            return
        }
        guard let blob = running[hash] ?? planned[hash] else {
            try? await peer.respondError(id: id, code: "not-found", message: "no such blob here")
            return
        }
        let count = length ?? (blob.size - offset)
        if offset >= blob.size || count > blob.size - offset {
            try? await peer.respondError(id: id, code: "out-of-range", message: "the range is not inside the blob")
            return
        }
        if case .file(let url, let size) = blob {
            let onDisk = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Int64($0) }
            if onDisk != size {
                try? await peer.respondError(id: id, code: "not-found", message: "the file has gone")
                return
            }
        }
        let number = nextStream
        nextStream = nextStream == ProtocolConstants.streamLast ? 1 : nextStream + 1
        // Held back until the reply has gone: the stream only starts after it.
        let (gate, release) = AsyncStream.makeStream(of: Bool.self)
        let task = Task { [weak self] in
            var go = false
            for await value in gate { go = value; break }
            guard go, let self else { return }
            await self.send(peer: peer, number: number, blob: blob, offset: offset, count: count)
        }
        open = (number, task)
        do {
            try await peer.respond(id: id, result: ["stream": .int(Int64(number)), "size": .int(count)])
            release.yield(true)
        } catch {
            if open?.number == number { open = nil }
            release.yield(false)
        }
        release.finish()
    }

    /// Stops the open stream, if there is one, and tells the agent. Returns whether one was open.
    @discardableResult
    public func cancel(peer: Peer) async -> Bool {
        guard let stream = open else { return false }
        open = nil
        stream.task.cancel()
        await stream.task.value
        try? await peer.event("blob.error", BlobServer.error(stream.number, "cancelled", "stopped on the phone"))
        return true
    }

    private func isOpen(_ number: Int) -> Bool { open?.number == number }

    /// Claims the right to send one more frame of `number`; with `last`, the stream stops being open first.
    private func claim(_ number: Int, last: Bool) -> Bool {
        guard open?.number == number else { return false }
        if last { open = nil }
        return true
    }

    private func send(peer: Peer, number: Int, blob: Blob, offset: Int64, count: Int64) async {
        let chunk = await peer.maxFrame
        var left = count
        do {
            switch blob {
            case .bytes(let data):
                var at = data.startIndex + Int(offset)
                while left > 0 {
                    let n = Int(min(left, Int64(chunk)))
                    let last = left == Int64(n)
                    guard claim(number, last: last) else { return }
                    try await peer.data(stream: number, bytes: data[at..<(at + n)], last: last)
                    at += n
                    left -= Int64(n)
                }
            case .file(let url, _):
                let file: FileHandle
                do {
                    file = try FileHandle(forReadingFrom: url)
                } catch {
                    throw BlobReadError(code: "not-found")
                }
                defer { try? file.close() }
                do { try file.seek(toOffset: UInt64(offset)) } catch { throw BlobReadError(code: "io-error") }
                while left > 0 {
                    let n = Int(min(left, Int64(chunk)))
                    var bytes = Data()
                    while bytes.count < n {
                        guard let more = try? file.read(upToCount: n - bytes.count), !more.isEmpty else { throw BlobReadError(code: "io-error") }
                        bytes.append(more)
                    }
                    let last = left == Int64(n)
                    guard claim(number, last: last) else { return }
                    try await peer.data(stream: number, bytes: bytes, last: last)
                    left -= Int64(n)
                }
            }
        } catch let error as BlobReadError {
            // The archive could not be read. The agent keeps the bytes it has and decides whether to ask again.
            if isOpen(number) {
                open = nil
                try? await peer.event("blob.error", BlobServer.error(number, error.code, "the archive could not be read on the phone"))
            }
        } catch {
            // The link went: the agent pauses a job whose link is gone.
            if isOpen(number) { open = nil }
        }
    }

    private struct BlobReadError: Error { let code: String }

    private static func error(_ stream: Int, _ code: String, _ message: String) -> JSONObject {
        ["stream": .int(Int64(stream)), "code": .string(code), "message": .string(message)]
    }
}
