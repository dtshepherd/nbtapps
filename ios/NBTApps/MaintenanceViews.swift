// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
import NBTLink
import SwiftUI

/// The agent's health checks, and the fixes it offers.
struct ChecksView: View {
    let connection: HeadUnitConnection
    @State private var checks: [AgentCheck]?
    @State private var problem: String?
    @State private var busy = false

    var body: some View {
        List {
            if let problem { Text(problem).foregroundStyle(.red) }
            if checks == nil && problem == nil { ProgressView("Checking") }
            ForEach(checks ?? []) { check in
                Section(check.title) {
                    Label(check.state == "ok" ? "Nothing found" : check.state == "found" ? "\(check.count) found" : (check.why ?? "Couldn't be checked"),
                          systemImage: check.state == "ok" ? "checkmark.circle" : "exclamationmark.triangle")
                        .foregroundStyle(check.state == "ok" ? .green : .orange)
                    if !check.detail.isEmpty { Text(check.detail).font(.caption).foregroundStyle(.secondary) }
                    ForEach(check.found, id: \.self) { Text($0).font(.caption.monospaced()) }
                    if check.more { Text("And more").font(.caption).foregroundStyle(.secondary) }
                    if let fix = check.fix {
                        Button(fix.label) { Task { await apply(check, fix) } }.disabled(busy)
                        if !fix.detail.isEmpty { Text(fix.detail).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
        }
        .navigationTitle("Checks")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await run() }
        .task { await run() }
    }

    private func run() async {
        guard let client = connection.client else { problem = "Not connected"; return }
        do {
            checks = try await client.checksRun()
            problem = nil
        } catch let error as RemoteError where error.code == "unsupported" {
            problem = "This agent has no checks. Update the agent."
        } catch {
            problem = HeadUnitConnection.words(error)
        }
    }

    private func apply(_ check: AgentCheck, _ fix: CheckFix) async {
        guard let client = connection.client else { return }
        busy = true
        defer { busy = false }
        do {
            let result = try await client.checksFix(id: check.id, token: fix.token)
            problem = result.left.isEmpty ? nil : "Left as they were: \(result.left.joined(separator: ", "))"
            if result.restart != "none" { problem = (problem.map { $0 + "\n" } ?? "") + "Restart the head unit to finish." }
        } catch let error as RemoteError where error.code == "stale" {
            problem = "What the check found has changed. It was run again."
        } catch {
            problem = HeadUnitConnection.words(error)
        }
        await run()
    }
}

/// A package's settings, as the agent reads them out of the package's settings file.
struct SettingsView: View {
    let connection: HeadUnitConnection
    let packageId: String
    let title: String
    @State private var settings: [SettingState]?
    @State private var problem: String?
    @State private var refusals = [String: String]()
    @State private var showAdvanced = false

    var body: some View {
        Form {
            if let problem { Text(problem).foregroundStyle(.red) }
            if settings == nil && problem == nil { ProgressView() }
            ForEach((settings ?? []).filter { showAdvanced || !$0.option.advanced }) { setting in
                Section {
                    SettingRow(setting: setting) { value in await change(setting, value) }
                    if let refusal = refusals[setting.option.key] { Text(refusal).font(.caption).foregroundStyle(.red) }
                    if setting.state == "by-hand" {
                        Text("Set by hand to \(setting.raw ?? "something this option doesn't take").").font(.caption).foregroundStyle(.orange)
                    }
                    if setting.state != "unset" {
                        Button("Back to the default") { Task { await change(setting, nil) } }.font(.callout)
                    }
                } footer: {
                    Text([setting.option.description, appliesText(setting.option.applies)].compactMap { $0 }.joined(separator: " "))
                }
            }
            if (settings ?? []).contains(where: \.option.advanced) {
                Toggle("Show advanced settings", isOn: $showAdvanced)
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func appliesText(_ applies: SettingApplies) -> String? {
        switch applies {
        case .now: return nil
        case .appStart: return "Takes effect when the app next starts."
        case .hmiRestart: return "Takes effect when the screen restarts."
        case .reboot: return "Takes effect when the head unit restarts."
        case .unknown: return "Ask the package's author when it takes effect."
        }
    }

    private func load() async {
        guard let client = connection.client else { problem = "Not connected"; return }
        do {
            settings = try await client.settingsGet(package: packageId)
            problem = nil
        } catch {
            problem = HeadUnitConnection.words(error)
        }
    }

    private func change(_ setting: SettingState, _ value: SettingValue?) async {
        guard let client = connection.client else { return }
        refusals[setting.option.key] = nil
        do {
            if let value {
                try await client.settingsSet(package: packageId, set: [(setting.option.key, value)])
            } else {
                try await client.settingsSet(package: packageId, reset: [setting.option.key])
            }
        } catch let error as RemoteError where error.code == "invalid" {
            for refusal in AgentClient.settingRefusals(error) { refusals[refusal.key] = refusal.reason }
            if refusals.isEmpty { problem = HeadUnitConnection.words(error) }
        } catch {
            problem = HeadUnitConnection.words(error)
        }
        await load()
    }
}

private struct SettingRow: View {
    let setting: SettingState
    let change: (SettingValue) async -> Void
    @State private var text = ""
    @State private var number = 0.0

    var body: some View {
        let option = setting.option
        let shown = setting.value ?? option.defaultValue
        switch option.type {
        case .bool:
            Toggle(option.label, isOn: Binding(
                get: { if case .bool(let on)? = shown { return on } else { return false } },
                set: { on in Task { await change(.bool(on)) } }))
        case .int:
            let now: Int64 = { if case .number(let n)? = shown { return n } else { return option.min } }()
            Stepper(value: Binding(get: { now }, set: { n in Task { await change(.number(n)) } }), in: option.min...max(option.min, option.max)) {
                LabeledContent(option.label, value: setting.value == nil && option.defaultValue == nil ? (option.unset ?? "Not set") : "\(now)\(option.unit.map { " \($0)" } ?? "")")
            }
        case .select:
            Picker(option.label, selection: Binding(
                get: { if case .text(let value)? = shown { return value } else { return "" } },
                set: { value in if !value.isEmpty { Task { await change(.text(value)) } } })) {
                if shown == nil { Text(option.unset ?? "Not set").tag("") }
                ForEach(option.values, id: \.value) { Text($0.label).tag($0.value) }
            }
        case .text:
            let now: String = { if case .text(let value)? = shown { return value } else { return "" } }()
            LabeledContent(option.label) {
                TextField(option.unset ?? "Not set", text: $text)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onAppear { text = now }
                    .onSubmit {
                        if ManifestParser.isSettingText(text, maxLength: option.maxLength, anyCharacters: option.anyCharacters, unknownCharacters: option.unknownCharacters) {
                            Task { await change(.text(text)) }
                        } else {
                            text = now
                        }
                    }
            }
        case .unknown:
            LabeledContent(option.label, value: "Needs a newer app")
        }
    }
}

/// A package's log files on the head unit, pulled into one ZIP to keep or send.
struct LogsView: View {
    let connection: HeadUnitConnection
    let packageId: String
    let packageName: String
    let packageVersion: String?
    @State private var files: [AgentFile]?
    @State private var listingCut = false
    @State private var problem: String?
    @State private var progress: Double?
    @State private var zip: URL?
    @State private var left = [PulledFile]()

    var body: some View {
        List {
            if let problem { Text(problem).foregroundStyle(.red) }
            if files == nil && problem == nil { ProgressView() }
            if let files {
                Section(files.isEmpty ? "No log files" : "On the head unit") {
                    ForEach(files) { file in
                        LabeledContent(file.path, value: ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file)).font(.callout)
                    }
                    if listingCut { Text("There are more, older ones.").font(.caption).foregroundStyle(.secondary) }
                }
                if !files.isEmpty {
                    Section {
                        if let progress {
                            ProgressView("Pulling", value: progress)
                        } else {
                            Button("Pull all") { Task { await pull(files, tail: nil) } }
                            Button("Pull the last 256 KB of each") { Task { await pull(files, tail: 256 * 1024) } }
                        }
                        if let zip { ShareLink("Share the ZIP", item: zip) }
                        ForEach(left, id: \.file.path) { Text("\($0.file.path): \($0.failure ?? "")").font(.caption).foregroundStyle(.orange) }
                    } footer: {
                        Text("Logs can hold details of the car and of what was done on the head unit. Read them before sharing.")
                    }
                }
            }
        }
        .navigationTitle("Logs")
        .navigationBarTitleDisplayMode(.inline)
        .task { await list() }
    }

    private func list() async {
        guard let client = connection.client else { problem = "Not connected"; return }
        do {
            let listing = try await client.filesList(package: packageId)
            files = listing.files
            listingCut = listing.more
        } catch let error as RemoteError where error.code == "busy" {
            problem = "The head unit is busy with a job. Try when it is done."
        } catch {
            problem = HeadUnitConnection.words(error)
        }
    }

    private func pull(_ files: [AgentFile], tail: Int64?) async {
        guard let client = connection.client, let hello = connection.hello else { return }
        progress = 0
        problem = nil
        zip = nil
        defer { progress = nil }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("\(packageId)-logs.zip")
        do {
            let (stream, into) = AsyncStream.makeStream(of: Double.self)
            let watcher = Task { for await value in stream { progress = value } }
            let pulled = try await LogPull(client: client).run(
                package: packageId, files: files, tailBytes: tail, listingCut: listingCut,
                about: .init(packageName: packageName, packageVersion: packageVersion, headUnitName: connection.title, agentVersion: hello.agentVersion),
                zip: out) { _, bytes, total in into.yield(total > 0 ? Double(bytes) / Double(total) : 0) }
            into.finish()
            await watcher.value
            left = pulled.filter { $0.entry == nil }
            zip = out
        } catch {
            problem = HeadUnitConnection.words(error)
        }
    }
}

/// The head unit as a whole: starting the agent with the car, restarting, and resetting Bluetooth serial.
struct HeadUnitToolsView: View {
    let connection: HeadUnitConnection
    @State private var autostart: AutostartState?
    @State private var message: String?
    @State private var confirmRestart: String?

    var body: some View {
        List {
            if let message { Text(message).foregroundStyle(.secondary) }
            Section {
                if let autostart {
                    Toggle("Start the agent with the car", isOn: Binding(get: { autostart.on }, set: { on in Task { await setAutostart(on) } }))
                        .disabled(!autostart.available)
                    if !autostart.available {
                        Text(autostart.needsId.map { "Needs \($0) \(autostart.needsVersion ?? "")." } ?? (autostart.reason == "no-launcher" ? "The NBTApp iDrive plugin, which starts the agent, isn't installed."
                                : autostart.reason.map { "Not available on this head unit (\($0))." } ?? "Not available on this head unit."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text("Autostart isn't offered by this agent").foregroundStyle(.secondary)
                }
            } header: {
                Text("Autostart")
            }
            Section("Restart") {
                Button("Restart the screen (HMI)") { confirmRestart = "hmi-restart" }
                Button("Restart the head unit") { confirmRestart = "required" }
            }
            Section {
                NavigationLink("Checks") { ChecksView(connection: connection) }
                NavigationLink("Agent settings") { SettingsView(connection: connection, packageId: agentPackageId, title: "Agent settings") }
                NavigationLink("Agent logs") {
                    LogsView(connection: connection, packageId: agentPackageId, packageName: "NBTApp agent", packageVersion: connection.agentVersion)
                }
            }
            if connection.hello?.has(ProtocolConstants.capabilitySerialReset) == true {
                Section {
                    Button("Reset Bluetooth serial") {
                        Task {
                            do { message = "Bluetooth serial reset: \(try await connection.client?.serialReset() ?? "")" } catch { message = HeadUnitConnection.words(error) }
                        }
                    }
                } footer: {
                    Text("For an Android phone that can no longer connect over Bluetooth.")
                }
            }
        }
        .navigationTitle("Head unit")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Do this while parked. The screen goes dark for a while.", isPresented: Binding(get: { confirmRestart != nil }, set: { if !$0 { confirmRestart = nil } }), titleVisibility: .visible) {
            Button("Restart", role: .destructive) {
                let kind = confirmRestart ?? "hmi-restart"
                Task {
                    do { try await connection.client?.systemRestart(kind: kind) } catch { message = HeadUnitConnection.words(error) }
                }
            }
        }
        .task {
            if connection.hello?.has(ProtocolConstants.capabilityAutostart) == true { autostart = try? await connection.client?.autostartState() }
        }
    }

    private func setAutostart(_ on: Bool) async {
        do {
            autostart = try await connection.client?.autostartSet(on: on)
        } catch {
            message = HeadUnitConnection.words(error)
        }
    }
}
