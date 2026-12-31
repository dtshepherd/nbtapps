// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
import SwiftUI

/// The first screen: the head units saved on this phone, and the way to the accessories a car offers.
struct HeadUnitsView: View {
    @Environment(AppModel.self) private var model
    @State private var adding = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(model.headUnits) { headUnit in
                        NavigationLink(value: headUnit) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(headUnit.name)
                                Text(verbatim: "\(headUnit.host):\(headUnit.port)" + (headUnit.agentVersion.map { " · agent \($0)" } ?? ""))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete { offsets in
                        for headUnit in offsets.map({ model.headUnits[$0] }) { model.remove(headUnit) }
                    }
                } header: {
                    Text("Head units")
                } footer: {
                    Text("A head unit is reached at a network address here. That is the agent's test bench today: the agent on a car takes links over Bluetooth serial only, which iOS gives an app no way to open.")
                }
                Section {
                    NavigationLink("Car accessories") { AccessoriesView() }
                } footer: {
                    Text("What a car connected over Bluetooth or USB offers this app as an accessory. Experimental.")
                }
            }
            .overlay {
                if model.headUnits.isEmpty {
                    ContentUnavailableView("No head units", systemImage: "car", description: Text("Add the agent's address to connect to it."))
                        .allowsHitTesting(false)
                }
            }
            .navigationTitle("NBTApps")
            .navigationDestination(for: SavedHeadUnit.self) { headUnit in
                HeadUnitView(connection: model.connection(to: headUnit))
            }
            .toolbar {
                Button("Add", systemImage: "plus") { adding = true }
            }
            .sheet(isPresented: $adding) { AddHeadUnitView() }
        }
    }
}

private struct AddHeadUnitView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = "Test bench"
    @State private var host = "127.0.0.1"
    @State private var port = "7144"

    private var portNumber: Int? { Int(port).flatMap { (1...65_535).contains($0) ? $0 : nil } }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $name)
                TextField("Address", text: $host)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                TextField("Port", text: $port)
                    .keyboardType(.numberPad)
            }
            .navigationTitle("Add a head unit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        model.add(name: name.isEmpty ? host : name, host: host, port: portNumber ?? 0)
                        dismiss()
                    }
                    .disabled(host.isEmpty || portNumber == nil)
                }
            }
        }
    }
}
