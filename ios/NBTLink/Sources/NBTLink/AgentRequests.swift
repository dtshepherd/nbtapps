// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
import Foundation

/// The agent's own package id: its logs and settings are asked for under it.
public let agentPackageId = "org.nbtapp.agent"

// MARK: jobs

/// One package version the phone can hand over, as `job.plan` offers it.
public struct JobOffer: Equatable, Sendable {
    public var id: String
    public var version: String
    public var sha256: String
    public var size: Int64
    public var manifestSha256: String
    /// 128 hex characters: the signature over the manifest that the agent is to check.
    public var signature: String
    /// The signature is the catalogue's, not the archive's own: only an agent that lists `detached-signature` takes it.
    public var detached = false

    public init(id: String, version: String, sha256: String, size: Int64, manifestSha256: String, signature: String, detached: Bool = false) {
        self.id = id
        self.version = version
        self.sha256 = sha256
        self.size = size
        self.manifestSha256 = manifestSha256
        self.signature = signature
        self.detached = detached
    }
}

public struct PlanStep: Equatable, Sendable, Identifiable {
    /// `install`, `update`, `remove`, or one of a later agent.
    public var action: String
    public var packageId: String
    public var version: String
    public var oldVersion: String?
    public var sha256: String?
    public var id: String { "\(action) \(packageId)" }
}

public struct PlanMissing: Equatable, Sendable {
    public var id: String
    public var version: String?
    public var requiredBy: String
}

public struct PlanProblem: Equatable, Sendable {
    public var code: String
    public var id: String
    public var message: String
}

/// The agent's answer to `job.plan`: what it would do, and what stands in the way.
public struct JobPlan: Equatable, Sendable {
    /// Present only when nothing is missing and there is no problem: what `job.start` takes.
    public var planId: String?
    public var steps = [PlanStep]()
    public var missing = [PlanMissing]()
    public var problems = [PlanProblem]()
    public var flags = [String]()
    public var fetchBytes: Int64 = 0
    public var installBytes: Int64 = 0
    /// `none`, `hmi-restart` or `required`.
    public var restart = "none"
}

public struct JobStepResult: Equatable, Sendable {
    public var action: String
    public var packageId: String
    public var version: String
    public var oldVersion: String?
    public var result: String
    public var error: String?
}

/// A job as the agent last described it.
public struct JobSnapshot: Equatable, Sendable {
    public var planId: String
    /// `fetching`, `paused`, `installing`, `restarting`, `succeeded`, `failed`, `cancelled`, or one of a later agent.
    public var state: String
    public var step = 0
    public var steps = 0
    public var packageId = ""
    public var phase: String?
    public var bytes: Int64?
    public var total: Int64?
    public var seq: Int64 = 0
    public var results = [JobStepResult]()
    public var restart = "none"

    public var ended: Bool { state == "succeeded" || state == "failed" || state == "cancelled" }
}

public struct JobStatus: Sendable {
    public var job: JobSnapshot?
    public var events: [AgentEvent]
    public var more: Bool
}

// MARK: files

public struct AgentFile: Equatable, Sendable, Identifiable {
    public var path: String
    public var size: Int64
    /// Seconds since 1970 by the head unit's clock; 0 where it is not known.
    public var modified: Int64
    public var id: String { path }
}

public struct FileFetch: Sendable {
    /// Nil for an empty file: nothing follows.
    public var stream: Int?
    public var size: Int64
    public var compress: String
}

// MARK: checks

public struct CheckFix: Equatable, Sendable {
    public var label: String
    public var detail: String
    public var restart: String
    public var token: String
}

public struct AgentCheck: Equatable, Sendable, Identifiable {
    public var id: String
    /// `ok`, `found`, `unknown`, or one of a later agent.
    public var state: String
    public var why: String?
    public var title: String
    public var detail: String
    public var count: Int64
    public var found: [String]
    public var more: Bool
    public var fix: CheckFix?
}

public struct CheckFixResult: Equatable, Sendable {
    public var state: String
    public var removed: Int64
    public var moved: Int64
    public var left: [String]
    public var stopped: Bool
    public var restart: String
}

// MARK: settings

