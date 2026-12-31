// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
import CryptoKit
import Foundation

/// What the agent said of itself in `hello`.
public struct Hello: Equatable, Sendable {
    public let headUnitId: String
    public let agentVersion: String
    public let maxFrame: Int
    public let capabilities: [String]

    public func has(_ capability: String) -> Bool { capabilities.contains(capability) }
}

/// A package installed on the head unit, as `packages.list` gives it.
public struct InstalledPackage: Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let version: String
    public let flags: [String]
    public let hasSettings: Bool
}

/// The answer to `channel.get` and `channel.set`.
public struct ChannelSwitch: Equatable, Sendable {
    public let switched: Bool
    public let on: Bool
    public let open: Int
}

/// In `auth`, the agent's proof was not the one the phone's pairing key gives: the two no longer hold the same key.
public struct AgentProofError: Error, LocalizedError {
    public var errorDescription: String? { "The head unit couldn't prove it holds this phone's pairing key. Pair again." }
}

/// The requests a phone makes of the agent, over a `Peer`. It mirrors the Android app's `AgentClient`, as far as this
/// port goes: the greeting, pairing and `auth`, what is installed, and channels. `AgentRequests.swift` has the rest.
public final class AgentClient: Sendable {
    public let peer: Peer
    private let offeredFrame: Int
    private let state = State()

    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var greeting: Data?
        var capabilities = [String]()
    }

    public static let maxNameCharacters = 64
    private static let unreadable = "The head unit sent an answer this app can't read"

    public init(peer: Peer, offeredFrame: Int) {
        self.peer = peer
        self.offeredFrame = offeredFrame
    }

    /// What the agent listed in its `hello` as its capabilities. Empty until then.
    public var capabilities: [String] { state.lock.withLock { state.capabilities } }

    /// Opens the conversation. The phone dialled, so it sends `hello` first; the answer carries the agent's values.
    /// Sets the link's frame size to the lower of the two.
    public func hello(phoneId: String, phoneName: String) async throws -> Hello {
        let version = Int64(ProtocolConstants.protocolVersion)
        let mine: JSONObject = [
            "protocolMin": .int(version),
            "protocolMax": .int(version),
            "role": "phone",
            "phoneId": .string(phoneId),
            "name": .string(String(String.UnicodeScalarView(phoneName.unicodeScalars.prefix(AgentClient.maxNameCharacters)))),
            "maxFrame": .int(Int64(offeredFrame)),
            "capabilities": [],
        ]
        let said: Exchange
        do {
            said = try await peer.exchange("hello", mine)
        } catch let error as RemoteError where error.code == "unsupported-version" {
            throw ProtocolError("The head unit's agent speaks a version of the protocol this app doesn't")
        }
        let theirs = said.result
        var refusal: String?
        let low = theirs["protocolMin"]?.int ?? 0
        let high = theirs["protocolMax"]?.int ?? 0
        let frame = theirs["maxFrame"]?.int ?? 0
        let headUnitId = theirs["headUnitId"]?.string
        let agentVersion = theirs["agentVersion"]?.string
        if theirs["role"]?.string != "agent" {
            refusal = "The other side isn't a head-unit agent"
        } else if min(high, version) < max(low, version) {
            refusal = "The head unit's agent speaks a version of the protocol this app doesn't"
        } else if frame < Int64(ProtocolConstants.frameMinPayload) || frame > Int64(ProtocolConstants.frameMaxPayload) {
            refusal = "The head unit's agent asked for a frame size that isn't allowed"
        } else if headUnitId.map(AgentClient.isId) != true {
            refusal = "The head unit's agent gave no valid id"
        } else if agentVersion == nil {
            refusal = "The head unit's agent gave no version"
        }
        if let refusal {
            await peer.close(refusal)
            throw ProtocolError(refusal)
        }
        let capabilities = theirs["capabilities"]?.array?.compactMap(\.string) ?? []
        await peer.setMaxFrame(min(Int(frame), offeredFrame))
        state.lock.withLock {
            state.greeting = Data(SHA256.hash(data: said.sent)) + Data(SHA256.hash(data: said.received))
            state.capabilities = capabilities
        }
        return Hello(headUnitId: headUnitId!, agentVersion: agentVersion!, maxFrame: Int(frame), capabilities: capabilities)
    }

    /// Proves to the agent that this phone holds the pairing key it issued, and has the agent prove the same, in two
    /// requests. On every link but the head unit's own socket the agent tells a phone nothing until this is done.
    ///
    /// The phone sends its nonce A and gets the agent's nonce B with the agent's proof; it checks that, and sends its
    /// own. Both proofs are HMAC-SHA256 under the key, of a label and then
    /// `T = A || B || SHA-256(hello request) || SHA-256(hello reply)`, the two hashes being of the messages as they
    /// travelled: `nbt-auth-1` is the agent's label and `nbt-auth-2` the phone's.
    ///
    /// - Throws: `RemoteError` with `auth-failed` if the agent has no key for this phone or took the proof for wrong
    ///   (it then closes the link), with `unsupported` or `forbidden` if it asks for no `auth` on this link;
    ///   `AgentProofError` if the agent's own proof is wrong, after which nothing more is sent.
    public func auth(nonce: Data = AgentClient.newNonce(), mac: (Data) throws -> Data) async throws {
        guard let hashes = state.lock.withLock({ state.greeting }) else {
            throw ProtocolError("The head unit has to be greeted before anything is proved to it")
        }
        precondition(nonce.count == ProtocolConstants.authNonceBytes, "a nonce is \(ProtocolConstants.authNonceBytes) bytes")
        let answer = try await peer.request("auth", ["nonce": .string(Hex.encode(nonce))])
        guard let theirNonce = answer["nonce"]?.string.flatMap({ Hex.decode($0, count: ProtocolConstants.authNonceBytes) }),
              let theirProof = answer["proof"]?.string.flatMap({ Hex.decode($0, count: SHA256.byteCount) })
        else { throw ProtocolError(AgentClient.unreadable) }
        let transcript = nonce + theirNonce + hashes
        guard AgentClient.sameBytes(try mac(Data("nbt-auth-1".utf8) + transcript), theirProof) else { throw AgentProofError() }
        _ = try await peer.request("auth", ["proof": .string(Hex.encode(try mac(Data("nbt-auth-2".utf8) + transcript)))])
    }

    /// Pairs this phone: hands the agent the code its pairing window shows on the car's screen, and returns the 32-byte
    /// key the agent then made for this phone. It crosses the link once, here.
    ///
    /// - Throws: `RemoteError` with `forbidden` if no window is open, `rejected` for a wrong code, `bad-request` for
    ///   what is no code at all.
    public func pairingIssue(code: String) async throws -> Data {
        let result = try await peer.request("pairing.issue", ["code": .string(code)])
        guard let key = result["key"]?.string.flatMap({ Hex.decode($0, count: PairingKey.bytes) }) else {
            throw ProtocolError(AgentClient.unreadable)
        }
        return key
    }

    public func ping() async throws { _ = try await peer.request("ping") }

    public func info() async throws -> JSONObject { try await peer.request("info.get") }

    /// Every installed package, sorted by id. The agent sends a long list in pages; this asks for them all.
    public func packages() async throws -> [InstalledPackage] {
        var all = [InstalledPackage]()
        while true {
            var params = JSONObject()
            if let last = all.last { params["after"] = .string(last.id) }
            let page = try await peer.request("packages.list", params)
            guard let items = page["packages"]?.array else { throw ProtocolError(AgentClient.unreadable) }
            for item in items {
                guard let object = item.object, let id = object["id"]?.string else { throw ProtocolError(AgentClient.unreadable) }
                all.append(InstalledPackage(
                    id: id,
                    name: object["name"]?.string ?? id,
                    version: object["version"]?.string ?? "",
                    flags: object["flags"]?.array?.compactMap(\.string) ?? [],
                    hasSettings: object["settings"]?.bool ?? false
                ))
            }
            // An empty page that claims more would never end.
            if page["more"]?.bool != true || items.isEmpty { return all }
        }
    }

    public func sources() async throws -> JSONObject { try await peer.request("sources.list") }

    /// How Bluetooth serial stands at the agent. `unsupported` from an agent with no Bluetooth serial listener.
    public func serialStatus() async throws -> JSONObject { try await peer.request("serial.status") }

    public func autostart() async throws -> JSONObject { try await peer.request("autostart.get") }

    public func channelGet(package: String, channel: String) async throws -> ChannelSwitch {
        try AgentClient.channelSwitch(try await peer.request("channel.get", ["package": .string(package), "channel": .string(channel)]))
    }

    /// Switches the switched channel `channel` of `package` on or off, and returns how it then stands.
    public func channelSet(package: String, channel: String, on: Bool) async throws -> ChannelSwitch {
        try AgentClient.channelSwitch(
            try await peer.request("channel.set", ["package": .string(package), "channel": .string(channel), "on": .bool(on)]))
    }

    /// Tells the agent that this side has closed the channel `stream`, and takes nothing more of it.
    public func channelClose(stream: Int, reason: String = "closed") async throws {
        if let sink = await peer.channel(stream) { await peer.endChannel(stream, sink: sink) }
        try await peer.event("channel.close", ["stream": .int(Int64(stream)), "reason": .string(reason)])
    }

    /// Grants the agent `messages` more messages on the channel `stream`.
    public func channelCredit(stream: Int, messages: Int) async throws {
        precondition((1...65_535).contains(messages), "a channel.credit grants 1 to 65535 messages")
        try await peer.event("channel.credit", ["stream": .int(Int64(stream)), "messages": .int(Int64(messages))])
    }

    private static func channelSwitch(_ result: JSONObject) throws -> ChannelSwitch {
        guard let switched = result["switched"]?.bool, let on = result["on"]?.bool else { throw ProtocolError(unreadable) }
        return ChannelSwitch(switched: switched, on: on, open: Int(result["open"]?.int ?? 0))
    }

    /// Whether `text` is an id as `hello` carries them: 32 lower-case hex characters.
    public static func isId(_ text: String) -> Bool {
        text.utf8.count == 32 && text.utf8.allSatisfy { ($0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9")) || ($0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "f")) }
    }

    /// A nonce for `auth`: used once, so from the system's random source.
    public static func newNonce() -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<ProtocolConstants.authNonceBytes).map { _ in UInt8.random(in: 0...255, using: &generator) })
    }

    /// Compared in the same time whatever differs.
    private static func sameBytes(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        return zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}
