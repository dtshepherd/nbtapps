// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
import CryptoKit
import Foundation
@testable import NBTLink

/// An agent's side of a link, as far as these tests need it: `hello`, pairing with the code 123456, `auth`, and one
/// channel, `echo` of `org.nbtapp.chan`, which sends back each message it is sent, keeps to the phone's credit, and
/// grants the phone one more message for each it takes.
final class StandInAgent: PeerHandler, @unchecked Sendable {
    static let headUnitId = "000102030405060708090a0b0c0d0e0f"
    static let key = Data((0x14...0x33).map { UInt8($0) })
    static let stream = 32768

    let peer: Peer
    private let lock = NSLock()
    private var greeting = Data()
    private var transcript = Data()
    private var authed = false
    private var phoneCredit: Int64 = 0
    private var queued = [Data]()
    private var open = false
    private var lastHello = Data()
    private(set) var creditEvents = 0
    private(set) var closedBy: String?

    init(link: Link) {
        peer = Peer(link: link, dialled: false)
    }

    func start() async {
        await peer.setHandler(self)
        let peer = self.peer
        Task { _ = await peer.run() }
    }

    func onRequest(peer: Peer, id: Int64, method: String, params: JSONObject) async {
        switch method {
        case "hello":
            let reply: JSONObject = [
                "protocolMin": 1, "protocolMax": 1, "role": "agent", "headUnitId": .string(StandInAgent.headUnitId),
                "agentVersion": "1.7.0", "maxFrame": 4096, "capabilities": ["channels"],
            ]
            // The hashes of `auth` are of the payloads as they travelled: the request's is written again here as the
            // phone wrote it, which holds for this library's own writer.
            let request = JSON.encode(["id": .int(id), "method": "hello", "params": .object(params)])
            let answer = JSON.encode(["id": .int(id), "result": .object(reply)])
            lock.withLock { greeting = Data(SHA256.hash(data: request)) + Data(SHA256.hash(data: answer)) }
            try? await peer.respond(id: id, result: reply)
            await peer.setMaxFrame(4096)
        case "ping":
            try? await peer.respond(id: id, result: [:])
        case "pairing.issue":
            if params["code"]?.string == "123456" {
                try? await peer.respond(id: id, result: ["key": .string(Hex.encode(StandInAgent.key))])
            } else {
                try? await peer.respondError(id: id, code: "rejected", message: "that is not the code on the car's screen")
            }
        case "auth":
            if let nonce = params["nonce"]?.string.flatMap({ Hex.decode($0, count: 16) }) {
                let mine = Data(repeating: 0x42, count: 16)
                let transcript = nonce + mine + lock.withLock { greeting }
                lock.withLock { self.transcript = transcript }
                let proof = PairingKey.mac(key: StandInAgent.key, message: Data("nbt-auth-1".utf8) + transcript)
                try? await peer.respond(id: id, result: ["nonce": .string(Hex.encode(mine)), "proof": .string(Hex.encode(proof))])
            } else if let proof = params["proof"]?.string.flatMap({ Hex.decode($0) }) {
                let expected = PairingKey.mac(key: StandInAgent.key, message: Data("nbt-auth-2".utf8) + lock.withLock { transcript })
                if proof == expected {
                    lock.withLock { authed = true }
                    try? await peer.respond(id: id, result: [:])
                } else {
                    try? await peer.respondError(id: id, code: "auth-failed", message: "the proof is wrong")
                }
            }
        default:
            guard lock.withLock({ authed }) else {
                try? await peer.respondError(id: id, code: "unauthenticated", message: "auth comes first on this link")
                return
            }
            switch method {
            case "info.get":
                try? await peer.respond(id: id, result: ["agentVersion": "1.7.0"])
            case "channel.open":
                guard params["channel"]?.string == "echo" else {
                    try? await peer.respondError(id: id, code: "not-found", message: "no such channel")
                    return
                }
                lock.withLock {
                    open = true
                    phoneCredit = params["credit"]?.int ?? 16
                }
                await peer.adoptChannel(StandInAgent.stream, sink: EchoSink(agent: self))
                try? await peer.respond(id: id, result: ["stream": .int(Int64(StandInAgent.stream)), "maxMessage": 4096, "credit": 16, "version": "1.0.0"])
            default:
                try? await peer.respondError(id: id, code: "unsupported", message: method)
            }
        }
    }

    func onEvent(peer: Peer, name: String, seq: Int64?, params: JSONObject) async {
        switch name {
        case "channel.credit":
            lock.withLock {
                creditEvents += 1
                phoneCredit += params["messages"]?.int ?? 0
            }
            await drain()
        case "channel.close":
            lock.withLock {
                open = false
                closedBy = params["reason"]?.string
            }
        default: break
        }
    }

    /// A message from the phone on the channel: taken, granted for, and sent back when the phone's credit allows.
    func onChannelData(_ payload: Data) async {
        lock.withLock { queued.append(payload) }
        try? await peer.event("channel.credit", ["stream": .int(Int64(StandInAgent.stream)), "messages": 1])
        await drain()
    }

    private func drain() async {
        while true {
            let next: Data? = lock.withLock {
                guard open, phoneCredit > 0, !queued.isEmpty else { return nil }
                phoneCredit -= 1
                return queued.removeFirst()
            }
            guard let next else { return }
            try? await peer.data(stream: StandInAgent.stream, bytes: next, last: true)
        }
    }

    /// The agent closes the channel, as when its program closed its end.
    func closeChannel(reason: String) async {
        lock.withLock { open = false }
        try? await peer.event("channel.close", ["stream": .int(Int64(StandInAgent.stream)), "reason": .string(reason)])
    }

    func say(_ event: String, _ params: JSONObject = [:]) async {
        try? await peer.event(event, params)
    }

    var counts: (creditEvents: Int, closedBy: String?) { lock.withLock { (creditEvents, closedBy) } }
}

/// The agent's end of the channel: what the phone sends on it.
private final class EchoSink: ChannelSink, @unchecked Sendable {
    private weak var agent: StandInAgent?
    init(agent: StandInAgent) { self.agent = agent }
    func opened(stream: Int) async -> Bool { true }
    func onFrame(_ payload: Data, last: Bool) async { await agent?.onChannelData(payload) }
    func onCredit(_ messages: Int64) async {}
    func onClosed(reason: String) async {}
    func onPaused(_ paused: Bool) async {}
    func onLinkEnd(reason: String) async {}
}
