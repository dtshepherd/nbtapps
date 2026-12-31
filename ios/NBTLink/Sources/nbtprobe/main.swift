// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
//
// nbtprobe: the phone's side of the protocol from a Mac's command line, against the agent on the test bench
// (headunit/tools/bench.py agent ... --debug-tcp PORT). It is how the Swift library is tried without a simulator.
//
//   nbtprobe HOST PORT [--state DIR] [--pair CODE] [--call METHOD [PARAMS-JSON]]... [--channel PACKAGE NAME [--send TEXT]...]
//           [--key HEX] [--install FILE.nbtpkg]... [--remove ID]... [--logs PACKAGE OUT.zip] [--settings PACKAGE] [--checks] [--catalogue]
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
var installs = [String]()
var removes = [String]()
var trusted = [Data]()
var logs: (String, String)?
var settings: String?
var checks = false
var catalogue = false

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
    case "--install": installs.append(value())
    case "--remove": removes.append(value())
    case "--key":
        guard let key = Hex.decode(value(), count: 32) else { fail("--key takes 64 hex characters") }
        trusted.append(key)
    case "--logs": logs = (value(), value())
    case "--settings": settings = value()
    case "--checks": checks = true
    case "--catalogue": catalogue = true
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
    if catalogue {
        let source = OfficialCatalogue.source()
        let index = try await source.index().index
        print("catalogue: \(index.source.name), serial \(index.serial), \(index.packages.count) packages")
        for package in index.packages {
            let best = Resolver.best(package, agentVersion: hello.agentVersion)
            print("  \(package.id) \(best?.version ?? "(nothing for this agent)")\(package.community ? " [community]" : "") \(package.name)")
        }
    }
    if !installs.isEmpty || !removes.isEmpty {
        let store = PackageStore(folder: stateFolder.appendingPathComponent("packages"), trustedKeys: trusted + [Hex.decode(OfficialCatalogue.packageKey, count: 32)!])
        var held = [StoredPackage]()
        var blobs = [String: Blob]()
        for path in installs {
            let copy = await store.temporaryFile()
            try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: copy)
            let stored = try await store.add(file: copy)
            print("verified \(stored.id) \(stored.version): \(stored.size) bytes, flags \(stored.flags)")
            held.append(stored)
            blobs.merge(try await store.blobs(stored)) { a, _ in a }
        }
        await session.blobs.offer(blobs)
        let plan = try await session.client.jobPlan(
            install: held.map { ($0.id, $0.version) }, remove: removes.map { ($0, true) }, offers: held.map(\.offer))
        for step in plan.steps { print("plan: \(step.action) \(step.packageId) \(step.version)") }
        for problem in plan.problems { print("plan problem: \(problem.code) \(problem.id): \(problem.message)") }
        for missing in plan.missing { print("plan missing: \(missing.id) \(missing.version ?? "") for \(missing.requiredBy)") }
        print("plan: fetch \(plan.fetchBytes) B, install \(plan.installBytes) B, restart \(plan.restart), flags \(plan.flags)")
        guard let planId = plan.planId else { fail("the agent gave no plan to start") }
        await session.blobs.jobStarted()
        var job = try await session.client.jobStart(planId: planId)
        print("job \(planId): \(job.state)")
        for await event in session.events {
            switch event.name {
            case "job.progress":
                if let now = AgentClient.job(event.params) {
                    job = now
                    print("job: \(now.state) step \(now.step)/\(now.steps) \(now.packageId) \(now.phase ?? "") \(now.bytes.map { "\($0)/\(now.total ?? 0)" } ?? "")")
                }
            case "job.log": print("job log [\(event.params["source"]?.string ?? "")]: \(event.params["text"]?.string ?? "")")
            case "job.done":
                print("job done: \(event.params["state"]?.string ?? ""), restart \(event.params["restart"]?.string ?? "")")
                for step in AgentClient.stepResults(event.params["steps"]) {
                    print("  \(step.action) \(step.packageId) \(step.version): \(step.result) \(step.error ?? "")")
                }
            default: break
            }
            if event.name == "job.done" { break }
        }
        await session.blobs.jobEnded()
        for package in try await session.client.packages() { print("installed now: \(package.id) \(package.version)") }
    }
    if checks {
        for check in try await session.client.checksRun() {
            print("check \(check.id): \(check.state), \(check.title) (\(check.count) found\(check.fix != nil ? ", fix offered" : ""))")
        }
    }
    if let settings {
        for one in try await session.client.settingsGet(package: settings) {
            print("setting \(one.option.key) [\(one.option.type.rawValue)] \(one.state) \(one.value.map { "\($0)" } ?? "") : \(one.option.label)")
        }
    }
    if let (package, zip) = logs {
        let listing = try await session.client.filesList(package: package)
        for file in listing.files { print("log \(file.path): \(file.size) bytes") }
        let pulled = try await LogPull(client: session.client).run(
            package: package, files: listing.files, listingCut: listing.more,
            about: .init(packageName: package, packageVersion: nil, headUnitName: hello.headUnitId, agentVersion: hello.agentVersion),
            zip: URL(fileURLWithPath: zip))
        for one in pulled { print("pulled \(one.file.path): \(one.entry ?? "left out: \(one.failure ?? "")"), \(one.bytes) bytes, \(one.sent) over the link") }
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
