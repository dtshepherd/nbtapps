// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
import Foundation
import NBTLink
import Observation
import UIKit

/// What the user is asked to agree to before a job starts: the agent's plan, and the packages this phone hands over.
struct PendingJob: Identifiable {
    let id = UUID()
    var title: String
    var plan: JobPlan
    var names: [String: String]
}

/// One head unit as the screens see it: whether a link to its agent is up, whether this phone is paired with it, and
/// what the agent has said.
@MainActor
@Observable
final class HeadUnitConnection: Identifiable {
    enum Phase: Equatable {
        case idle
        case connecting
        /// The link is up, and the agent wants the code from the car's screen before it says anything.
        case needsPairing
        case ready
        /// The link ended, for the reason given.
        case ended(String)
    }

    let title: String
    private(set) var phase = Phase.idle
    private(set) var hello: Hello?
    private(set) var info: JSONObject?
    private(set) var packages: [InstalledPackage] = []
    /// What went wrong with the last thing the user asked for, in words for them.
    var problem: String?
    /// The agent's events and the link's own turns, newest last.
    private(set) var log: [String] = []

    /// A plan made and waiting for the user's yes.
    var pending: PendingJob?
    /// The job the agent is running, or ran last while this app watched.
    private(set) var job: JobSnapshot?
    private(set) var jobTitle = ""
    private(set) var jobLines: [String] = []
    /// What is being got ready before a plan can be asked for, such as a download. Nil when nothing is.
    private(set) var preparing: String?
    /// The link is down while a job runs, and this app is trying to get it back.
    private(set) var rejoining = false

    @ObservationIgnored private var jobBlobs = [String: Blob]()
    @ObservationIgnored private var background = UIBackgroundTaskIdentifier.invalid
    @ObservationIgnored private var rejoin: Task<Void, Never>?

    @ObservationIgnored var onHello: ((Hello) -> Void)?
    @ObservationIgnored private let model: AppModel
    @ObservationIgnored private let makeLink: @Sendable () async throws -> Link
    @ObservationIgnored private var session: AgentSession?

    init(title: String, model: AppModel, makeLink: @escaping @Sendable () async throws -> Link) {
        self.title = title
        self.model = model
        self.makeLink = makeLink
    }

    var isUp: Bool { phase == .ready || phase == .needsPairing }

    func connect() async {
        guard !isUp, phase != .connecting else { return }
        await connect(retryAfterRefusal: true)
    }

    private func connect(retryAfterRefusal: Bool) async {
        phase = .connecting
        problem = nil
        do {
            let link = try await makeLink()
            let session = AgentSession(link: link)
            self.session = session
            let hello = try await session.open(phoneId: model.phoneId, phoneName: model.phoneName)
            self.hello = hello
            onHello?(hello)
            note("Connected over \(session.kind): agent \(hello.agentVersion)")
            watch(session)
            switch try await session.authenticate(keys: model.keys) {
            case .authenticated, .notNeeded:
                phase = .ready
                await refresh()
                await follow(session)
            case .needsPairing:
                phase = .needsPairing
            case .keyRefused:
                // The head unit has forgotten this phone: the key is of no more use, and the agent closed the link.
                try? model.keys.remove(hello.headUnitId)
                note("The head unit no longer knows this phone's key")
                if retryAfterRefusal {
                    _ = await session.ended()
                    await connect(retryAfterRefusal: false)
                }
            }
        } catch {
            await session?.close()
            if case .ended = phase {} else { phase = .ended(HeadUnitConnection.words(error)) }
        }
    }

    /// Follows `session` to its end, and logs the agent's events meanwhile.
    private func watch(_ session: AgentSession) {
        Task { [weak self] in
            for await event in session.events {
                guard let self else { return }
                if event.name.hasPrefix("job.") {
                    await self.apply(event, on: session)
                } else {
                    self.note("\(event.name) \(String(decoding: JSON.encode(event.params), as: UTF8.self))")
                }
            }
        }
        Task { [weak self] in
            let reason = await session.ended()
            guard let self, self.session === session else { return }
            self.session = nil
            self.phase = .ended(reason)
            self.note(reason)
            if session.closing == "forgotten", let id = self.hello?.headUnitId { try? self.model.keys.remove(id) }
            self.linkEnded()
        }
    }

