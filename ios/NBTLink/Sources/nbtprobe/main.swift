// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
//
// nbtprobe: the phone's side of the protocol from a Mac's command line, against the agent on the test bench
// (headunit/tools/bench.py agent ... --debug-tcp PORT). It is how the Swift library is tried without a simulator.
//
//   nbtprobe HOST PORT [--state DIR] [--pair CODE] [--call METHOD [PARAMS-JSON]]... [--channel PACKAGE NAME [--send TEXT]...]
//
// --state DIR keeps this "phone's" id and its pairing keys, in the clear, in DIR (default: a folder in /tmp).
import Foundation
import NBTLink

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("nbtprobe: \(message)\n".utf8))
    exit(1)
}

var arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count >= 2, let port = UInt16(arguments[1]) else {
    fail("usage: nbtprobe HOST PORT [--state DIR] [--pair CODE] [--call METHOD [PARAMS-JSON]]... [--channel PACKAGE NAME [--send TEXT]...]")
}
let host = arguments[0]
arguments.removeFirst(2)

var stateFolder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("nbtprobe")
var pairCode: String?
var calls = [(String, JSONObject)]()
var channel: (String, String)?
var sends = [String]()

while !arguments.isEmpty {
    let option = arguments.removeFirst()
    func value() -> String {
        guard !arguments.isEmpty else { fail("\(option) needs a value") }
        return arguments.removeFirst()
    }
    switch option {
    case "--state": stateFolder = URL(fileURLWithPath: value())
    case "--pair": pairCode = value()
    case "--call":
        let method = value()
        var params = JSONObject()
        if let next = arguments.first, next.hasPrefix("{") {
            arguments.removeFirst()
            do { params = try JSON.parseObject(Data(next.utf8)) } catch { fail("\(next): \(error)") }
        }
        calls.append((method, params))
    case "--channel": channel = (value(), value())
    case "--send": sends.append(value())
    default: fail("unknown option \(option)")
    }
}

try FileManager.default.createDirectory(at: stateFolder, withIntermediateDirectories: true)
let idFile = stateFolder.appendingPathComponent("phone-id")
var phoneId = (try? String(contentsOf: idFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
if !AgentClient.isId(phoneId) {
    phoneId = Hex.encode((0..<16).map { _ in UInt8.random(in: 0...255) })
    try phoneId.write(to: idFile, atomically: true, encoding: .utf8)
}
let keys = PlainPairingKeys(file: stateFolder.appendingPathComponent("pairing-keys.json"))

do {
    let link = try await TCPLink.connect(host: host, port: port)
    let session = AgentSession(link: link)
    let hello = try await session.open(phoneId: phoneId, phoneName: "nbtprobe")
    print("hello: agent \(hello.agentVersion), head unit \(hello.headUnitId), frames of \(hello.maxFrame)")
    print("capabilities: \(hello.capabilities.joined(separator: " "))")

    if let pairCode {
        try await session.pair(code: pairCode, keys: keys)
        print("paired, and auth done")
    } else {
        let outcome = try await session.authenticate(keys: keys)
        print("auth: \(outcome)")
        if outcome == .needsPairing || outcome == .keyRefused {
            if outcome == .keyRefused { try keys.remove(hello.headUnitId) }
            fail("this phone is not paired: open a pairing window (nbtctl pair) and run again with --pair CODE")
        }
    }

    print("info.get: \(JSON.pretty(.object(try await session.client.info())))")
    for package in try await session.client.packages() {
        print("installed: \(package.id) \(package.version) (\(package.name))")
    }
    for (method, params) in calls {
        do {
            print("\(method): \(JSON.pretty(.object(try await session.peer.request(method, params))))")
        } catch let error as RemoteError {
            print("\(method): refused, \(error)")
        }
    }
    if let (package, name) = channel {
        let open = try await session.openChannel(package: package, channel: name)
        print("channel \(package) \(name): open on stream \(await open.stream), version \(await open.version)")
        for text in sends {
            try await open.send(Data(text.utf8))
            guard let answer = await open.receive() else { fail("the channel ended: \(await open.state)") }
            print("sent \(text.utf8.count) B, received: \(String(decoding: answer, as: UTF8.self))")
        }
        await open.close()
        print("channel closed")
    }
    await session.close("done")
    _ = await session.ended()
} catch {
    fail("\(error)")
}
