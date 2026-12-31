// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
import NBTLink
import SwiftUI

/// The catalogue, as it stands for one head unit: what can be installed on it, and what is.
struct CatalogueView: View {
    @Bindable var connection: HeadUnitConnection
    let library: Library
    @State private var search = ""

    private var packages: [CataloguePackage] {
        let all = library.index?.packages ?? []
        guard !search.isEmpty else { return all }
        return all.filter { $0.name.localizedCaseInsensitiveContains(search) || $0.summary.localizedCaseInsensitiveContains(search) || $0.id.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        List {
            if let problem = library.problem {
                Section { Text(problem).foregroundStyle(.red) }
            }
            if library.index == nil && library.loading {
                ProgressView("Fetching the catalogue")
            }
            ForEach(packages) { package in
                NavigationLink {
                    CataloguePackageView(connection: connection, library: library, package: package)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(package.name)
                            if package.community { Text("Community").font(.caption2).padding(.horizontal, 5).background(.quaternary, in: Capsule()) }
                            Spacer()
                            Text(status(package)).font(.caption).foregroundStyle(.secondary)
                        }
                        Text(package.summary).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
            if let index = library.index {
                Section {
                    Text("\(index.source.name), issue \(index.serial). Its signature was checked.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .searchable(text: $search)
        .navigationTitle("Catalogue")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await library.refresh() }
        .task { await library.refreshIfStale() }
    }

    private func status(_ package: CataloguePackage) -> String {
        let installed = connection.packages.first { $0.id == package.id }
        guard let best = Resolver.best(package, agentVersion: connection.agentVersion) else {
            return installed.map { "Installed \($0.version)" } ?? (package.prereleaseOnly ? "Pre-release only" : "Not for this agent")
        }
        guard let installed else { return best.version }
        if let have = SemVer(installed.version), let offered = SemVer(best.version), offered > have { return "Update to \(best.version)" }
        return "Installed"
    }
}

/// One package of the catalogue: what it is, what it does to the head unit, and the button that installs it.
struct CataloguePackageView: View {
    @Bindable var connection: HeadUnitConnection
    let library: Library
    let package: CataloguePackage
    @State private var details: PackageDetails?
    @State private var prerelease = false

    private var installed: InstalledPackage? { connection.packages.first { $0.id == package.id } }
    private var best: PackageVersion? { Resolver.best(package, agentVersion: connection.agentVersion, prerelease: prerelease) }

    var body: some View {
        List {
            Section {
                Text(package.summary)
                LabeledContent("Author", value: package.author)
                if package.community {
                    Text("From an outside developer. The catalogue reviewed and countersigned it.").font(.caption).foregroundStyle(.secondary)
                }
                if let installed { LabeledContent("Installed", value: installed.version) }
            }
            if let best {
                Section("Version \(best.version)") {
                    LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: best.size, countStyle: .file))
                    if let range = best.agentRange { LabeledContent("Needs agent", value: range) }
                    ForEach(best.depends, id: \.id) { LabeledContent("Needs", value: "\($0.id) \($0.version ?? "")") }
                    ForEach(best.flags, id: \.self) { flag in
                        if let known = RiskFlag(rawValue: flag) {
                            VStack(alignment: .leading) {
                                Label(known.label, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                                Text(known.explanation).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if RiskFlag.anyUnknown(best.flags) { Text(laterFeaturesWarning).font(.caption).foregroundStyle(.orange) }
                    installButton(best)
                }
            } else {
                Section {
                    Text(package.prereleaseOnly && !prerelease ? "Out only as a pre-release so far." : "No version of it runs on this head unit's agent with this app.")
                        .foregroundStyle(.secondary)
                }
            }
            if !package.prereleases.isEmpty {
                Section {
                    Toggle("Offer pre-releases", isOn: $prerelease)
                } footer: {
                    Text("Pre-releases are unfinished and may not work.")
                }
            }
            if let details {
                if !details.description.isEmpty { Section("About") { Text(details.description) } }
                if let homepage = details.homepage, let url = URL(string: homepage) { Section { Link("Homepage", destination: url) } }
                if !details.changelog.isEmpty {
                    Section("Changes") {
                        ForEach(details.changelog.prefix(8), id: \.version) { entry in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.version).font(.subheadline.bold())
                                ForEach(entry.notes, id: \.self) { Text("• \($0)").font(.caption) }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(package.name)
        .navigationBarTitleDisplayMode(.inline)
        .task { details = await library.details(of: package) }
    }

    @ViewBuilder
    private func installButton(_ version: PackageVersion) -> some View {
        let have = installed.flatMap { SemVer($0.version) }
        let offered = SemVer(version.version)
        if let preparing = connection.preparing {
            HStack { ProgressView(); Text(preparing).foregroundStyle(.secondary) }
        } else if let have, let offered, offered <= have {
            Text("This version or a newer one is installed").foregroundStyle(.secondary)
        } else if connection.phase != .ready {
            Text("Connect to the head unit to install").foregroundStyle(.secondary)
        } else {
            Button(installed == nil ? "Install" : "Update") {
                Task { await install(version) }
            }
            .disabled(connection.jobRunning)
        }
        if let problem = connection.problem { Text(problem).foregroundStyle(.red) }
    }

    private func install(_ version: PackageVersion) async {
        guard let index = library.index else { return }
        let resolution = Resolver.resolve(
            index: index, target: .init(package: package, version: version), installed: connection.packages,
            agentVersion: connection.agentVersion, prereleases: prerelease ? [package.id] : [])
        if let missing = resolution.unavailable.first {
            connection.problem = "It needs \(missing.id) \(missing.version ?? ""), which the catalogue doesn't have for this head unit."
            return
        }
        await connection.prepareInstall(title: "\(installed == nil ? "Install" : "Update") \(package.name)", needed: resolution.needed, library: library)
    }
}

/// The agent's plan, put to the user before anything changes on the head unit.
struct PlanSheet: View {
    @Bindable var connection: HeadUnitConnection
    let pending: PendingJob
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("The head unit will") {
                    ForEach(pending.plan.steps) { step in
                        let name = pending.names[step.packageId] ?? step.packageId
                        Text("\(step.action.capitalized) \(name) \(step.version)\(step.oldVersion.map { " (from \($0))" } ?? "")")
                    }
                    if pending.plan.steps.isEmpty { Text("Nothing").foregroundStyle(.secondary) }
                }
                if !pending.plan.problems.isEmpty || !pending.plan.missing.isEmpty {
                    Section("It can't, because") {
                        ForEach(pending.plan.problems, id: \.message) { Text($0.message.isEmpty ? $0.code : $0.message).foregroundStyle(.red) }
                        ForEach(pending.plan.missing, id: \.id) { Text("\($0.requiredBy) needs \($0.id) \($0.version ?? ""), which is not at hand").foregroundStyle(.red) }
                    }
                }
                Section {
                    ForEach(pending.plan.flags, id: \.self) { flag in
                        if let known = RiskFlag(rawValue: flag) {
                            VStack(alignment: .leading) {
                                Label(known.label, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                                Text(known.explanation).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if RiskFlag.anyUnknown(pending.plan.flags) { Text(laterFeaturesWarning).foregroundStyle(.orange) }
                    if pending.plan.fetchBytes > 0 {
                        LabeledContent("To send", value: ByteCountFormatter.string(fromByteCount: pending.plan.fetchBytes, countStyle: .file))
                    }
                    switch pending.plan.restart {
                    case "hmi-restart": Text("The screen and iDrive restart at the end. Do this while parked.")
                    case "required": Text("The head unit restarts at the end. Do this while parked.")
                    default: EmptyView()
                    }
                }
                if pending.plan.planId != nil {
                    Section {
                        Button(pending.title) {
                            // The plan itself, since closing the sheet lets go of the one the connection holds.
                            Task { await connection.start(pending) }
                            dismiss()
                        }
                    } footer: {
                        Text("Keep this app open and the phone unlocked until it is done.")
                    }
                }
            }
            .navigationTitle(pending.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

/// A job as it runs: where it is, what the agent and the package's scripts say, and how it ended.
struct JobSection: View {
    @Bindable var connection: HeadUnitConnection
    let job: JobSnapshot

    var body: some View {
        Section(connection.jobTitle.isEmpty ? "Job" : connection.jobTitle) {
            HStack {
                if !job.ended { ProgressView() }
                Text(stateText)
            }
            if let bytes = job.bytes, let total = job.total, total > 0, job.state == "fetching" || job.state == "paused" {
                ProgressView(value: Double(bytes), total: Double(total))
            }
            if connection.rejoining { Text("The link is down. Trying to get it back.").foregroundStyle(.orange) }
            ForEach(job.results, id: \.packageId) { step in
                Label("\(step.action.capitalized) \(step.packageId) \(step.version): \(step.error ?? step.result)",
                      systemImage: step.result == "done" ? "checkmark.circle" : "xmark.circle")
                    .font(.callout)
            }
            if job.ended, job.restart != "none" {
                Button(job.restart == "required" ? "Restart the head unit now" : "Restart the screen now") {
                    Task { try? await connection.client?.systemRestart(kind: job.restart) }
                }
            }
            if !connection.jobLines.isEmpty {
                DisclosureGroup("What it said") {
                    Text(connection.jobLines.suffix(200).joined(separator: "\n")).font(.caption2.monospaced()).textSelection(.enabled)
                }
            }
            if job.ended {
                Button("Done") { connection.dismissJob() }
            } else if job.state == "fetching" || job.state == "paused" {
                Button("Stop", role: .destructive) { Task { await connection.cancelJob() } }
            }
        }
    }

    private var stateText: String {
        let at = job.steps > 0 ? " (\(job.step) of \(job.steps): \(job.packageId)\(job.phase.map { ", \($0)" } ?? ""))" : ""
        switch job.state {
        case "fetching": return "Sending to the head unit" + at
        case "paused": return "Paused: the head unit waits for this phone" + at
        case "installing": return "Installing" + at
        case "restarting": return "The head unit is restarting"
        case "succeeded": return "Done"
        case "failed": return "Failed"
        case "cancelled": return "Stopped"
        default: return job.state + at
        }
    }
}
