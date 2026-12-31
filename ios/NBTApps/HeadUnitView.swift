// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
import NBTLink
import SwiftUI

/// One head unit: its link, the pairing code when the agent wants one, and what the agent then tells.
struct HeadUnitView: View {
    @Bindable var connection: HeadUnitConnection
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var code = ""
    @FocusState private var codeFocused: Bool

    var body: some View {
        List {
            Section("Link") {
                LabeledContent("State", value: stateText)
                if let problem = connection.problem {
                    Text(problem).foregroundStyle(.red)
                }
                if connection.isUp {
                    Button("Disconnect", role: .destructive) { Task { await connection.disconnect() } }
                } else {
                    Button("Connect") { Task { await connection.connect() } }
                        .disabled(connection.phase == .connecting)
                }
            }

            if connection.phase == .needsPairing {
                Section {
                    TextField("Code", text: $code)
                        .keyboardType(.numberPad)
                        .font(.title2.monospacedDigit())
                        .focused($codeFocused)
                        .onChange(of: code) { _, typed in
                            code = String(typed.filter(\.isASCII).filter(\.isNumber).prefix(ProtocolConstants.pairingCodeDigits))
                        }
                    Button("Pair") {
                        let typed = code
                        code = ""
                        Task { await connection.pair(code: typed) }
                    }
                    .disabled(code.count != ProtocolConstants.pairingCodeDigits)
                } header: {
                    Text("Pair this phone")
                } footer: {
                    Text("On the head unit, open NBTApp and choose Pair a phone. Type the six digits it shows within two minutes.")
                }
                .onAppear { codeFocused = true }
            }

            if connection.phase == .ready {
                if let hello = connection.hello {
                    Section("Agent") {
                        LabeledContent("Version", value: hello.agentVersion)
                        LabeledContent("Head unit", value: String(hello.headUnitId.prefix(8)))
                        LabeledContent("Frame size", value: "\(hello.maxFrame)")
                        LabeledContent("Restart needed", value: connection.info?["restartNeeded"]?.string ?? "–")
                        DisclosureGroup("Capabilities") {
                            ForEach(hello.capabilities, id: \.self) { Text($0).font(.callout.monospaced()) }
                        }
                        if let info = connection.info {
                            DisclosureGroup("info.get") {
                                Text(JSON.pretty(.object(info))).font(.caption.monospaced()).textSelection(.enabled)
                            }
                        }
                    }
                }
                if let job = connection.job {
                    JobSection(connection: connection, job: job)
                }
                Section {
                    NavigationLink("Catalogue") { CatalogueView(connection: connection, library: model.library) }
                    NavigationLink("Head unit tools") { HeadUnitToolsView(connection: connection) }
                }
                Section("Installed") {
                    if connection.packages.isEmpty {
                        Text("Nothing is installed").foregroundStyle(.secondary)
                    }
                    ForEach(connection.packages) { package in
                        NavigationLink {
                            PackageView(connection: connection, package: package)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(package.name)
                                Text(verbatim: "\(package.id) \(package.version)").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Section {
                    NavigationLink("Send a request") { RequestView(connection: connection) }
                }
            }

            if !connection.log.isEmpty {
                Section("Log") {
                    ForEach(Array(connection.log.suffix(20).enumerated()), id: \.offset) { _, line in
                        Text(line).font(.caption.monospaced())
                    }
                }
            }
        }
        .navigationTitle(connection.title)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await connection.refresh() }
        .sheet(item: $connection.pending) { pending in PlanSheet(connection: connection, pending: pending) }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await connection.cameToFront() } }
        }
        .task { await connection.connect() }
    }

    private var stateText: String {
        switch connection.phase {
        case .idle: return "Not connected"
        case .connecting: return "Connecting…"
        case .needsPairing: return "Connected, not paired"
        case .ready: return "Connected"
        case .ended(let reason): return reason
        }
    }
}

/// Any request the agent takes, typed by hand: for trying the agent out while this port is young.
struct RequestView: View {
    let connection: HeadUnitConnection
    @State private var method = "info.get"
    @State private var params = "{}"
    @State private var answer = ""
    @State private var busy = false

    var body: some View {
        Form {
            Section("Request") {
                TextField("Method", text: $method)
                TextField("Params", text: $params, axis: .vertical)
                Button("Send") {
                    busy = true
                    Task {
                        answer = await connection.request(method: method, params: params)
                        busy = false
                    }
                }
                .disabled(method.isEmpty || busy)
            }
            .font(.callout.monospaced())
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            if !answer.isEmpty {
                Section("Answer") {
                    Text(answer).font(.caption.monospaced()).textSelection(.enabled)
                }
            }
        }
        .navigationTitle("Send a request")
        .navigationBarTitleDisplayMode(.inline)
    }
}