public struct SettingState: Equatable, Sendable, Identifiable {
    public var option: SettingOption
    /// `unset`, `set`, or `by-hand` where the file holds something the option does not take.
    public var state: String
    public var value: SettingValue?
    /// What the file holds, where `state` is `by-hand`.
    public var raw: String?
    public var id: String { option.key }
}

public struct SettingRefusal: Equatable, Sendable {
    public var key: String
    public var reason: String
}

public struct AutostartState: Equatable, Sendable {
    public var on: Bool
    public var available: Bool
    public var reason: String?
    public var needsId: String?
    public var needsVersion: String?
    public var starts: [String]
}

extension AgentClient {
    private static let unreadableAnswer = "The head unit sent an answer this app can't read"

    // MARK: jobs

    /// Asks the agent what installing `install` and removing `remove` would take, given the packages this phone can
    /// hand over. Nothing changes on the head unit.
    public func jobPlan(install: [(id: String, version: String)], remove: [(id: String, deleteData: Bool)], offers: [JobOffer]) async throws -> JobPlan {
        if offers.contains(where: \.detached) && !capabilities.contains(ProtocolConstants.capabilityDetachedSignature) {
            throw ProtocolError("This head unit's agent is too old to install community packages. Update the agent first.")
        }
        let params: JSONObject = [
            "install": .array(install.map { .object(["id": .string($0.id), "version": .string($0.version)]) }),
            "remove": .array(remove.map { .object(["id": .string($0.id), "deleteData": .bool($0.deleteData)]) }),
            "offers": .array(offers.map { offer in
                .object([
                    "id": .string(offer.id), "version": .string(offer.version), "sha256": .string(offer.sha256), "size": .int(offer.size),
                    "manifestSha256": .string(offer.manifestSha256), "signature": .string(offer.signature),
                ])
            }),
        ]
        let result = try await peer.request("job.plan", params)
        var plan = JobPlan()
        plan.planId = result["planId"]?.string
        plan.steps = (result["steps"]?.array ?? []).compactMap { item in
            guard let step = item.object, let action = step["action"]?.string, let id = step["id"]?.string else { return nil }
            return PlanStep(action: action, packageId: id, version: step["version"]?.string ?? "",
                            oldVersion: step["oldVersion"]?.string, sha256: step["sha256"]?.string)
        }
        plan.missing = (result["missing"]?.array ?? []).compactMap { item in
            guard let entry = item.object, let id = entry["id"]?.string else { return nil }
            return PlanMissing(id: id, version: entry["version"]?.string, requiredBy: entry["requiredBy"]?.string ?? "")
        }
        plan.problems = (result["problems"]?.array ?? []).compactMap { item in
            guard let entry = item.object, let code = entry["code"]?.string else { return nil }
            return PlanProblem(code: code, id: entry["id"]?.string ?? "", message: entry["message"]?.string ?? "")
        }
        plan.flags = result["flags"]?.array?.compactMap(\.string) ?? []
        plan.fetchBytes = result["fetchBytes"]?.int ?? 0
        plan.installBytes = result["installBytes"]?.int ?? 0
        plan.restart = result["restart"]?.string ?? "none"
        return plan
    }

    public func jobStart(planId: String) async throws -> JobSnapshot {
        let result = try await peer.request("job.start", ["planId": .string(planId)])
        guard let job = result["job"]?.object.flatMap(AgentClient.job) else { throw ProtocolError(AgentClient.unreadableAnswer) }
        return job
    }

    public func jobCancel(planId: String) async throws {
        _ = try await peer.request("job.cancel", ["planId": .string(planId)])
    }

    /// The job the agent has, or had last, and its events after `after`.
    public func jobStatus(planId: String? = nil, after: Int64? = nil) async throws -> JobStatus {
        var params = JSONObject()
        if let planId { params["planId"] = .string(planId) }
        if let after { params["after"] = .int(after) }
        let result = try await peer.request("job.status", params)
        let events: [AgentEvent] = (result["events"]?.array ?? []).compactMap { item in
            guard let event = item.object, let name = event["event"]?.string else { return nil }
            return AgentEvent(name: name, seq: event["seq"]?.int, params: event["params"]?.object ?? JSONObject())
        }
        return JobStatus(job: result["job"]?.object.flatMap(AgentClient.job), events: events, more: result["more"]?.bool ?? false)
    }

