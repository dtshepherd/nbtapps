// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
import NBTLink
import SwiftUI

/// An installed package, and the way into its channels. The agent does not list a package's channels to a phone, so
/// the channel is named by hand, as its manifest names it.
struct PackageView: View {
    let connection: HeadUnitConnection
    let package: InstalledPackage
    @Environment(\.dismiss) private var dismiss
    @State private var confirmRemove = false
    @State private var channelName = ""
    @State private var open: AgentChannel?
    @State private var switchState: ChannelSwitch?
    @State private var problem: String?
    @State private var busy = false

    private func remove(deleteData: Bool) {
        Task {
            await connection.prepareRemove(package, deleteData: deleteData)
            // The plan is shown, and the job then runs, on the head unit's own screen.
            dismiss()
        }
    }

    var body: some View {
        Form {
            Section("Package") {
                LabeledContent("Id", value: package.id)
                LabeledContent("Version", value: package.version)
                if !package.flags.isEmpty { LabeledContent("Flags", value: package.flags.joined(separator: ", ")) }
            }
            Section {
                if package.hasSettings {
                    NavigationLink("Settings") { SettingsView(connection: connection, packageId: package.id, title: package.name) }
                }
                NavigationLink("Logs") {
                    LogsView(connection: connection, packageId: package.id, packageName: package.name, packageVersion: package.version)
                }
                if package.id != agentPackageId {
                    Button("Remove", role: .destructive) { confirmRemove = true }.disabled(connection.jobRunning)
                }
            }
            .confirmationDialog("Remove \(package.name)?", isPresented: $confirmRemove, titleVisibility: .visible) {
                Button("Remove and delete its data", role: .destructive) { remove(deleteData: true) }
                Button("Remove, keep its data") { remove(deleteData: false) }
            }
            Section {
                TextField("Channel name", text: $channelName)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.body.monospaced())
                Button("Open channel") { run { open = try await connection.openChannel(package: package.id, channel: channelName) } }
                Button("Read its switch") { run { switchState = try await connection.channelSwitch(package: package.id, channel: channelName, on: nil) } }
                if let switchState {
                    if switchState.switched {
                        Toggle("On", isOn: Binding(
                            get: { switchState.on },
                            set: { on in run { self.switchState = try await connection.channelSwitch(package: package.id, channel: channelName, on: on) } }
                        ))
                    } else {
                        Text("This channel has no switch").foregroundStyle(.secondary)
                    }
                    LabeledContent("Open now", value: "\(switchState.open)")
                }
                if let problem { Text(problem).foregroundStyle(.red) }
            } header: {
                Text("Channel")
            } footer: {
                Text("A channel carries messages between this app and the package's program on the head unit.")
            }
            .disabled(busy)
        }
        .navigationTitle(package.name)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $open) { channel in
            ChannelView(channel: channel)
        }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        guard !channelName.isEmpty else { return }
        busy = true
        problem = nil
        Task {
            do { try await work() } catch { problem = HeadUnitConnection.words(error) }
            busy = false
        }
    }
}

extension AgentChannel: @retroactive Hashable {
    public static func == (a: AgentChannel, b: AgentChannel) -> Bool { a === b }
    public nonisolated func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

/// An open channel as a console: what comes is shown, and what is typed is sent, one message at a time.
struct ChannelView: View {
    let channel: AgentChannel
    @State private var lines: [Line] = []
    @State private var draft = ""
    @State private var asHex = false
    @State private var ended: String?

    struct Line: Identifiable {
        let id = UUID()
        let sent: Bool
        let bytes: Data

        var text: String {
            if let text = String(data: bytes, encoding: .utf8), !text.unicodeScalars.contains(where: { $0.value < 0x20 && $0 != "\n" && $0 != "\t" }) {
                return text
            }
            return Hex.encode(bytes)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                List {
                    ForEach(lines) { line in
                        HStack(alignment: .firstTextBaseline) {
                            Image(systemName: line.sent ? "arrow.up" : "arrow.down")
                                .foregroundStyle(line.sent ? Color.accentColor : Color.green)
                                .accessibilityLabel(line.sent ? "Sent" : "Received")
                            Text(line.text).font(.callout.monospaced()).textSelection(.enabled)
                            Spacer()
                            Text("\(line.bytes.count) B").font(.caption2).foregroundStyle(.secondary)
                        }
                        .id(line.id)
                    }
                    if let ended {
                        Text(ended).foregroundStyle(.secondary)
                    }
                }
                .listStyle(.plain)
                .onChange(of: lines.count) {
                    if let last = lines.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            Divider()
            HStack {
                TextField(asHex ? "Bytes, as hex" : "Message", text: $draft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.body.monospaced())
                    .onSubmit(send)
                Toggle("Hex", isOn: $asHex).toggleStyle(.button)
                Button("Send", systemImage: "paperplane.fill", action: send)
                    .labelStyle(.iconOnly)
                    .disabled(message == nil || ended != nil)
            }
            .padding()
        }
        .navigationTitle("\(channel.channel)")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            while let bytes = await channel.receive() {
                lines.append(Line(sent: false, bytes: bytes))
            }
            if case .closed(let end) = await channel.state { ended = end.text }
        }
        .onDisappear { Task { await channel.close() } }
    }

    /// What the draft stands for, if it is something that can be sent: 1 to 4,096 bytes.
    private var message: Data? {
        let bytes = asHex ? Hex.decode(draft.filter { !$0.isWhitespace }) : Data(draft.utf8)
        guard let bytes, (1...ProtocolConstants.channelMaxMessage).contains(bytes.count) else { return nil }
        return bytes
    }

    private func send() {
        guard let bytes = message, ended == nil else { return }
        draft = ""
        lines.append(Line(sent: true, bytes: bytes))
        Task {
            do { try await channel.send(bytes) } catch { ended = HeadUnitConnection.words(error) }
        }
    }
}
