// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
import Foundation

/// A request's answer together with the bytes the two went as: the payload of the frame that carried each. `auth`
/// hashes those of `hello`, so they are kept as they travelled and not written out again.
public struct Exchange: Sendable {
    public let result: JSONObject
    public let sent: Data
    public let received: Data
}

/// One channel of a package's program (`channel.open`), as the link sees it: where its DATA frames go, and its events.
/// Each is called from the peer's reading loop, in the order the frames came, and the loop waits for it: a sink hands
/// things on and returns.
public protocol ChannelSink: AnyObject, Sendable {
    /// The answer to the sink's `channel.open` names `stream`: from here on that channel's frames come to this sink.
    /// False when whoever asked has given up waiting: the channel is then closed at once.
    func opened(stream: Int) async -> Bool
    /// One DATA frame on the channel's stream, as it came: one message, if the agent keeps to the rules.
    func onFrame(_ payload: Data, last: Bool) async
    /// The agent's `channel.credit`: it grants `messages` more.
    func onCredit(_ messages: Int64) async
    /// The agent's `channel.close`, with its reason. Nothing more comes on the channel.
    func onClosed(reason: String) async
    /// The agent's `channel.paused` (true) or `channel.resumed` (false): a job began, or ended.
    func onPaused(_ paused: Bool) async
    /// The link ended, for `reason`. Nothing more comes on the channel.
    func onLinkEnd(reason: String) async
}

/// Where the DATA frames of a stream the phone asked for go: one that the agent sends, as for `files.fetch`. Each
/// is called from the peer's reading loop, in order, and the loop waits for it.
public protocol StreamSink: AnyObject, Sendable {
    /// One frame's payload. With `last` the stream is over, and nothing more comes on it.
    func onData(_ payload: Data, last: Bool) async
    /// The stream ends without its last frame: the agent said why (`code` is from the protocol's list, as in
    /// `files.error`), or the link ended (`code` is nil).
    func onEnd(code: String?, message: String) async
}

/// What a `Peer` hands up: the requests and events the other side sends, from the peer's reading loop.
public protocol PeerHandler: AnyObject, Sendable {
    /// A request. It must be answered exactly once with `Peer.respond` or `Peer.respondError`, here or later; reading
    /// waits while this runs, so anything long is started and left to run.
    func onRequest(peer: Peer, id: Int64, method: String, params: JSONObject) async
    /// An event. `seq` is nil where the event carries none. Unknown events are to be ignored.
    func onEvent(peer: Peer, name: String, seq: Int64?, params: JSONObject) async
}

