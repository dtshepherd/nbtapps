// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
import Foundation

/// Why a channel ended.
public enum ChannelEnd: Equatable, Sendable {
    /// The agent closed it, for a reason: `closed` when its program closed its end, `off`, `package-changed`,
    /// `protocol` when it took this side to have broken the rules, or one of a later agent.
    case byAgent(String)
    /// This side closed it.
    case byApp
    /// The agent broke the channel's rules, as the text says. It was closed here, and the agent told `protocol`.
    case agentFault(String)
    /// The link ended, for a reason that is for the user.
    case linkLost(String)

    public var text: String {
        switch self {
        case .byAgent(let reason): return "The head unit closed the channel: \(reason)"
        case .byApp: return "The channel was closed"
        case .agentFault(let what): return "The head unit broke the channel's rules: \(what)"
        case .linkLost(let reason): return reason
        }
    }
}

public enum ChannelState: Equatable, Sendable {
    case open
    /// A job runs on the head unit, which holds every channel until it has ended: nothing is sent meanwhile.
    case paused
    case closed(ChannelEnd)
}

/// What `AgentChannel.send` fails with once the channel has ended, and why it ended.
public struct ChannelClosedError: Error, LocalizedError {
    public let end: ChannelEnd
    public var errorDescription: String? { end.text }
}