    /// A job as `job.start`, `job.status` and the event `job.progress` describe it.
    public static func job(_ object: JSONObject) -> JobSnapshot? {
        guard let planId = object["planId"]?.string, let state = object["state"]?.string else { return nil }
        var job = JobSnapshot(planId: planId, state: state)
        job.step = Int(object["step"]?.int ?? 0)
        job.steps = Int(object["steps"]?.int ?? 0)
        job.packageId = object["id"]?.string ?? ""
        job.phase = object["phase"]?.string
        job.bytes = object["bytes"]?.int
        job.total = object["total"]?.int
        job.seq = object["seq"]?.int ?? 0
        if let result = object["result"]?.object {
            job.results = stepResults(result["steps"])
            job.restart = result["restart"]?.string ?? "none"
        }
        return job
    }

    /// The steps of a `job.done` event, or of a job's `result`.
    public static func stepResults(_ value: JSONValue?) -> [JobStepResult] {
        (value?.array ?? []).compactMap { item in
            guard let step = item.object, let action = step["action"]?.string, let id = step["id"]?.string else { return nil }
            return JobStepResult(action: action, packageId: id, version: step["version"]?.string ?? "", oldVersion: step["oldVersion"]?.string,
                                 result: step["result"]?.string ?? "", error: step["error"]?.string)
        }
    }

    // MARK: files

    /// The files of `area` (`logs`) that `package` names in its manifest. `more` says the list was cut.
    public func filesList(package: String, area: String = "logs") async throws -> (files: [AgentFile], more: Bool) {
        let result = try await peer.request("files.list", ["package": .string(package), "area": .string(area)])
        guard let items = result["files"]?.array else { throw ProtocolError(AgentClient.unreadableAnswer) }
        let files: [AgentFile] = items.compactMap { item in
            guard let file = item.object, let path = file["path"]?.string else { return nil }
            return AgentFile(path: path, size: file["size"]?.int ?? 0, modified: file["modified"]?.int ?? 0)
        }
        return (files, result["more"]?.bool ?? false)
    }

    /// Asks for a file, or with `offset` its end from there on. Its bytes go to `sink` as they come: raw deflate
    /// (RFC 1951) when the answer's `compress` is `deflate`.
    public func filesFetch(package: String, area: String = "logs", path: String, compress: String = "deflate", offset: Int64? = nil, sink: StreamSink) async throws -> FileFetch {
        var params: JSONObject = ["package": .string(package), "area": .string(area), "path": .string(path), "compress": .string(compress)]
        if let offset { params["offset"] = .int(offset) }
        let result = try await peer.requestStream("files.fetch", params, sink: sink)
        guard let size = result["size"]?.int else { throw ProtocolError(AgentClient.unreadableAnswer) }
        return FileFetch(stream: result["stream"]?.int.map { Int($0) }, size: size, compress: result["compress"]?.string ?? "none")
    }

    public func filesCancel(stream: Int) async throws {
        await peer.endStream(stream)
        _ = try await peer.request("files.cancel", ["stream": .int(Int64(stream))])
    }

    // MARK: checks

    /// Runs the agent's health checks and returns them all, each with at most one page of what it found.
    public func checksRun() async throws -> [AgentCheck] {
        let result = try await peer.request("checks.run")
        guard let items = result["checks"]?.array else { throw ProtocolError(AgentClient.unreadableAnswer) }
        return items.compactMap { item in
            guard let check = item.object, let id = check["id"]?.string else { return nil }
            let fix = check["fix"]?.object.flatMap { fix -> CheckFix? in
                guard let token = fix["token"]?.string else { return nil }
                return CheckFix(label: fix["label"]?.string ?? "Fix", detail: fix["detail"]?.string ?? "", restart: fix["restart"]?.string ?? "none", token: token)
            }
            return AgentCheck(
                id: id, state: check["state"]?.string ?? "unknown", why: check["why"]?.string, title: check["title"]?.string ?? id,
                detail: check["detail"]?.string ?? "", count: check["count"]?.int ?? 0, found: check["found"]?.array?.compactMap(\.string) ?? [],
                more: check["more"]?.bool ?? false, fix: fix)
        }
    }

