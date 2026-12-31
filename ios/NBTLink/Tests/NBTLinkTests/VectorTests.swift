// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
import Foundation
import NBTLink
import XCTest

final class ProtocolConstantsTests: XCTestCase {
    /// `spec/protocol/constants.txt` and `ProtocolConstants` say the same, name for name.
    func testConstantsAreTheSpecs() throws {
        var seen = Set<String>()
        for line in try Spec.lines("protocol/constants.txt") {
            let parts = line.split(separator: " ", maxSplits: 1)
            XCTAssertEqual(parts.count, 2, line)
            let name = String(parts[0])
            XCTAssertEqual(ProtocolConstants.all[name], String(parts[1]), name)
            seen.insert(name)
        }
        XCTAssertEqual(seen, Set(ProtocolConstants.all.keys))
        XCTAssertGreaterThan(seen.count, 30)
    }
}

final class FrameVectorTests: XCTestCase {
    func testFramesVectors() throws {
        var good = 0, bad = 0
        for line in try Spec.lines("protocol/frames.vectors") {
            let parts = line.split(separator: " ")
            switch parts[0] {
            case "magic":
                XCTAssertEqual(Spec.hex(parts[1]), FrameCodec.magic)
            case "frame":
                let (type, flags, stream) = (Int(parts[1])!, Int(parts[2])!, Int(parts[3])!)
                let payload = Spec.hex(parts[4])
                let whole = Spec.hex(parts[5])
                XCTAssertEqual(FrameCodec.encode(type: type, flags: flags, stream: stream, payload: payload), whole, line)
                let expected = Frame(type: type, flags: flags, stream: stream, payload: payload)

                var decoder = FrameDecoder()
                decoder.feed(whole)
                XCTAssertEqual(try decoder.next(), expected)
                XCTAssertNil(try decoder.next())

                // Cut off anywhere, a good frame is not an error: the decoder waits for more.
                var slow = FrameDecoder()
                for (index, byte) in whole.enumerated() {
                    XCTAssertNil(try slow.next(), "a frame after \(index) of \(whole.count) bytes")
                    slow.feed([byte])
                }
                XCTAssertEqual(try slow.next(), expected)
                good += 1
            case "bad":
                var decoder = FrameDecoder()
                decoder.feed(Spec.hex(parts[1]))
                XCTAssertThrowsError(try decoder.next(), line)
                XCTAssertThrowsError(try decoder.next(), "every later call throws too")
                bad += 1
            default:
                XCTFail("unknown line: \(line)")
            }
        }
        XCTAssertEqual(good, 7)
        XCTAssertEqual(bad, 12)
    }

    func testTwoFramesInOneRead() throws {
        var decoder = FrameDecoder()
        decoder.feed(FrameCodec.encode(type: 1, flags: 0, stream: 0, payload: Data("{}".utf8)) + FrameCodec.encode(type: 2, flags: 2, stream: 40000, payload: Data([1, 2])))
        XCTAssertEqual(try decoder.next()?.type, 1)
        let second = try decoder.next()
        XCTAssertEqual(second?.stream, 40000)
        XCTAssertEqual(second?.last, true)
        XCTAssertNil(try decoder.next())
    }

    func testLowerLimitAfterHello() throws {
        var decoder = FrameDecoder()
        decoder.maxPayload = 4096
        decoder.feed(FrameCodec.encode(type: 2, flags: 0, stream: 1, payload: Data(count: 4097)).prefix(8))
        XCTAssertThrowsError(try decoder.next())
    }
}

final class JSONProfileTests: XCTestCase {
    /// `%HH` stands for the byte HH; a note may follow two spaces and a `#`.
    private func input(_ text: Substring) -> Data {
        var body = text
        if let note = body.range(of: "  #") { body = body[..<note.lowerBound] }
        var out = Data()
        var bytes = Array(body.utf8)[...]
        while let byte = bytes.first {
            if byte == UInt8(ascii: "%") {
                out.append(Hex.decode(String(decoding: bytes.dropFirst().prefix(2), as: UTF8.self))!)
                bytes = bytes.dropFirst(3)
            } else {
                out.append(byte)
                bytes = bytes.dropFirst()
            }
        }
        return out
    }

    func testProfileVectors() throws {
        var ok = 0, bad = 0
        for line in try Spec.lines("json-profile.vectors") {
            if line.hasPrefix("ok ") {
                XCTAssertNoThrow(try JSON.parseObject(input(line.dropFirst(3))), line)
                ok += 1
            } else if line == "bad" || line.hasPrefix("bad ") {
                XCTAssertThrowsError(try JSON.parseObject(input(line.dropFirst(min(4, line.count)))), line)
                bad += 1
            } else {
                XCTFail("unknown line: \(line)")
            }
        }
        XCTAssertGreaterThan(ok, 15)
        XCTAssertGreaterThan(bad, 80)
    }

    func testWhatIsWrittenIsReadBack() throws {
        let object: JSONObject = [
            "text": "quote \" slash \\ / newline \n tab \t nul \u{0} é € 😀",
            "numbers": [0, -1, 9_007_199_254_740_991],
            "nested": ["yes": true, "no": false, "nothing": .null, "empty": [:]],
        ]
        let bytes = JSON.encode(object)
        XCTAssertEqual(try JSON.parseObject(bytes), object)
        XCTAssertEqual(try JSON.parseObject(Data(JSON.pretty(.object(object)).utf8)), object)
    }

    func testMembersKeepTheirOrder() {
        XCTAssertEqual(String(decoding: JSON.encode(["id": 1, "method": "info.get", "params": [:]]), as: UTF8.self),
                       #"{"id":1,"method":"info.get","params":{}}"#)
    }
}

final class KeepAliveTests: XCTestCase {
    func testPingsThenCloses() {
        var rule = KeepAlive(pingAfterMs: 10_000, silenceMs: 30_000, startMs: 0)
        XCTAssertEqual(rule.step(nowMs: 0, lastHeardMs: 0), .wait(10_000))
        XCTAssertEqual(rule.step(nowMs: 10_000, lastHeardMs: 0), .ping)
        XCTAssertEqual(rule.step(nowMs: 10_000, lastHeardMs: 0), .wait(10_000))
        XCTAssertEqual(rule.step(nowMs: 20_000, lastHeardMs: 0), .ping)
        XCTAssertEqual(rule.step(nowMs: 30_000, lastHeardMs: 0), .close(silentMs: 30_000, pinged: true))
    }

    func testAnythingHeardCounts() {
        var rule = KeepAlive(pingAfterMs: 10_000, silenceMs: 30_000, startMs: 0)
        XCTAssertEqual(rule.step(nowMs: 10_000, lastHeardMs: 0), .ping)
        XCTAssertEqual(rule.step(nowMs: 12_000, lastHeardMs: 11_000), .wait(9_000))
    }

    func testAPhoneThatSleptSendsNoLatePing() {
        var rule = KeepAlive(pingAfterMs: 10_000, silenceMs: 30_000, startMs: 0)
        XCTAssertEqual(rule.step(nowMs: 45_000, lastHeardMs: 0), .close(silentMs: 45_000, pinged: false))
    }
}
