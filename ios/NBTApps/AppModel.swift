// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
import Foundation
import NBTLink
import Observation
import UIKit

/// A head unit the user has saved: where its agent is reached, and what its last `hello` said.
struct SavedHeadUnit: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var host: String
    var port: Int
    /// The id the agent gave in `hello`, under which this phone's pairing key for it is kept. Nil until greeted.
    var headUnitId: String?
    var agentVersion: String?
}

/// What the whole app holds: the saved head units, what this phone says of itself, its pairing keys, and the
/// connections that are open.
@MainActor
@Observable
final class AppModel {
    private(set) var headUnits: [SavedHeadUnit] = []
    let keys: PairingKeys = KeychainPairingKeys()
    /// The catalogue and the packages this phone has downloaded.
    let library = Library()

    /// 32 hex characters, made from 16 random bytes the first time the app runs and kept from then on: how a head unit
    /// recognises this phone across links.
    let phoneId: String
    let phoneName: String

    @ObservationIgnored private var connections = [UUID: HeadUnitConnection]()
    @ObservationIgnored private let defaults = UserDefaults.standard
    private static let headUnitsKey = "headUnits"
    private static let phoneIdKey = "phoneId"

    init() {
        if let stored = defaults.string(forKey: AppModel.phoneIdKey), AgentClient.isId(stored) {
            phoneId = stored
        } else {
            phoneId = Hex.encode((0..<16).map { _ in UInt8.random(in: 0...255) })
            defaults.set(phoneId, forKey: AppModel.phoneIdKey)
        }
        phoneName = UIDevice.current.name
        if let data = defaults.data(forKey: AppModel.headUnitsKey), let saved = try? JSONDecoder().decode([SavedHeadUnit].self, from: data) {
            headUnits = saved
        }
    }

    func add(name: String, host: String, port: Int) {
        headUnits.append(SavedHeadUnit(name: name, host: host, port: port))
        save()
    }

    /// Removes the saved head unit, and with it the key its agent issued this phone, unless another saved entry is the
    /// same head unit.
    func remove(_ headUnit: SavedHeadUnit) {
        if let open = connections.removeValue(forKey: headUnit.id) { Task { await open.disconnect() } }
        headUnits.removeAll { $0.id == headUnit.id }
        if let agentId = headUnit.headUnitId, !headUnits.contains(where: { $0.headUnitId == agentId }) {
            try? keys.remove(agentId)
        }
        save()
    }

    /// The one connection to `headUnit`, made the first time it is asked for.
    func connection(to headUnit: SavedHeadUnit) -> HeadUnitConnection {
        if let open = connections[headUnit.id] { return open }
        let (host, port) = (headUnit.host, UInt16(clamping: headUnit.port))
        let made = HeadUnitConnection(title: headUnit.name, model: self) { try await TCPLink.connect(host: host, port: port) }
        made.onHello = { [weak self] hello in self?.greeted(headUnit.id, hello) }
        connections[headUnit.id] = made
        return made
    }

    private func greeted(_ id: UUID, _ hello: Hello) {
        guard let index = headUnits.firstIndex(where: { $0.id == id }) else { return }
        headUnits[index].headUnitId = hello.headUnitId
        headUnits[index].agentVersion = hello.agentVersion
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(headUnits) { defaults.set(data, forKey: AppModel.headUnitsKey) }
    }
}
