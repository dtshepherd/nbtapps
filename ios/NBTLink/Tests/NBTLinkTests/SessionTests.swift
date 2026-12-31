// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
import Foundation
import NBTLink
import XCTest

/// The agent of `spec/protocol/session.vectors`, played back: it holds the phone to the bytes the file has for it, and
/// answers with the bytes the agent sent.
private actor RecordedAgent {
    enum Line {
        case fromPhone(Data)
        case fromAgent(Data)
    }

    private let link: Link
    private var lines: ArraySlice<Line>
    private(set) var fault: String?
    private(set) var matched = 0

    init(link: Link, lines: [Line]) {
        self.link = link
        self.lines = lines[...]
    }

    func run() async {
        var unread = Data()
        var expected = FrameCodec.magic
        while true {
            // What the phone has to say next: the magic bytes, then each of its frames in turn.
            while unread.count < expected.count {
                guard let chunk = try? await link.read() else {
                    if !lines.isEmpty { fault = fault ?? "the phone ended the link with \(lines.count) lines left" }
                    return
                }
                unread.append(chunk)
            }
            guard unread.prefix(expected.count) == expected else {
                fault = "the phone sent \(Hex.encode(unread.prefix(expected.count))), not \(Hex.encode(expected))"
                link.close()
                return
            }
            unread = Data(unread.dropFirst(expected.count))
            if expected != FrameCodec.magic { matched += 1 }
            while case .fromAgent(let frame)? = lines.first {
                lines = lines.dropFirst()
                try? await link.write(frame)
            }
            guard case .fromPhone(let next)? = lines.first else {
                link.close()
                return
            }
            lines = lines.dropFirst()
            expected = next
        }
    }
}

final class SessionVectorTests: XCTestCase {
    /// The start of the recorded conversation, up to where the agent first asks the phone for a blob: the greeting,
    /// the pairing and `auth`, and what the agent then tells a paired phone. The phone's frames are the file's, byte
    /// for byte, so the two proofs of `auth` are the ones the agent took.
    func testTheRecordedConversation() async throws {
        var lines = [RecordedAgent.Line]()
        for line in try Spec.lines("protocol/session.vectors") {
            let parts = line.split(separator: " ")
            switch parts[0] {
            case "magic": XCTAssertEqual(Spec.hex(parts[1]), FrameCodec.magic)
            case ">": lines.append(.fromPhone(Spec.hex(parts[1])))
            case "<": lines.append(.fromAgent(Spec.hex(parts[1])))
            default: XCTFail("unknown line: \(line)")
            }
        }
        // Through the answer to request 17, checks.run: 17 requests and their 17 answers.
        let (near, far) = PipeLink.pair()
        let agent = RecordedAgent(link: far, lines: Array(lines.prefix(34)))
        let playing = Task { await agent.run() }

        let peer = Peer(link: near, dialled: true)
        let reading = Task { await peer.run() }
        let client = AgentClient(peer: peer, offeredFrame: ProtocolConstants.serialMaxFrame)

        await assertRefused("bad-state") { _ = try await client.info() }
        let hello = try await client.hello(phoneId: "5f2c9a1e07b34d6688a0c1d2e3f40516", phoneName: "Pixel 9")
        XCTAssertEqual(hello.headUnitId, "000102030405060708090a0b0c0d0e0f")
        XCTAssertEqual(hello.agentVersion, "1.7.0")
        XCTAssertEqual(hello.capabilities, ["autostart", "detached-signature", "files", "checks", "settings", "channels"])
        let frame = await peer.maxFrame
        XCTAssertEqual(frame, 4096)

        await assertRefused("unauthenticated") { _ = try await client.info() }
        try await client.ping()
        await assertRefused("forbidden") { _ = try await client.pairingIssue(code: "000000") }
        await assertRefused("rejected") { _ = try await client.pairingIssue(code: "951121") }
        let key = try await client.pairingIssue(code: "951120")
        XCTAssertEqual(Hex.encode(key), "1415161718191a1b1c1d1e1f202122232425262728292a2b2c2d2e2f30313233")
        try await client.auth(nonce: Hex.decode("5a0f3c9d2e7b4a61c8d5e2f7a4b1c6d3")!) { PairingKey.mac(key: key, message: $0) }

        let info = try await client.info()
        XCTAssertEqual(info["agentVersion"]?.string, "1.7.0")
        XCTAssertEqual(info["free"]?.object?["app"]?.int, 500_000_000)
        let packages = try await client.packages()
        XCTAssertEqual(packages, [])
        let sources = try await client.sources()
        XCTAssertEqual(sources["sources"]?.array?.first?.object?["embedded"]?.bool, true)
        await assertRefused("unsupported") {
            _ = try await peer.request("source.add", ["name": "Somebody else", "key": "e114797b0ae9d3741e295ab5168d083d996c63ffcb19ebd3a84d199302956da9"])
        }
        await assertRefused("forbidden") {
            _ = try await peer.request("source.remove", ["key": "18680457e3b23112c2f64935bdf852c263df25880d99ece34561c01c76a9758d"])
        }
        try await client.ping()
        let status = try await peer.request("job.status")
        XCTAssertEqual(status["more"]?.bool, false)
        let checks = try await peer.request("checks.run")
        XCTAssertEqual(checks["checks"]?.array?.count, 2)

        await playing.value
        let fault = await agent.fault
        XCTAssertNil(fault)
        let matched = await agent.matched
        XCTAssertEqual(matched, 17)
        let reason = await reading.value
        XCTAssertEqual(reason, "The head unit closed the link")
    }

    /// A wrong proof from the agent ends `auth` before the phone has sent its own.
    func testAnAgentWithAnotherKeyIsRefused() async throws {
        let (near, far) = PipeLink.pair()
        let agent = StandInAgent(link: far)
        await agent.start()
        let session = AgentSession(link: near)
        _ = try await session.open(phoneId: String(repeating: "ab", count: 16), phoneName: "Test")
        let keys = PlainPairingKeys()
        try keys.put(StandInAgent.headUnitId, key: Data(repeating: 9, count: 32))
        do {
            _ = try await session.authenticate(keys: keys)
            XCTFail("the agent's proof was taken")
        } catch is AgentProofError {
        }
        await session.close()
    }
}