    /// Applies the fix the check `id` offered. Refused with `stale` when what the check found has changed since.
    public func checksFix(id: String, token: String) async throws -> CheckFixResult {
        let result = try await peer.request("checks.fix", ["id": .string(id), "token": .string(token)])
        return CheckFixResult(
            state: result["state"]?.string ?? "", removed: result["removed"]?.int ?? 0, moved: result["moved"]?.int ?? 0,
            left: result["left"]?.array?.compactMap(\.string) ?? [], stopped: result["stopped"]?.bool ?? false, restart: result["restart"]?.string ?? "none")
    }

    // MARK: settings

    /// Every option of `package` and how it stands. The agent sends a long list in pages; this asks for them all.
    public func settingsGet(package: String) async throws -> [SettingState] {
        var all = [SettingState]()
        var from: String?
        while true {
            var params: JSONObject = ["package": .string(package)]
            if let from { params["from"] = .string(from) }
            let page = try await peer.request("settings.get", params)
            guard let items = page["options"]?.array else { throw ProtocolError(AgentClient.unreadableAnswer) }
            for item in items {
                guard let object = item.object else { continue }
                let option = ManifestParser.settingOption(object)
                var value: SettingValue?
                switch (option.type, object["value"]) {
                case (.bool, .bool(let flag)?): value = .bool(flag)
                case (.int, .int(let number)?): value = .number(number)
                case (.text, .string(let text)?), (.select, .string(let text)?): value = .text(text)
                default: break
                }
                all.append(SettingState(option: option, state: object["state"]?.string ?? "unset", value: value, raw: object["raw"]?.string))
            }
            guard let next = page["next"]?.string, !items.isEmpty else { return all }
            from = next
        }
    }

    /// Sets and resets options of `package`. The agent takes all of it or none.
    ///
    /// - Throws: `RemoteError` with the code `invalid` where it refuses values; `settingRefusals` reads which.
    public func settingsSet(package: String, set: [(key: String, value: SettingValue)] = [], reset: [String] = []) async throws {
        var params: JSONObject = ["package": .string(package)]
        if !set.isEmpty {
            var values = JSONObject()
            for entry in set { values[entry.key] = entry.value.json }
            params["set"] = .object(values)
        }
        if !reset.isEmpty { params["reset"] = .array(reset.map { .string($0) }) }
        _ = try await peer.request("settings.set", params)
    }

    public static func settingRefusals(_ error: RemoteError) -> [SettingRefusal] {
        (error.error["keys"]?.array ?? []).compactMap { item in
            guard let entry = item.object, let key = entry["key"]?.string else { return nil }
            return SettingRefusal(key: key, reason: entry["reason"]?.string ?? "")
        }
    }

    // MARK: the head unit itself

    /// Restarts the HMI (`hmi-restart`) or the head unit (`required`). The link ends with it.
    public func systemRestart(kind: String) async throws {
        _ = try await peer.request("system.restart", ["kind": .string(kind)])
    }

    public func autostartState() async throws -> AutostartState { AgentClient.autostart(try await peer.request("autostart.get")) }

    public func autostartSet(on: Bool) async throws -> AutostartState {
        AgentClient.autostart(try await peer.request("autostart.set", ["on": .bool(on)]))
    }

    private static func autostart(_ result: JSONObject) -> AutostartState {
        let needs = result["needs"]?.object
        return AutostartState(
            on: result["on"]?.bool ?? false, available: result["available"]?.bool ?? false, reason: result["reason"]?.string,
            needsId: needs?["id"]?.string, needsVersion: needs?["version"]?.string, starts: result["starts"]?.array?.compactMap(\.string) ?? [])
    }

    /// Has the agent take Bluetooth serial down and up again. `sent` or `armed`.
    public func serialReset() async throws -> String {
        try await peer.request("serial.reset")["state"]?.string ?? ""
    }

    public func sourceAdd(_ params: JSONObject) async throws -> JSONObject { try await peer.request("source.add", params) }

    public func sourceRemove(id: String) async throws { _ = try await peer.request("source.remove", ["id": .string(id)]) }
}
