// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
import Foundation

/// An event of the agent's that is not the link's or a channel's own: `job.progress`, `job.log`, `job.done`, and
/// whatever a later agent sends.
public struct AgentEvent: Sendable {
    public let name: String
    public let seq: Int64?
    public let params: JSONObject
}

/// How a link stands with the agent's pairing once `AgentSession.authenticate` has run.
public enum AuthOutcome: Equatable, Sendable {
    /// Both sides proved the pairing key: the agent now answers everything.
    case authenticated
    /// The agent asks for no `auth` on this link, as on the head unit's own socket.
    case notNeeded
    /// This phone holds no key for the head unit: `pair` it, on this link.
    case needsPairing
    /// The agent refused the key this phone holds (it was forgotten there), and has closed the link. Connect again and
    /// `pair`.
    case keyRefused
}

/// One open link to a head unit's agent, with everything that runs on it: the peer that reads it, the client that
/// asks, and the agent's events as they arrive. It mirrors the Android app's `AgentSession`.
///
/// A link of the serial kind differs in three ways, all set by `spec/protocol/constants.txt`:
///
///  - `hello` offers frames of 4,096 bytes at most, so a message never waits long behind a DATA frame.
///  - Once `hello` is done the link is kept alive: see `KeepAlive`.
///  - A link on which nothing has been heard for longer than the silence allowed is one the agent has given up:
///    nothing more is written to it, and it is ended as soon as that is seen.
///
/// How a link ends: the phone made it, and the phone ends it. Before the agent ends a link of its own accord it sends
/// the event `link.closing` with why, and this side closes the link the moment that arrives, with nothing more sent.
public final class AgentSession: PeerHandler, @unchecked Sendable {
    public let kind: String
    public let peer: Peer
    public let client: AgentClient

    /// Every event the agent sends on this link that is not the link's or a channel's own, in order. Finished when the
    /// link ends.
    public let events: AsyncStream<AgentEvent>
    private let eventsIn: AsyncStream<AgentEvent>.Continuation

    private let lock = NSLock()
    private var told: String?
    private var greeting: Hello?
    private var running: Task<String, Never>?
    private var keepAlive: Task<Void, Never>?

    private let serial: Bool

    /// What the agent may fetch from this phone on this link: the packages of the plan in hand.
    public let blobs = BlobServer()

    public init(link: Link) {
        kind = link.kind
        serial = link.kind == LinkKind.serial
        peer = Peer(link: link, dialled: true)
        client = AgentClient(peer: peer, offeredFrame: serial ? ProtocolConstants.serialMaxFrame : ProtocolConstants.frameMaxPayload)
        (events, eventsIn) = AsyncStream.makeStream(of: AgentEvent.self)
    }

    /// What the agent said in `hello`. Nil until `open` has returned.
    public var hello: Hello? { lock.withLock { greeting } }

    /// Why the agent is ending this link, as `link.closing` said: `forgotten`, `reset`, `other-link`, `restarting`, or
    /// whatever else the agent said. Nil while the link is open, and where it ended some other way.
    public var closing: String? { lock.withLock { told } }

    /// Starts reading the link and greets the agent.
    public func open(phoneId: String, phoneName: String) async throws -> Hello {
        await peer.setHandler(self)
        let peer = self.peer
        let eventsIn = self.eventsIn
        let reader = Task {
            let reason = await peer.run()
            eventsIn.finish()
            return reason
        }
        lock.withLock { running = reader }
        let hello = try await client.hello(phoneId: phoneId, phoneName: phoneName)
        lock.withLock { greeting = hello }
        if serial {
            // From here the agent keeps the same rule on its side.
            await peer.setSilence(ProtocolConstants.serialSilenceMs)
            let watcher = Task { await self.watch() }
            lock.withLock { keepAlive = watcher }
        }
        return hello
    }

    /// Waits for the link to end, and returns the reason to show.
    public func ended() async -> String {
        let reader = lock.withLock { running }
        let reason = await reader?.value ?? "The link was never opened"
        lock.withLock { keepAlive }?.cancel()
        return reason
    }

    /// Proves the pairing key this phone holds for the head unit, if it holds one: see `AuthOutcome`.
    public func authenticate(keys: PairingKeys) async throws -> AuthOutcome {
        guard let hello else { throw ProtocolError("The head unit has to be greeted before anything is proved to it") }
        guard try keys.has(hello.headUnitId) else {
            // An agent that asks for no auth answers everything already; one that does refuses this.
            do {
                _ = try await client.info()
                return .notNeeded
            } catch let error as RemoteError where error.code == "unauthenticated" {
                return .needsPairing
            }
        }
        do {
            try await client.auth { message in
                guard let mac = try keys.mac(hello.headUnitId, message: message) else { throw ProtocolError("The pairing key is gone") }
                return mac
            }
            return .authenticated
        } catch let error as RemoteError {
            switch error.code {
            case "auth-failed": return .keyRefused
            case "unsupported", "forbidden": return .notNeeded
            default: throw error
            }
        }
    }

