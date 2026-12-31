// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
import Foundation
import NBTLink
import XCTest

final class ChannelTests: XCTestCase {
    private func pairedSession() async throws -> (AgentSession, StandInAgent, PlainPairingKeys) {
        let (near, far) = PipeLink.pair()
        let agent = StandInAgent(link: far)
        await agent.start()
        let session = AgentSession(link: near)
        let hello = try await session.open(phoneId: String(repeating: "cd", count: 16), phoneName: "Test")
        XCTAssertEqual(hello.headUnitId, StandInAgent.headUnitId)
        let keys = PlainPairingKeys()
        let before = try await session.authenticate(keys: keys)
        XCTAssertEqual(before, .needsPairing)
        await assertRefused("rejected") { try await session.pair(code: "000000", keys: keys) }
        try await session.pair(code: "123456", keys: keys)
        XCTAssertTrue(keys.has(StandInAgent.headUnitId))
        return (session, agent, keys)
    }

    func testPairThenAuthOnALaterLink() async throws {
        let (first, _, keys) = try await pairedSession()
        await first.close()

        let (near, far) = PipeLink.pair()
        let agent = StandInAgent(link: far)
        await agent.start()
        let session = AgentSession(link: near)
        _ = try await session.open(phoneId: String(repeating: "cd", count: 16), phoneName: "Test")
        let outcome = try await session.authenticate(keys: keys)
        XCTAssertEqual(outcome, .authenticated)
        let info = try await session.client.info()
        XCTAssertEqual(info["agentVersion"]?.string, "1.7.0")
        await session.close()
    }

    /// Far more messages than either side's first credit, each way: they all come back, in order, so the grants went
    /// out both ways as the messages were taken.
    func testMessagesGoBothWaysUnderCredit() async throws {
        let (session, agent, _) = try await pairedSession()
        let channel = try await session.openChannel(package: "org.nbtapp.chan", channel: "echo")
        let stream = await channel.stream
        XCTAssertEqual(stream, 32768)
        let version = await channel.version
        XCTAssertEqual(version, "1.0.0")

        let count = 100
        let sending = Task {
            for number in 0..<count { try await channel.send(Data("message \(number)".utf8)) }
        }
        for number in 0..<count {
            let message = await channel.receive()
            XCTAssertEqual(message.map { String(decoding: $0, as: UTF8.self) }, "message \(number)")
        }
        try await sending.value
        XCTAssertGreaterThanOrEqual(agent.counts.creditEvents, count / AgentChannel.grantEvery - 1)

        await channel.close()
        let state = await channel.state
        XCTAssertEqual(state, .closed(.byApp))
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(agent.counts.closedBy, "closed")
        do {
            try await channel.send(Data([1]))
            XCTFail("sent on a closed channel")
        } catch is ChannelClosedError {
        }
        // The link is still up.
        try await session.client.ping()
        await session.close()
    }

    func testTheAgentClosesTheChannel() async throws {
        let (session, agent, _) = try await pairedSession()
        let channel = try await session.openChannel(package: "org.nbtapp.chan", channel: "echo")
        try await channel.send(Data("last".utf8))
        // What came before the end is still had after it.
        try await Task.sleep(for: .milliseconds(50))
        await agent.closeChannel(reason: "package-changed")
        let message = await channel.receive()
        XCTAssertEqual(message, Data("last".utf8))
        let end = await channel.receive()
        XCTAssertNil(end)
        let state = await channel.state
        XCTAssertEqual(state, .closed(.byAgent("package-changed")))
        await session.close()
    }

    func testAJobPausesTheChannel() async throws {
        let (session, agent, _) = try await pairedSession()
        let channel = try await session.openChannel(package: "org.nbtapp.chan", channel: "echo")
        await agent.say("channel.paused")
        try await session.client.ping()
        var state = await channel.state
        XCTAssertEqual(state, .paused)
        let sending = Task { try await channel.send(Data("held".utf8)) }
        try await Task.sleep(for: .milliseconds(50))
        await agent.say("channel.resumed")
        try await sending.value
        let message = await channel.receive()
        XCTAssertEqual(message, Data("held".utf8))
        state = await channel.state
        XCTAssertEqual(state, .open)
        await session.close()
    }

    func testAnUnknownChannelIsRefused() async throws {
        let (session, agent, _) = try await pairedSession()
        await assertRefused("not-found") { _ = try await session.openChannel(package: "org.nbtapp.chan", channel: "nothing") }
        withExtendedLifetime(agent) {}
        await session.close()
    }

    func testTheLinkEndsTheChannel() async throws {
        let (session, agent, _) = try await pairedSession()
        let channel = try await session.openChannel(package: "org.nbtapp.chan", channel: "echo")
        await agent.say("link.closing", ["reason": "forgotten"])
        let end = await channel.receive()
        XCTAssertNil(end)
        let state = await channel.state
        XCTAssertEqual(state, .closed(.linkLost("The head unit has forgotten this phone. Pair again.")))
        XCTAssertEqual(session.closing, "forgotten")
        let reason = await session.ended()
        XCTAssertEqual(reason, "The head unit has forgotten this phone. Pair again.")
    }
}