    /// Hands the agent the code its pairing window shows on the car's screen.
    func pair(code: String) async {
        guard let session, phase == .needsPairing else { return }
        problem = nil
        do {
            try await session.pair(code: code, keys: model.keys)
            note("Paired")
            phase = .ready
            await refresh()
            await follow(session)
        } catch let error as RemoteError {
            switch error.code {
            case "rejected": problem = "That isn't the code on the car's screen."
            case "forbidden": problem = "No pairing window is open. Choose Pair a phone on the head unit, then type the code it shows."
            default: problem = HeadUnitConnection.words(error)
            }
        } catch {
            problem = HeadUnitConnection.words(error)
        }
    }

    func disconnect() async {
        await session?.close("Disconnected")
    }

    /// Reads again what the agent says of itself and what is installed.
    func refresh() async {
        guard let session, phase == .ready else { return }
        do {
            info = try await session.client.info()
            packages = try await session.client.packages()
        } catch {
            problem = HeadUnitConnection.words(error)
        }
    }

    /// Sends any request, its params as JSON text, and gives the answer as text: for trying the agent out.
    func request(method: String, params: String) async -> String {
        guard let session else { return "Not connected" }
        do {
            let object = try JSON.parseObject(Data((params.isEmpty ? "{}" : params).utf8))
            return JSON.pretty(.object(try await session.peer.request(method, object)))
        } catch let error as JSONProfileError {
            return "The params aren't JSON the agent takes: \(error.description)"
        } catch {
            return HeadUnitConnection.words(error)
        }
    }

    func openChannel(package: String, channel: String) async throws -> AgentChannel {
        guard let session else { throw LinkClosedError("Not connected") }
        return try await session.openChannel(package: package, channel: channel)
    }

    func channelSwitch(package: String, channel: String, on: Bool?) async throws -> ChannelSwitch {
        guard let session else { throw LinkClosedError("Not connected") }
        if let on { return try await session.client.channelSet(package: package, channel: channel, on: on) }
        return try await session.client.channelGet(package: package, channel: channel)
    }

    // MARK: jobs

    var jobRunning: Bool { job.map { !$0.ended } ?? false }

    var agentVersion: String? { hello?.agentVersion }

    var client: AgentClient? { phase == .ready ? session?.client : nil }

    /// Gets the packages `needed` onto this phone, then asks the agent for a plan to install them.
    func prepareInstall(title: String, needed: [Resolver.Needed], library: Library) async {
        guard let session, phase == .ready, !jobRunning, preparing == nil else { return }
        problem = nil
        defer { preparing = nil }
        do {
            var held = [StoredPackage]()
            var blobs = [String: Blob]()
            for item in needed {
                preparing = "Downloading \(item.package.name) \(item.version.version)"
                let stored = try await library.store.obtain(package: item.package, version: item.version, from: library.source)
                held.append(stored)
                blobs.merge(try await library.store.blobs(stored)) { first, _ in first }
            }
            preparing = "Asking the head unit"
            await session.blobs.offer(blobs)
            jobBlobs = blobs
            let plan = try await session.client.jobPlan(install: held.map { ($0.id, $0.version) }, remove: [], offers: held.map(\.offer))
            pending = PendingJob(title: title, plan: plan, names: Dictionary(held.map { ($0.id, $0.name) }) { first, _ in first })
        } catch {
            problem = HeadUnitConnection.words(error)
        }
    }

    func prepareRemove(_ package: InstalledPackage, deleteData: Bool) async {
        guard let session, phase == .ready, !jobRunning else { return }
        problem = nil
        do {
            await session.blobs.offer([:])
            jobBlobs = [:]
            let plan = try await session.client.jobPlan(install: [], remove: [(package.id, deleteData)], offers: [])
            pending = PendingJob(title: "Remove \(package.name)", plan: plan, names: [package.id: package.name])
        } catch {
            problem = HeadUnitConnection.words(error)
        }
    }

    /// The user agreed to the plan in hand.
    func start(_ pending: PendingJob) async {
        guard let session, let planId = pending.plan.planId else { return }
        self.pending = nil
        do {
            await session.blobs.jobStarted()
            jobTitle = pending.title
            jobLines = []
            job = try await session.client.jobStart(planId: planId)
            holdBackgroundTime()
        } catch {
            await session.blobs.jobEnded()
            problem = HeadUnitConnection.words(error)
        }
    }

    func cancelJob() async {
        guard let session, let job, !job.ended else { return }
        await session.blobs.cancel(peer: session.peer)
        do {
            try await session.client.jobCancel(planId: job.planId)
        } catch let error as RemoteError where error.code == "too-late" {
            problem = "It is too late to stop: the head unit is already installing."
        } catch {
            problem = HeadUnitConnection.words(error)
        }
    }

    func dismissJob() {
        if job?.ended == true { job = nil }
    }