    /// Pairs this phone with the code the car's screen shows, keeps the key the agent issues, and proves it.
    ///
    /// - Throws: `RemoteError` with `forbidden` if no pairing window is open, `rejected` for a wrong code.
    public func pair(code: String, keys: PairingKeys) async throws {
        guard let hello else { throw ProtocolError("The head unit has to be greeted before it is paired with") }
        let key = try await client.pairingIssue(code: code)
        try keys.put(hello.headUnitId, key: key)
        try await client.auth { PairingKey.mac(key: key, message: $0) }
    }

    /// Opens the channel `channel` of the installed package `package` on this link: see `AgentChannel`.
    public func openChannel(package: String, channel: String) async throws -> AgentChannel {
        try await AgentChannel.open(peer: peer, client: client, package: package, channel: channel)
    }

    public func close(_ reason: String = "The link was closed") async {
        await peer.close(reason)
    }

    // MARK: PeerHandler

    public func onRequest(peer: Peer, id: Int64, method: String, params: JSONObject) async {
        switch method {
        case "ping": try? await peer.respond(id: id, result: JSONObject())
        // How the agent takes a package from the phone during a job.
        case "blob.fetch": await blobs.fetch(peer: peer, id: id, params: params)
        default: try? await peer.respondError(id: id, code: "unsupported", message: "this phone app answers ping and blob.fetch only")
        }
    }

    public func onEvent(peer: Peer, name: String, seq: Int64?, params: JSONObject) async {
        func channel() async -> ChannelSink? {
            guard let stream = params["stream"]?.int, stream >= Int64(ProtocolConstants.channelFirstStream), stream <= 65_535 else { return nil }
            return await peer.channel(Int(stream))
        }
        switch name {
        case "link.closing":
            // Here, in the loop that reads the link, so that nothing is read after it and no time passes: the agent
            // holds its end of a serial link open until this side is gone.
            let reason = params["reason"]?.string ?? ""
            lock.withLock { if told == nil { told = reason } }
            await peer.close(AgentSession.closingText(reason))
        // A channel's events, in their places among its messages. One for a channel that is not open is dropped: a
        // close and a credit can cross.
        case "files.error":
            if let stream = params["stream"]?.int, stream >= 1, stream <= 65_535 {
                await peer.failStream(Int(stream), code: params["code"]?.string ?? "io-error", message: params["message"]?.string ?? "")
            }
        case "channel.credit": await channel()?.onCredit(params["messages"]?.int ?? 0)
        case "channel.close": await channel()?.onClosed(reason: params["reason"]?.string ?? "")
        case "channel.paused": for sink in await peer.openChannels() { await sink.onPaused(true) }
        case "channel.resumed": for sink in await peer.openChannels() { await sink.onPaused(false) }
        default: eventsIn.yield(AgentEvent(name: name, seq: seq, params: params))
        }
    }

    /// What the user is told when the agent ends a link for `reason`.
    public static func closingText(_ reason: String) -> String {
        switch reason {
        case "forgotten": return "The head unit has forgotten this phone. Pair again."
        case "reset": return "The head unit reset the link."
        case "other-link": return "The head unit kept another link to this phone."
        case "restarting", "stopping": return "The head unit's agent is restarting."
        case "": return "The head unit closed the link."
        default: return "The head unit closed the link: \(reason)"
        }
    }

    /// Pings the link when it is quiet and ends it when it stays silent. It starts with `hello`, as the agent's does.
    private func watch() async {
        var rule = KeepAlive(
            pingAfterMs: ProtocolConstants.serialPingAfterMs, silenceMs: ProtocolConstants.serialSilenceMs, startMs: await peer.heardAt)
        while await peer.isOpen, !Task.isCancelled {
            switch rule.step(nowMs: continuousMillis(), lastHeardMs: await peer.heardAt) {
            case .wait(let millis):
                try? await Task.sleep(for: .milliseconds(millis))
            case .ping:
                // Not waited for here: its answer shows as bytes heard, and a write that is stuck must not stop the count.
                let client = self.client
                Task { try? await client.ping() }
            case .close(_, let pinged):
                await peer.close(pinged ? "The head unit stopped answering" : wentSilentText)
            }
        }
    }
}