/// One end of a link at the message layer: frames in and out, requests matched to their responses, and the rules
/// that close a link. It mirrors the agent's `agent/peer.cpp` and the Android app's `Peer`.
///
///  - A request is `{"id","method","params"}`, a response `{"id","result"}` or `{"id","error":{"code","message"}}`,
///    and an event `{"event","seq"?,"params"}`. Each side counts its own ids from 1.
///  - A message outside the strict JSON profile, or one that is none of the three, closes the link. So does a framing
///    error. There is no resync: the phone connects again.
///  - The stream numbers from `ProtocolConstants.channelFirstStream` up are channels'. A DATA frame on one goes to that
///    channel's sink, and one for a channel that is not open is dropped: a close and a message can cross.
///  - A DATA frame on any other stream is taken only for a stream the phone asked for with `requestStream`, which the
///    answer to that request names. Any other closes the link, as one after a stream's last frame does.
///  - With `silenceMs`, a link on which nothing has been heard for longer than that has been given up by the other
///    side, which keeps the same rule. The bytes that come after such a gap are not read, and nothing is written.
///
/// `run()` reads until the link ends. Frames go out whole and in the order the calls were made.
public actor Peer {
    private let link: Link
    private let dialled: Bool
    private weak var handler: PeerHandler?
    private let now: @Sendable () -> Int64

    /// The silence after which the other side has given the link up. Nil, as it starts, for no such rule.
    public private(set) var silenceMs: Int64?

    /// The largest payload either side sends on this link: 65,536 until `hello` lowers it.
    public private(set) var maxFrame = ProtocolConstants.frameMaxPayload

    /// Why the link ended, or nil while it is open.
    public private(set) var closeReason: String?

    /// When bytes last arrived, by the peer's clock.
    public private(set) var heardAt: Int64

    private var decoder = FrameDecoder()
    private var opened: Bool
    private var nextId: Int64 = 1
    private var writeTail: Task<Void, Error>?
    private var waiting = [Int64: CheckedContinuation<(JSONObject, Data), Error>]()
    private var channelRequests = [Int64: ChannelSink]()
    private var streamRequests = [Int64: StreamSink]()
    private var streams = [Int: StreamSink]()
    private var channels = [Int: ChannelSink]()

    public init(link: Link, dialled: Bool, now: @escaping @Sendable () -> Int64 = { continuousMillis() }) {
        self.link = link
        self.dialled = dialled
        self.now = now
        heardAt = now()
        opened = !dialled || link.magicSent
    }

    public func setHandler(_ handler: PeerHandler) { self.handler = handler }

    public func setMaxFrame(_ value: Int) {
        maxFrame = value
        decoder.maxPayload = value
    }

    public func setSilence(_ millis: Int64?) { silenceMs = millis }

    public var isOpen: Bool { closeReason == nil }

    /// Reads and dispatches until the link ends, and returns why it ended. Call it once.
    public func run() async -> String {
        var magicSeen = dialled ? FrameCodec.magic.count : 0
        do {
            while closeReason == nil {
                guard let chunk = try await link.read() else {
                    close("The head unit closed the link")
                    break
                }
                if chunk.isEmpty { continue }
                let at = now()
                if wentSilent(at) {
                    close(wentSilentText)
                    break
                }
                heardAt = at
                var bytes = chunk[...]
                while magicSeen < FrameCodec.magic.count, let first = bytes.first {
                    guard first == FrameCodec.magic[magicSeen] else { throw FrameError(description: "the link did not open with the magic bytes") }
                    magicSeen += 1
                    bytes = bytes.dropFirst()
                }
                decoder.feed(bytes)
                while closeReason == nil, let frame = try decoder.next() {
                    if frame.type == FrameCodec.typeData {
                        let stream = streams[frame.stream]
                        // A channel's number, unless it is that of a files stream an older agent gave out.
                        if stream == nil && frame.stream >= ProtocolConstants.channelFirstStream {
                            await channels[frame.stream]?.onFrame(frame.payload, last: frame.last)
                            continue
                        }
                        guard let stream else {
                            throw FrameError(description: "a DATA frame of stream \(frame.stream), which the phone did not ask for")
                        }
                        if frame.last { streams[frame.stream] = nil }
                        await stream.onData(frame.payload, last: frame.last)
                        continue
                    }
                    try await handleMessage(frame.payload)
                }
            }
        } catch let error as FrameError {
            close("The link broke: \(error.description)")
        } catch {
            close("The link to the head unit was lost")
        }
        return closeReason ?? "The link was closed"
    }

    /// Sends a request and waits for its answer, however long that takes.
    ///
    /// - Throws: `RemoteError` if the other side answers with an error; `LinkClosedError` if the link ends first, or
    ///   the request does not fit in a frame.
    public func request(_ method: String, _ params: JSONObject = JSONObject()) async throws -> JSONObject {
        try await exchange(method, params).result
    }

    /// `request`, with the bytes the request and its answer went as.
    public func exchange(_ method: String, _ params: JSONObject = JSONObject()) async throws -> Exchange {
        try await exchange(method, params, channel: nil)
    }

    /// Sends a request whose answer may name a `stream` that the other side then sends, and has that stream's DATA
    /// frames go to `sink` from the moment the answer is read, so that none is missed however soon it follows. An
    /// answer that names no stream opens none, and `sink` is told nothing. The stream ends with its last frame, with
    /// `endStream`, or with the link; `sink` hears of each but the second.
    public func requestStream(_ method: String, _ params: JSONObject, sink: StreamSink) async throws -> JSONObject {
        try await exchange(method, params, channel: nil, stream: sink).result
    }

    /// Ends the stream `stream` on this side: nothing more of it is taken.
    public func endStream(_ stream: Int) { streams[stream] = nil }

    /// The other side says the stream cannot go on, as `files.error` does: its sink is told, and it ends.
    public func failStream(_ stream: Int, code: String, message: String) async {
        await streams.removeValue(forKey: stream)?.onEnd(code: code, message: message)
    }

    /// Sends `channel.open` with `params` and waits for its answer. The channel the answer names is `sink`'s from the
    /// moment the answer is read, before the next frame is, since the channel's first messages may follow it at once.
    /// A caller that gives up waiting is not the end of it: a late answer still opens the channel, the sink then says
    /// it is not wanted, and it is closed at once.
    public func requestChannel(_ params: JSONObject, sink: ChannelSink) async throws -> JSONObject {
        try await exchange("channel.open", params, channel: sink).result
    }

    private func exchange(_ method: String, _ params: JSONObject, channel: ChannelSink?, stream: StreamSink? = nil) async throws -> Exchange {
        if let closeReason { throw LinkClosedError(closeReason) }
        let id = nextId
        nextId += 1
        let payload = JSON.encode(["id": .int(id), "method": .string(method), "params": .object(params)])
        guard payload.count <= maxFrame else {
            throw LinkClosedError("A message of \(payload.count) bytes doesn't fit in one frame on this link")
        }
        if let channel { channelRequests[id] = channel }
        if let stream { streamRequests[id] = stream }
        let frame = FrameCodec.encode(type: FrameCodec.typeMsg, flags: 0, stream: 0, payload: payload)
        return try await withTaskCancellationHandler {
            let answer: (JSONObject, Data) = try await withCheckedThrowingContinuation { continuation in
                waiting[id] = continuation
                do {
                    _ = try enqueue(frame)
                } catch {
                    waiting[id] = nil
                    channelRequests[id] = nil
                    streamRequests[id] = nil
                    continuation.resume(throwing: error)
                }
            }
            return Exchange(result: answer.0, sent: payload, received: answer.1)
        } onCancel: {
            Task { await self.abandon(id) }
        }
    }

    /// The caller of request `id` gave up. A `channel.open` keeps its sink for a late answer.
    private func abandon(_ id: Int64) {
        waiting.removeValue(forKey: id)?.resume(throwing: CancellationError())
    }

    public func respond(id: Int64, result: JSONObject) async throws {
        let payload = JSON.encode(["id": .int(id), "result": .object(result)])
        if payload.count > maxFrame {
            try await respondError(id: id, code: "internal", message: "the reply does not fit in a frame on this link")
        } else {
            try await send(FrameCodec.encode(type: FrameCodec.typeMsg, flags: 0, stream: 0, payload: payload))
        }
    }

    public func respondError(id: Int64, code: String, message: String) async throws {
        try await sendMessage(["id": .int(id), "error": ["code": .string(code), "message": .string(message)]])
    }

    public func event(_ name: String, _ params: JSONObject) async throws {
        try await sendMessage(["event": .string(name), "params": .object(params)])
    }

    /// Sends one DATA frame of `stream`, and returns once the link has taken it.
    public func data(stream: Int, bytes: Data, last: Bool) async throws {
        precondition(bytes.count <= maxFrame, "a DATA frame larger than the link's frame size")
        try await send(FrameCodec.encode(type: FrameCodec.typeData, flags: last ? FrameCodec.flagLast : 0, stream: stream, payload: bytes))
    }

    /// Sends one message of the channel `stream`: one DATA frame with the last flag, of 1 to 4,096 bytes.
    public func channelMessage(stream: Int, bytes: Data) async throws {
        precondition(stream >= ProtocolConstants.channelFirstStream && stream <= 65_535, "\(stream) is not a channel's stream")
        precondition((1...ProtocolConstants.channelMaxMessage).contains(bytes.count), "a channel's message is 1 to 4096 bytes")
        try await data(stream: stream, bytes: bytes, last: true)
    }

    /// The sink of the open channel `stream`, or nil if none is open with that number.
    public func channel(_ stream: Int) -> ChannelSink? { channels[stream] }

    /// Takes `stream` as an open channel of `sink`'s, with no `channel.open` of this side's: for the agent's side of a
    /// link in a test.
    func adoptChannel(_ stream: Int, sink: ChannelSink) { channels[stream] = sink }

    public func openChannels() -> [ChannelSink] { Array(channels.values) }

    /// Ends the channel `stream` on this side, if `sink` is still its sink. Returns whether it was open.
    @discardableResult
    public func endChannel(_ stream: Int, sink: ChannelSink) -> Bool {
        guard let open = channels[stream], open === sink else { return false }
        channels[stream] = nil
        return true
    }

    /// Ends the link. Requests still waiting fail with `reason`; the first reason given is the one kept.
    public func close(_ reason: String) {
        guard closeReason == nil else { return }
        closeReason = reason
        link.close()
        let waiters = waiting
        waiting.removeAll()
        for waiter in waiters.values { waiter.resume(throwing: LinkClosedError(reason)) }
        channelRequests.removeAll()
        streamRequests.removeAll()
        let openStreams = streams
        streams.removeAll()
        for sink in openStreams.values { Task { await sink.onEnd(code: nil, message: reason) } }
        let open = channels
        channels.removeAll()
        for sink in open.values { Task { await sink.onLinkEnd(reason: reason) } }
    }

    private func sendMessage(_ message: JSONObject) async throws {
        let payload = JSON.encode(message)
        guard payload.count <= maxFrame else {
            throw LinkClosedError("A message of \(payload.count) bytes doesn't fit in one frame on this link")
        }
        try await send(FrameCodec.encode(type: FrameCodec.typeMsg, flags: 0, stream: 0, payload: payload))
    }

    private func send(_ frame: Data) async throws {
        let write = try enqueue(frame)
        do {
            try await write.value
        } catch {
            throw LinkClosedError(closeReason ?? "The link to the head unit was lost")
        }
    }

    /// Puts `frame` behind every frame given before it, the magic bytes in front of the first. Nothing here waits, so
    /// frames go out in the order of the calls.
    private func enqueue(_ frame: Data) throws -> Task<Void, Error> {
        // Whatever wants to write, after such a gap the other side is not there to read it.
        if wentSilent(now()) { close(wentSilentText) }
        if let closeReason { throw LinkClosedError(closeReason) }
        var bytes = frame
        if !opened {
            bytes = FrameCodec.magic + frame
            opened = true
        }
        let before = writeTail
        let link = self.link
        let task = Task {
            _ = await before?.result
            do {
                try await link.write(bytes)
            } catch {
                self.close("The link to the head unit was lost")
                throw error
            }
        }
        writeTail = task
        return task
    }

    private func wentSilent(_ at: Int64) -> Bool {
        guard let silenceMs else { return false }
        return at - heardAt > silenceMs
    }

    private func handleMessage(_ payload: Data) async throws {
        let root: JSONObject
        do {
            root = try JSON.parseObject(payload)
        } catch let error as JSONProfileError {
            throw FrameError(description: "a message outside the JSON profile: \(error.description)")
        }
        let id = root["id"]?.int
        let params = root["params"]

        if let method = root["method"] {
            // Without a usable id there is nothing to answer to.
            guard let name = method.string, let id, id >= 1 else { throw FrameError(description: "a request with no usable id or method") }
            if let params, params.object == nil {
                try? await respondError(id: id, code: "bad-request", message: "params is not an object")
                return
            }
            if let handler {
                await handler.onRequest(peer: self, id: id, method: name, params: params?.object ?? JSONObject())
            } else {
                try? await respondError(id: id, code: "unsupported", message: "nothing here answers requests")
            }
            return
        }
        if let event = root["event"] {
            guard let name = event.string, params == nil || params?.object != nil else {
                throw FrameError(description: "an event with no usable name or params")
            }
            let seq = root["seq"]?.int.flatMap { $0 >= 0 ? $0 : nil }
            await handler?.onEvent(peer: self, name: name, seq: seq, params: params?.object ?? JSONObject())
            return
        }
        let result = root["result"]
        let error = root["error"]
        if let id, result?.object != nil || error?.object != nil, !(result != nil && error != nil) {
            // Here, before the next frame is read, and whether or not anyone still waits for the answer: the channel's
            // first message may be that frame, and a channel nobody waits for any more is closed.
            if let opening = channelRequests.removeValue(forKey: id), let result = result?.object {
                try await openChannel(result, sink: opening)
            }
            if let sink = streamRequests.removeValue(forKey: id), let result = result?.object, let stream = result["stream"]?.int {
                guard stream >= 1, stream <= 65_535 else { throw FrameError(description: "an answer that names stream \(stream), which is not a stream number") }
                if streams[Int(stream)] != nil { throw FrameError(description: "an answer that names stream \(stream), which is open already") }
                streams[Int(stream)] = sink
            }
            guard let answer = waiting.removeValue(forKey: id) else { return } // an answer to nothing we asked: ignored
            if let result = result?.object {
                answer.resume(returning: (result, payload))
            } else if let error = error?.object, let code = error["code"]?.string {
                answer.resume(throwing: RemoteError(code: code, message: error["message"]?.string ?? "", error: error))
            } else {
                answer.resume(throwing: ProtocolError("The head unit sent an answer this app can't read"))
                throw FrameError(description: "an error with no code")
            }
            return
        }
        throw FrameError(description: "a message that is not a request, a response or an event")
    }

    /// Takes up the channel that `result`, the answer to a `channel.open`, names, for `sink`; or closes it at once when
    /// the sink's asker has given up.
    private func openChannel(_ result: JSONObject, sink: ChannelSink) async throws {
        guard let stream = result["stream"]?.int, stream >= Int64(ProtocolConstants.channelFirstStream), stream <= 65_535 else {
            throw FrameError(description: "an answer to channel.open that names no channel's stream")
        }
        let number = Int(stream)
        if channels[number] != nil { throw FrameError(description: "an answer to channel.open that names stream \(stream), which is open already") }
        guard await sink.opened(stream: number) else {
            try? await event("channel.close", ["stream": .int(stream), "reason": "closed"])
            return
        }
        // The link may have closed meanwhile, and told only the sinks it found.
        if let closeReason {
            await sink.onLinkEnd(reason: closeReason)
        } else {
            channels[number] = sink
        }
    }
}