/// One open channel to an installed package's program, over a link to the head unit's agent. It is had from
/// `AgentSession.openChannel`, open, and ends with its link at the latest. It mirrors the Android app's `ChannelLink`.
///
/// Messages, each of 1 to `maxMessage` bytes, go both ways in order. Each side sends only what the other has granted
/// (`headunit/agent/agent.hpp`, "Channels"):
///
///  - The agent may send 16 messages at first, and as many again as are taken with `receive`, granted back
///    `grantEvery` at a time. A message over what was granted, an empty one, one over the size, or a DATA frame with no
///    last flag, is the agent breaking the rules: the channel is closed, the agent is told `protocol`, and the link
///    stays up.
///  - `send` sends what the agent granted in its answer and in each `channel.credit` since, and waits for more when it
///    has none, and while the channel is paused. Messages go in the order `send` was called.
///
/// Meant for one caller of `receive` and any number of `send`; `close` from anywhere, as often as wanted.
public actor AgentChannel: ChannelSink {
    public nonisolated let package: String
    public nonisolated let channel: String

    /// Messages taken before the agent is granted as many again.
    public static let grantEvery = ProtocolConstants.channelCredit / 2
    private static let mostCredit: Int64 = 1 << 20

    private let peer: Peer
    private let client: AgentClient

    public private(set) var state = ChannelState.open
    /// The channel's stream on its link.
    public private(set) var stream = 0
    /// The most bytes one message has, either way.
    public private(set) var maxMessage = ProtocolConstants.channelMaxMessage
    /// The version of the package, as the agent said when it opened the channel.
    public private(set) var version = ""

    private var gaveUp = false
    private var held = [Data]()
    /// What the agent may still send: what it was granted, less what it sent.
    private var agentMay = ProtocolConstants.channelCredit
    /// Messages taken with `receive` since the agent was last granted more.
    private var taken = 0
    /// What this side may still send.
    private var credit: Int64 = 0
    private var nextTicket: UInt64 = 0
    private var serving: UInt64 = 0
    private var waiters = [CheckedContinuation<Void, Never>]()

    private init(peer: Peer, client: AgentClient, package: String, channel: String) {
        self.peer = peer
        self.client = client
        self.package = package
        self.channel = channel
    }

    /// Opens the channel `channel` of the installed package `package`, and returns it open. The answer can take a
    /// little over five seconds while the agent starts the package's program.
    ///
    /// - Throws: `RemoteError` with the agent's refusal: `not-found`, `off`, `busy`, `unavailable`, `too-many`,
    ///   `unsupported`, `forbidden`, `bad-request`. `LinkClosedError` if the link ends first.
    static func open(peer: Peer, client: AgentClient, package: String, channel: String) async throws -> AgentChannel {
        let link = AgentChannel(peer: peer, client: client, package: package, channel: channel)
        let result: JSONObject
        do {
            result = try await peer.requestChannel(
                ["package": .string(package), "channel": .string(channel), "credit": .int(Int64(ProtocolConstants.channelCredit))],
                sink: link)
        } catch is CancellationError {
            if await link.giveUp() { await link.close() }
            throw CancellationError()
        }
        guard let maxMessage = result["maxMessage"]?.int, maxMessage >= 1, let credit = result["credit"]?.int, credit >= 0 else {
            // The peer took the channel up as the answer came: it goes again.
            if await link.finish(.agentFault("an answer to channel.open this app can't read"), discard: true) { await link.tell("protocol") }
            throw ProtocolError("The head unit sent an answer this app can't read")
        }
        await link.opened(maxMessage: Int(maxMessage), credit: credit, version: result["version"]?.string ?? "", frame: await peer.maxFrame)
        return link
    }

    private func opened(maxMessage: Int, credit: Int64, version: String, frame: Int) {
        self.maxMessage = min(maxMessage, ProtocolConstants.channelMaxMessage, frame)
        self.version = version
        // Added to: a channel.credit may have come before the answer was seen here.
        self.credit = min(self.credit + credit, AgentChannel.mostCredit)
        wake()
    }

    /// The next message, in the order they came; or nil once the channel has ended and every message that came before
    /// its end has been taken. Messages that came before `close` are dropped by it. `state` says why it ended.
    public func receive() async -> Data? {
        while true {
            if !held.isEmpty {
                let message = held.removeFirst()
                taken += 1
                if !isClosed, taken >= AgentChannel.grantEvery {
                    let grant = taken
                    agentMay += grant
                    taken = 0
                    let (client, stream) = (self.client, self.stream)
                    Task { try? await client.channelCredit(stream: stream, messages: grant) }
                }
                return message
            }
            if isClosed { return nil }
            await wait()
        }
    }

    /// Sends one message of 1 to `maxMessage` bytes: once the agent has granted credit for it, and the channel is not
    /// paused. Returns once the link has taken it.
    ///
    /// - Throws: `ChannelClosedError` once the channel has ended, also while this waits.
    public func send(_ bytes: Data) async throws {
        precondition((1...maxMessage).contains(bytes.count), "a channel's message is 1 to \(maxMessage) bytes, not \(bytes.count)")
        let ticket = nextTicket
        nextTicket += 1
        while true {
            if case .closed(let end) = state { throw ChannelClosedError(end: end) }
            if ticket == serving && state == .open && credit > 0 { break }
            await wait()
        }
        credit -= 1
        defer {
            serving += 1
            wake()
        }
        do {
            try await peer.channelMessage(stream: stream, bytes: bytes)
        } catch {
            // The link may not have told this channel yet: it ends here, so that `state` says so.
            let lost = ChannelEnd.linkLost((error as? LinkClosedError)?.reason ?? "The link to the head unit was lost")
            finish(lost, discard: false)
            if case .closed(let end) = state { throw ChannelClosedError(end: end) }
            throw ChannelClosedError(end: lost)
        }
    }

    /// Closes the channel: tells the agent `channel.close`, drops what came and was not taken, and ends a `send` or a
    /// `receive` that waits. Closing one that has ended does nothing.
    public func close() async {
        if finish(.byApp, discard: true) { await tell("closed") }
    }

    // MARK: What the link brings, from its reading loop (ChannelSink)

    public func opened(stream: Int) -> Bool {
        if gaveUp { return false }
        self.stream = stream
        return true
    }

    public func onFrame(_ payload: Data, last: Bool) async {
        if isClosed { return }
        var fault: String?
        if !last {
            fault = "a DATA frame with no last flag"
        } else if payload.isEmpty {
            fault = "an empty message"
        } else if payload.count > ProtocolConstants.channelMaxMessage {
            fault = "a message of \(payload.count) bytes"
        } else if agentMay <= 0 {
            fault = "a message over the credit the phone gave"
        }
        if let fault {
            await broke(fault)
        } else {
            agentMay -= 1
            held.append(payload)
            wake()
        }
    }

    public func onCredit(_ messages: Int64) async {
        guard (1...65_535).contains(messages) else {
            await broke("a channel.credit of \(messages) messages")
            return
        }
        credit = min(credit + messages, AgentChannel.mostCredit)
        wake()
    }

    public func onClosed(reason: String) { finish(.byAgent(reason), discard: false) }

    public func onPaused(_ paused: Bool) {
        if isClosed { return }
        state = paused ? .paused : .open
        wake()
    }

    public func onLinkEnd(reason: String) { finish(.linkLost(reason), discard: false) }

    // MARK: -

    private var isClosed: Bool { if case .closed = state { return true } else { return false } }

    /// The agent broke the rules: the channel ends here, and the agent is told `protocol`.
    private func broke(_ what: String) async {
        if finish(.agentFault(what), discard: false) { await tell("protocol") }
    }

    /// Ends the channel on this side, with `end`: nothing more of it is taken, and whatever waits is woken. With
    /// `discard` what was held and not taken goes too. False if it had ended already.
    @discardableResult
    private func finish(_ end: ChannelEnd, discard: Bool) -> Bool {
        if isClosed { return false }
        state = .closed(end)
        if discard { held.removeAll() }
        if stream != 0 {
            let (peer, stream) = (self.peer, self.stream)
            Task { await peer.endChannel(stream, sink: self) }
        }
        wake()
        return true
    }

    private func tell(_ reason: String) async {
        guard stream != 0 else { return }
        try? await client.channelClose(stream: stream, reason: reason)
    }

    /// Whoever opened the channel gave up waiting: true if it is open already, and has to be closed.
    private func giveUp() -> Bool {
        if stream != 0 { return true }
        gaveUp = true
        return false
    }

    private func wait() async {
        await withCheckedContinuation { waiters.append($0) }
    }

    private func wake() {
        let all = waiters
        waiters.removeAll()
        for waiter in all { waiter.resume() }
    }
}
