// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
import Foundation
import NBTLink
import Observation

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
                self?.note("\(event.name) \(String(decoding: JSON.encode(event.params), as: UTF8.self))")
            }
        }
        Task { [weak self] in
            let reason = await session.ended()
            guard let self, self.session === session else { return }
            self.session = nil
            self.phase = .ended(reason)
            self.note(reason)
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
