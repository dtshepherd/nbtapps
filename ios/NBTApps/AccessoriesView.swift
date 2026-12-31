// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
import ExternalAccessory
import NBTLink
import SwiftUI

/// What a car offers this app as an accessory, under the External Accessory framework: the one stream of bytes over
/// classic Bluetooth that iOS gives an app. A head unit shows here only if its iAP2 identification names a protocol
/// that this app's Info.plist lists (`UISupportedExternalAccessoryProtocols`). The agent takes no such session today,
/// so a link opened here reaches the head unit's own software: it is for finding out what a car offers.
struct AccessoriesView: View {
    @Environment(AppModel.self) private var model
    @State private var accessories: [EAAccessory] = []
    @State private var opened: HeadUnitConnection?
    @State private var asking: (EAAccessory, String)?

    private static let listed = Bundle.main.object(forInfoDictionaryKey: "UISupportedExternalAccessoryProtocols") as? [String] ?? []

    var body: some View {
        List {
            Section {
                if accessories.isEmpty {
                    Text("No accessory is connected that speaks a protocol this app lists.").foregroundStyle(.secondary)
                }
                ForEach(accessories, id: \.connectionID) { accessory in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(accessory.name).font(.headline)
                        Text(verbatim: "\(accessory.manufacturer) \(accessory.modelNumber), firmware \(accessory.firmwareRevision)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach(accessory.protocolStrings, id: \.self) { name in
                            HStack {
                                Text(name).font(.callout.monospaced())
                                Spacer()
                                if AccessoriesView.listed.contains(name) {
                                    Button("Open link") { asking = (accessory, name) }
                                        .buttonStyle(.bordered)
                                }
                            }
                        }
                    }
                }
            } header: {
                Text("Connected accessories")
            } footer: {
                Text("This app lists: \(AccessoriesView.listed.joined(separator: ", ")). The two that are not org.nbtapp.link are guesses at what a BMW or MINI head unit names; a car that names others shows nothing here.")
            }
            Section {
                Button("Pair a Bluetooth accessory…") {
                    EAAccessoryManager.shared().showBluetoothAccessoryPicker(withNameFilter: nil) { _ in refresh() }
                }
            } footer: {
                Text("iOS shows only accessories made for iPhone that are not yet paired with it.")
            }
        }
        .navigationTitle("Car accessories")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $opened) { connection in
            HeadUnitView(connection: connection)
        }
        .confirmationDialog(
            "Open a link?", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), titleVisibility: .visible
        ) {
            Button("Open link") {
                guard let (accessory, name) = asking else { return }
                let connection = HeadUnitConnection(title: accessory.name, model: model) {
                    try await MainActor.run { try AccessoryLink(accessory: accessory, protocolString: name) }
                }
                opened = connection
            }
        } message: {
            Text("The app will send the agent's greeting into this session. Unless the head unit's agent takes sessions of this protocol, something else there reads it.")
        }
        .onAppear {
            EAAccessoryManager.shared().registerForLocalNotifications()
            refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: .EAAccessoryDidConnect)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .EAAccessoryDidDisconnect)) { _ in refresh() }
    }

    private func refresh() {
        accessories = EAAccessoryManager.shared().connectedAccessories
    }
}

extension HeadUnitConnection: Hashable {
    nonisolated static func == (a: HeadUnitConnection, b: HeadUnitConnection) -> Bool { a === b }
    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}