    /// On a fresh link: asks the agent what job it has, catches up on the events missed, and resumes a paused job this
    /// phone still holds the packages for.
    private func follow(_ session: AgentSession) async {
        rejoin?.cancel()
        rejoin = nil
        rejoining = false
        do {
            let known = job
            var status = try await session.client.jobStatus(planId: known?.planId, after: known?.seq)
            guard var now = status.job else {
                if known?.ended == false { job = nil }
                return
            }
            // A job this app did not start, or one from before it was last closed: shown all the same.
            if known == nil && now.ended { return }
            if jobTitle.isEmpty { jobTitle = "Job on the head unit" }
            job = now
            while true {
                for event in status.events { await apply(event, on: session) }
                guard status.more, let seq = status.events.last?.seq else { break }
                status = try await session.client.jobStatus(planId: now.planId, after: seq)
            }
            now = job ?? now
            if now.state == "paused" {
                if !jobBlobs.isEmpty {
                    await session.blobs.offer(jobBlobs)
                    await session.blobs.jobStarted()
                    job = try await session.client.jobStart(planId: now.planId)
                    note("Resumed the job after the link came back")
                } else {
                    note("The head unit has a paused job that this phone no longer holds the packages for")
                }
            }
            if jobRunning { holdBackgroundTime() }
        } catch {
            note("Couldn't read the job's state: \(HeadUnitConnection.words(error))")
        }
    }

    private func apply(_ event: AgentEvent, on session: AgentSession) async {
        // One that this app has already seen, sent again after a new link.
        if let seq = event.seq, let known = job?.seq, seq <= known, event.name != "job.log" { return }
        switch event.name {
        case "job.progress":
            guard let now = AgentClient.job(event.params) else { return }
            if job == nil || job?.planId == now.planId || job?.ended == true { job = now }
            if now.state == "restarting" {
                // The agent is about to restart the HMI or itself: this side lets go of the link and comes back.
                note("The head unit is restarting to finish the job")
                await session.close("The head unit is restarting")
            }
        case "job.log":
            let text = (event.params["text"]?.string ?? "").trimmingCharacters(in: .newlines)
            if !text.isEmpty {
                jobLines.append("[\(event.params["source"]?.string ?? "agent")] \(text)")
                if jobLines.count > 2000 { jobLines.removeFirst(jobLines.count - 2000) }
            }
        case "job.done":
            guard var now = job, event.params["planId"]?.string == nil || event.params["planId"]?.string == now.planId else { return }
            now.state = event.params["state"]?.string ?? "failed"
            now.results = AgentClient.stepResults(event.params["steps"])
            now.restart = event.params["restart"]?.string ?? "none"
            if let seq = event.seq { now.seq = seq }
            job = now
            jobBlobs = [:]
            await session.blobs.jobEnded()
            releaseBackgroundTime()
            await refresh()
        default: break
        }
    }

    /// The link went. With a job running, keeps trying to get it back: the agent pauses a fetch and waits, and an
    /// install goes on by itself and its outcome is read on return.
    private func linkEnded() {
        guard jobRunning, rejoin == nil else { return }
        rejoining = true
        rejoin = Task { [weak self] in
            for _ in 0..<60 {
                try? await Task.sleep(for: .seconds(3))
                guard let self, !Task.isCancelled, self.jobRunning else { return }
                if self.isUp { return }
                await self.connect()
                if self.phase == .ready { return }
            }
            self?.rejoining = false
        }
    }

    /// Asks iOS for the short time it grants an app that has just left the screen, so that a fetch in progress can
    /// finish. iOS gives about half a minute, and no more: see README, Background behavior.
    private func holdBackgroundTime() {
        guard background == .invalid else { return }
        background = UIApplication.shared.beginBackgroundTask(withName: "NBTApps job") { [weak self] in
            Task { @MainActor in self?.releaseBackgroundTime() }
        }
    }

    private func releaseBackgroundTime() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }

    /// The app is on screen again: a link that iOS let die while it was away is made again, and the job caught up on.
    func cameToFront() async {
        if jobRunning && !isUp && phase != .connecting { await connect() }
    }

    private func note(_ line: String) {
        log.append(line)
        if log.count > 200 { log.removeFirst(log.count - 200) }
    }

    static func words(_ error: Error) -> String {
        switch error {
        case let error as RemoteError: return "The head unit refused: \(error.message.isEmpty ? error.code : error.message) (\(error.code))"
        case let error as LinkClosedError: return error.reason
        case let error as ProtocolError: return error.message
        case let error as ChannelClosedError: return error.end.text
        default: return error.localizedDescription
        }
    }
}
