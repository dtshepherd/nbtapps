// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
import Foundation

/// The file is not a package this app accepts. The message is shown to the user. `code` is the code the
/// head-unit agent reports for the same refusal, so the two readers can be compared case by case.
public struct PackageFormatError: Error, LocalizedError, CustomStringConvertible {
    public static let badArchive = "bad-archive"
    public static let badManifest = "bad-manifest"
    public static let unsupportedManifest = "unsupported-manifest"
    public static let badSignature = "bad-signature"

    public let message: String
    public let code: String

    public init(_ message: String, code: String = PackageFormatError.badArchive) {
        self.message = message
        self.code = code
    }

    public var description: String { message }
    public var errorDescription: String? { message }
}

public struct PackageRequirements: Equatable, Sendable, Codable {
    /// Semver range on the head-unit agent version, such as `>=1.0.0`.
    public var agent: String?
    /// Semver range on the phone app's version: the versions of the app that may install the package.
    public var app: String?

    public init(agent: String? = nil, app: String? = nil) {
        self.agent = agent
        self.app = app
    }
}

public struct PackageDependency: Equatable, Sendable, Codable {
    public var id: String
    /// Semver range on the dependency's version. Nil accepts any version.
    public var version: String?

    public init(id: String, version: String? = nil) {
        self.id = id
        self.version = version
    }
}

/// One file of a package, as its manifest pins it.
public struct PackageContent: Equatable, Sendable {
    public let path: String
    public let size: Int64
    public let sha256: String
}

/// One entry of `install.files`: a file or a folder of the archive and where it goes on the head unit.
public struct ManifestFile: Equatable, Sendable {
    public let src: String
    public let dest: String
    public let mode: String
    public let config: Bool
    /// The acceptable hashes of the stock file this entry replaces; empty when it replaces none.
    public let replaces: [String]
}

public struct ManifestLink: Equatable, Sendable {
    public let path: String
    public let target: String
}

public struct ManifestHook: Equatable, Sendable {
    public let script: String
    public let timeoutSeconds: Int
}

public struct ManifestSerialService: Equatable, Sendable {
    public let name: String
    public let program: String
}

/// One entry of `channels`: a channel a controller may open, through the agent, to the package's program.
public struct ManifestChannel: Equatable, Sendable {
    public let name: String
    /// `read`, where the phone only reads, or `both`.
    public let access: String
    /// The channel is off until it is switched on.
    public let switched: Bool
    /// `start.program`, relative to `${app}`: what the agent starts when the channel is opened; nil for none.
    public let program: String?
}

public enum SettingType: String, Sendable {
    case bool, int, text, select
    /// An option the agent sent that this app cannot read. Shown read-only, and never sent.
    case unknown = ""

    public static func of(_ id: String) -> SettingType? {
        let type = SettingType(rawValue: id)
        return type == .unknown ? nil : type
    }
}

/// When a change to an option takes effect.
public enum SettingApplies: String, Sendable {
    case now
    case appStart = "app-start"
    case hmiRestart = "hmi-restart"
    case reboot
    /// One of a later version, which the agent sent.
    case unknown = ""

    public static func of(_ id: String) -> SettingApplies? {
        let applies = SettingApplies(rawValue: id)
        return applies == .unknown ? nil : applies
    }
}

public enum SettingValue: Equatable, Sendable {
    case bool(Bool)
    case number(Int64)
    /// A `text` option's value, or a `select` option's, which is one of its values.
    case text(String)

    public var json: JSONValue {
        switch self {
        case .bool(let value): return .bool(value)
        case .number(let value): return .int(value)
        case .text(let value): return .string(value)
        }
    }
}

public struct SettingChoice: Equatable, Sendable {
    public let value: String
    public let label: String
}

/// One option of `settings.options`, of a known type, or of `.unknown` for one the agent sent that this app
/// cannot read.
public struct SettingOption: Equatable, Sendable {
    public var key: String
    public var label: String
    public var type: SettingType
    public var description: String?
    public var min: Int64 = 0
    public var max: Int64 = 0
    public var unit: String?
    public var maxLength = 0
    public var anyCharacters = false
    /// `text`: the agent sent a `characters` rule of a later version.
    public var unknownCharacters = false
    public var values = [SettingChoice]()
    public var defaultValue: SettingValue?
    /// What the phone shows when the option is not set. Never given together with a default.
    public var unset: String?
    public var applies = SettingApplies.now
    public var advanced = false
}

public struct PackageSettings: Equatable, Sendable {
    public static let defaultFile = "${data}/settings"
    public let file: String
    public let options: [SettingOption]
}

/// The `manifest.json` at the start of a `.nbtpkg`, as `ManifestParser` reads it.
public struct PackageManifest: Equatable, Sendable {
    public var manifestVersion: Int
    public var id: String
    public var name: String
    public var version: String
    public var requires = PackageRequirements()
    public var depends = [PackageDependency]()
    public var conflicts = [PackageDependency]()
    public var contents = [PackageContent]()
    public var files = [ManifestFile]()
    public var links = [ManifestLink]()
    /// Keyed by `preInstall`, `postInstall`, `preRemove` and `postRemove`.
    public var hooks = [String: ManifestHook]()
    public var reboot = "none"
    public var serialServices = [ManifestSerialService]()
    public var logs = [String]()
    public var settings: PackageSettings?
    public var channels = [ManifestChannel]()
    /// The manifest uses, in `install` or `requires`, something of a later format than this app knows.
    public var laterFormat = false

    /// The folder variables a destination or a link's path may start with: the package's own places.
    public static let folderVariables = ["${app}", "${data}", "${plugins}", "${var_plugins}"]

    /// The risk flags, worked out from the install plan the way the agent does it.
    public var flags: [String] {
        var out = [String]()
        if !hooks.isEmpty { out.append(RiskFlag.runsScripts.rawValue) }
        func own(_ path: String) -> Bool { PackageManifest.folderVariables.contains { path.hasPrefix($0 + "/") } }
        func outside(_ path: String) -> Bool { !own(path) && !path.hasPrefix("${") }
        if files.contains(where: { outside($0.dest) || !$0.replaces.isEmpty }) || links.contains(where: { outside($0.path) }) {
            out.append(RiskFlag.modifiesSystem.rawValue)
        }
        if reboot == "hmi-restart" || reboot == "required" { out.append(RiskFlag.needsReboot.rawValue) }
        if channels.contains(where: { $0.program != nil }) { out.append(RiskFlag.startsProgram.rawValue) }
        return out
    }
}

public enum RiskFlag: String, CaseIterable, Sendable {
    case runsScripts = "runs-scripts"
    case modifiesSystem = "modifies-system"
    case needsReboot = "needs-reboot"
    case startsProgram = "starts-program"

    public var label: String {
        switch self {
        case .runsScripts: return "Runs scripts"
        case .modifiesSystem: return "Modifies system files"
        case .needsReboot: return "Needs restart"
        case .startsProgram: return "Starts a program"
        }
    }

    public var explanation: String {
        switch self {
        case .runsScripts: return "Runs its own scripts on the head unit during install or removal."
        case .modifiesSystem: return "Writes outside its own folders or replaces stock head-unit files."
        case .needsReboot: return "The head unit or its HMI restarts to finish the install."
        case .startsProgram: return "The head unit starts a program of the package when the phone opens one of its channels."
        }
    }

    /// Whether `ids` has a flag this app does not know: one of a later version, which it cannot explain.
    public static func anyUnknown(_ ids: [String]) -> Bool { ids.contains { RiskFlag(rawValue: $0) == nil } }
}

/// What the app says where a package uses what this version of the app does not know, instead of guessing at it.
public let laterFeaturesWarning = "Uses features this version of the app doesn't know. Update the app to see everything it does."

/// Text measures as the manifest's rules count them.
enum TextRule {
    /// Unicode code points, which is how the schema counts a string's length.
    static func length(_ text: String) -> Int { text.unicodeScalars.count }

    static func utf8Bytes(_ text: String) -> Int { text.utf8.count }

    static func noControls(_ text: String) -> Bool { !text.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F } }

    static func all(_ text: String, _ allowed: (UInt8) -> Bool) -> Bool {
        text.unicodeScalars.allSatisfy { $0.value < 0x80 && allowed(UInt8($0.value)) }
    }

    static func lower(_ c: UInt8) -> Bool { c >= 0x61 && c <= 0x7A }
    static func upper(_ c: UInt8) -> Bool { c >= 0x41 && c <= 0x5A }
    static func digit(_ c: UInt8) -> Bool { c >= 0x30 && c <= 0x39 }
    static func isSha256(_ text: String) -> Bool { text.utf8.count == 64 && all(text) { digit($0) || ($0 >= 0x61 && $0 <= 0x66) } }
}

/// Reads `manifest.json` under the rules of `spec/manifest.schema.json`, plus the rules that span fields and that
/// a schema cannot express. It is the same walk as the agent's `agent/manifest.cpp` and the Android app's
/// `ManifestParser`.
///
/// The rule: the app takes every manifest the agent takes. Of the rest, it refuses what it relies on itself, and
/// takes what it does not, marking where that is of a later format (`PackageManifest.laterFormat`). `settings`
/// and `channels` that break the agent's rules are taken as none, with no mark: the agent checks them again
/// before anything is installed, and has the last word.
public enum ManifestParser {
    public static let supportedManifestVersion = 1
    public static let maxManifestBytes = 1024 * 1024
    public static let maxPathBytes = 255
    public static let maxLogs = 16
    public static let maxSettings = 64
    public static let maxSettingValues = 16
    public static let maxSettingBytes = 1024
    public static let maxChannels = 8
    public static let maxChannelArgs = 16
    public static let unreadableLabel = "A setting this app can't read"

    private static let hookNames = ["preInstall", "postInstall", "preRemove", "postRemove"]
    private static let rebootValues = ["none", "hmi-restart", "required"]
    private static let carSerialService = "SPP"
    private static let channelAccess = ["read", "both"]
    private static let intMin: Int64 = -2_147_483_648
    private static let intMax: Int64 = 2_147_483_647
    private static let agentFolders = ["/tmp/nbtapp", "/var/opt/nbtapp"]

    private final class Walk { var laterFormat = false }

    private static func bad(_ what: String) -> PackageFormatError {
        PackageFormatError("The package's manifest isn't valid: it \(what)", code: PackageFormatError.badManifest)
    }

    /// - Throws: `PackageFormatError` with the code `bad-manifest` or `unsupported-manifest`.
    public static func parse(_ bytes: Data) throws -> PackageManifest {
        if bytes.count > maxManifestBytes { throw bad("is larger than 1 MiB") }
        let root: JSONObject
        do {
            root = try JSON.parseObject(bytes)
        } catch let error as JSONProfileError {
            throw bad("is not inside the JSON profile: \(error.description)")
        }
        guard let manifestVersion = root["manifestVersion"]?.int else { throw bad("has no integer manifestVersion") }
        if manifestVersion != Int64(supportedManifestVersion) {
            throw PackageFormatError(
                "Package format \(manifestVersion) isn't supported by this version of the app",
                code: PackageFormatError.unsupportedManifest
            )
        }
        for key in ["id", "name", "version", "contents"] where root[key] == nil {
            throw bad("has no \"\(key)\"")
        }

        let walk = Walk()
        var manifest = PackageManifest(manifestVersion: Int(manifestVersion), id: "", name: "", version: "")
        var channels: [ManifestChannel]?
        // Members are checked in the order of the text, as the agent does, so both name the same first fault.
        for member in root.members {
            let value = member.value
            switch member.key {
            case "id": manifest.id = try text(value, "id", isPackageId)
            case "name": manifest.name = try text(value, "name", isName)
            case "version": manifest.version = try text(value, "version") { SemVer($0) != nil }
            case "requires": manifest.requires = try requires(value, walk)
            case "depends": manifest.depends = try dependencies(value, "depends")
            case "conflicts": manifest.conflicts = try dependencies(value, "conflicts")
            case "contents": manifest.contents = try contents(value)
            case "install": try install(value, walk, into: &manifest)
            case "logs": manifest.logs = try logs(value)
            case "settings": manifest.settings = try? settingsRules(settings(value))
            case "channels":
                let local = Walk()
                channels = try? self.channels(value, local)
                if channels != nil && local.laterFormat { walk.laterFormat = true }
            default: break
            }
        }
        manifest.laterFormat = walk.laterFormat
        let placed = try crossFields(manifest)
        manifest.channels = channels.flatMap { channelRules($0, placed) } ?? []
        return manifest
    }

    // MARK: the schema, walked in the order of the text

    private static func requires(_ value: JSONValue, _ walk: Walk) throws -> PackageRequirements {
        guard let object = value.object else { throw bad("requires must be an object") }
        var out = PackageRequirements()
        for member in object.members {
            switch member.key {
            case "agent": out.agent = try text(member.value, "requires.agent", isRange)
            case "app": out.app = try text(member.value, "requires.app", isRange)
            default: walk.laterFormat = true
            }
        }
        return out
    }

    private static func dependencies(_ value: JSONValue, _ place: String) throws -> [PackageDependency] {
        guard let array = value.array else { throw bad("\(place) must be an array") }
        return try array.enumerated().map { index, item in
            let at = "\(place)[\(index)]"
            guard let object = item.object else { throw bad("\(at) must be an object") }
            if object["id"] == nil { throw bad("\(at) has no \"id\"") }
            var dependency = PackageDependency(id: "")
            for member in object.members {
                switch member.key {
                case "id": dependency.id = try text(member.value, "\(at).id", isPackageId)
                case "version": dependency.version = try text(member.value, "\(at).version", isRange)
                default: break
                }
            }
            return dependency
        }
    }

    private static func contents(_ value: JSONValue) throws -> [PackageContent] {
        guard let array = value.array else { throw bad("contents must be an array") }
        return try array.enumerated().map { index, item in
            let at = "contents[\(index)]"
            guard let object = item.object else { throw bad("\(at) must be an object") }
            for key in ["path", "size", "sha256"] where object[key] == nil { throw bad("\(at) has no \"\(key)\"") }
            var path = ""
            var size: Int64 = 0
            var sha256 = ""
            for member in object.members {
                switch member.key {
                case "path": path = try text(member.value, "\(at).path", isPath)
                case "size": size = try integer(member.value, "\(at).size", 0, 4_294_967_294)
                case "sha256": sha256 = try text(member.value, "\(at).sha256", TextRule.isSha256)
                default: break
                }
            }
            return PackageContent(path: path, size: size, sha256: sha256)
        }
    }

    private static func install(_ value: JSONValue, _ walk: Walk, into manifest: inout PackageManifest) throws {
        guard let object = value.object else { throw bad("install must be an object") }
        for member in object.members {
            switch member.key {
            case "files": manifest.files = try files(member.value, walk)
            case "links": manifest.links = try links(member.value, walk)
            case "hooks": manifest.hooks = try hooks(member.value, walk)
            case "reboot":
                guard let reboot = member.value.string else { throw bad("install.reboot must be one of: none, hmi-restart, required") }
                manifest.reboot = reboot
                if !rebootValues.contains(reboot) { walk.laterFormat = true }
            case "serialServices": manifest.serialServices = try serialServices(member.value, walk)
            default: walk.laterFormat = true
            }
        }
    }

    private static func serialServices(_ value: JSONValue, _ walk: Walk) throws -> [ManifestSerialService] {
        guard let array = value.array else { throw bad("install.serialServices must be an array") }
        return try array.enumerated().map { index, item in
            let at = "install.serialServices[\(index)]"
            guard let object = item.object else { throw bad("\(at) must be an object") }
            for key in ["name", "program"] where object[key] == nil { throw bad("\(at) has no \"\(key)\"") }
            var name = ""
            var program = ""
            for member in object.members {
                switch member.key {
                case "name": name = try text(member.value, "\(at).name", isSerialServiceName)
                case "program": program = try text(member.value, "\(at).program", isProgramName)
                default: walk.laterFormat = true
                }
            }
            return ManifestSerialService(name: name, program: program)
        }
    }

    private static func logs(_ value: JSONValue) throws -> [String] {
        guard let array = value.array else { throw bad("logs must be an array") }
        if array.count > maxLogs { throw bad("logs has more than \(maxLogs) entries") }
        return try array.enumerated().map { index, item in
            let at = "logs[\(index)]"
            guard let object = item.object else { throw bad("\(at) must be an object") }
            guard let path = object["path"] else { throw bad("\(at) has no \"path\"") }
            return try text(path, "\(at).path", isLogPath)
        }
    }

    private static func channels(_ value: JSONValue, _ walk: Walk) throws -> [ManifestChannel] {
        guard let array = value.array else { throw bad("channels must be an array") }
        if array.isEmpty { throw bad("channels needs at least one channel") }
        if array.count > maxChannels { throw bad("channels has more than \(maxChannels) channels") }
        return try array.enumerated().map { index, item in
            let at = "channels[\(index)]"
            guard let object = item.object else { throw bad("\(at) must be an object") }
            for key in ["name", "apps", "access"] where object[key] == nil { throw bad("\(at) has no \"\(key)\"") }
            var name = ""
            var access = ""
            var switched = false
            var program: String?
            for member in object.members {
                switch member.key {
                case "name": name = try text(member.value, "\(at).name", isChannelName)
                case "apps":
                    guard let apps = member.value.array else { throw bad("\(at).apps must be an array") }
                    // A phone app other than NBTApps: a later agent's.
                    if !apps.isEmpty { walk.laterFormat = true }
                case "access": access = try text(member.value, "\(at).access") { channelAccess.contains($0) }
                case "switch": switched = try boolean(member.value, "\(at).switch")
                case "start": program = try channelStart(member.value, "\(at).start", walk)
                default: walk.laterFormat = true
                }
            }
            return ManifestChannel(name: name, access: access, switched: switched, program: program)
        }
    }

    private static func channelStart(_ value: JSONValue, _ at: String, _ walk: Walk) throws -> String {
        guard let object = value.object else { throw bad("\(at) must be an object") }
        if object["program"] == nil { throw bad("\(at) has no \"program\"") }
        var program = ""
        for member in object.members {
            switch member.key {
            case "program": program = try text(member.value, "\(at).program", isPath)
            case "args":
                guard let args = member.value.array else { throw bad("\(at).args must be an array") }
                if args.count > maxChannelArgs { throw bad("\(at).args has more than \(maxChannelArgs) arguments") }
                for (index, arg) in args.enumerated() {
                    _ = try text(arg, "\(at).args[\(index)]") { TextRule.length($0) <= 255 && TextRule.noControls($0) }
                }
            default: walk.laterFormat = true
            }
        }
        return program
    }

    private struct PendingSetting {
        let at: String
        let key: String
        let label: String
        let type: String
        let object: JSONObject
    }

    private static func settings(_ value: JSONValue) throws -> (file: String, options: [PendingSetting]) {
        guard let object = value.object else { throw bad("settings must be an object") }
        if object["options"] == nil { throw bad("settings has no \"options\"") }
        var file = PackageSettings.defaultFile
        var options = [PendingSetting]()
        for member in object.members {
            switch member.key {
            case "file": file = try text(member.value, "settings.file", isSettingsFile)
            case "options":
                guard let array = member.value.array else { throw bad("settings.options must be an array") }
                if array.isEmpty { throw bad("settings.options needs at least one option") }
                if array.count > maxSettings { throw bad("settings.options has more than \(maxSettings) options") }
                options = try array.enumerated().map { index, item in
                    let at = "settings.options[\(index)]"
                    guard let option = item.object else { throw bad("\(at) must be an object") }
                    for required in ["key", "label", "type"] where option[required] == nil { throw bad("\(at) has no \"\(required)\"") }
                    var key = ""
                    var label = ""
                    var type = ""
                    for field in option.members {
                        switch field.key {
                        case "key": key = try text(field.value, "\(at).key", isSettingKey)
                        case "label": label = try text(field.value, "\(at).label", isName)
                        case "type": type = try text(field.value, "\(at).type") { _ in true }
                        default: break
                        }
                    }
                    return PendingSetting(at: at, key: key, label: label, type: type, object: option)
                }
            default: break
            }
        }
        return (file, options)
    }

    private static func settingsRules(_ walk: (file: String, options: [PendingSetting])) throws -> PackageSettings {
        var keys = Set<String>()
        var options = [SettingOption]()
        for pending in walk.options {
            if !keys.insert(pending.key).inserted { throw bad("names the setting \(pending.key) twice") }
            let option = try SettingType.of(pending.type).map { try setting(pending, $0, lenient: false) }
            var bytes = TextRule.utf8Bytes(pending.key) + TextRule.utf8Bytes(pending.label)
            if let option {
                bytes += [option.description, option.unset, option.unit].compactMap { $0 }.reduce(0) { $0 + TextRule.utf8Bytes($1) }
                if case .text(let text)? = option.defaultValue { bytes += TextRule.utf8Bytes(text) }
                bytes += option.values.reduce(0) { $0 + TextRule.utf8Bytes($1.value) + TextRule.utf8Bytes($1.label) }
            }
            if bytes > maxSettingBytes { throw bad("gives the setting \(pending.key) more than \(maxSettingBytes) bytes of text") }
            if let option { options.append(option) }
        }
        return PackageSettings(file: walk.file, options: options)
    }

    /// One option as the agent's `settings.get` sends it: the members its manifest gave it, held to the rules
    /// `parse` holds an option of a known type to, but read leniently, since a later agent may send what a later
    /// manifest format allows. Never an error: an option this app cannot read whole is of type `.unknown`.
    public static func settingOption(_ object: JSONObject) -> SettingOption {
        if let type = object["type"]?.string.flatMap(SettingType.of) {
            do {
                guard let keyValue = object["key"] else { throw bad("the option has no \"key\"") }
                let key = try text(keyValue, "key", isSettingKey)
                guard let labelValue = object["label"] else { throw bad("the option has no \"label\"") }
                let label = try text(labelValue, "\(key).label", isName)
                return try setting(PendingSetting(at: key, key: key, label: label, type: type.rawValue, object: object), type, lenient: true)
            } catch {
                // Read as far as it can be, below.
            }
        }
        return unreadableOption(object)
    }

    private static func unreadableOption(_ object: JSONObject) -> SettingOption {
        // A key of a later form is still the agent's to take back to its default.
        let key = object["key"]?.string.flatMap { !$0.isEmpty && TextRule.noControls($0) && TextRule.length($0) <= 255 ? $0 : nil } ?? ""
        let label = object["label"]?.string.flatMap { isName($0) ? $0 : nil } ?? (isName(key) ? key : unreadableLabel)
        let applies: SettingApplies
        if let member = object["applies"] {
            applies = member.string.flatMap(SettingApplies.of) ?? .unknown
        } else {
            applies = .now
        }
        var option = SettingOption(key: key, label: label, type: .unknown)
        option.description = object["description"]?.string.flatMap { isSettingDescription($0) ? $0 : nil }
        option.applies = applies
        option.advanced = object["advanced"]?.bool ?? false
        return option
    }

    private static func setting(_ pending: PendingSetting, _ type: SettingType, lenient: Bool) throws -> SettingOption {
        let at = pending.at
        let required: [String]
        switch type {
        case .bool: required = []
        case .int: required = ["min", "max"]
        case .text: required = ["maxLength"]
        case .select: required = ["values"]
        case .unknown: throw bad("\(at) is of no type this app knows")
        }
        for key in required where pending.object[key] == nil { throw bad("\(at) has no \"\(key)\"") }
        // Limits larger than today's are taken as given from the agent.
        let low = lenient ? Int64.min : intMin
        let high = lenient ? Int64.max : intMax
        let maxLengthMax = lenient ? Int64(Int32.max) : Int64(ProtocolConstants.settingsMaxValueBytes)
        var option = SettingOption(key: pending.key, label: pending.label, type: type)
        for member in pending.object.members {
            let key = member.key
            let value = member.value
            let place = "\(at).\(key)"
            if key == "description" {
                option.description = try text(value, place, isSettingDescription)
            } else if key == "unset" {
                option.unset = try text(value, place, isName)
            } else if key == "applies" {
                guard let string = value.string, let applies = SettingApplies.of(string) ?? (lenient ? .unknown : nil) else {
                    throw bad("\(place) must be one of: now, app-start, hmi-restart, reboot")
                }
                option.applies = applies
            } else if key == "advanced" {
                option.advanced = try boolean(value, place)
            } else if key == "default" {
                switch type {
                case .bool: option.defaultValue = .bool(try boolean(value, place))
                case .int: option.defaultValue = .number(try integer(value, place, low, high))
                case .text, .select: option.defaultValue = .text(try text(value, place) { _ in true })
                case .unknown: break
                }
            } else if type == .int && key == "min" {
                option.min = try integer(value, place, low, high)
            } else if type == .int && key == "max" {
                option.max = try integer(value, place, low, high)
            } else if type == .int && key == "unit" {
                option.unit = try text(value, place, isSettingUnit)
            } else if type == .text && key == "maxLength" {
                option.maxLength = Int(try integer(value, place, 1, maxLengthMax))
            } else if type == .text && key == "characters" {
                if value.string == "safe" { option.anyCharacters = false }
                else if value.string == "any" { option.anyCharacters = true }
                else if value.string != nil && lenient { option.unknownCharacters = true }
                else { throw bad("\(place) must be one of: safe, any") }
            } else if type == .select && key == "values" {
                option.values = try choices(value, place, lenient: lenient)
            }
        }

        let key = pending.key
        if option.defaultValue != nil && option.unset != nil { throw bad("gives the setting \(key) both a default and an unset text") }
        switch type {
        case .int:
            if option.min > option.max { throw bad("gives the setting \(key) a min above its max") }
            if case .number(let number)? = option.defaultValue, number < option.min || number > option.max {
                throw bad("gives the setting \(key) a default outside its limits")
            }
        case .text:
            if case .text(let text)? = option.defaultValue,
               !isSettingText(text, maxLength: option.maxLength, anyCharacters: option.anyCharacters, unknownCharacters: option.unknownCharacters) {
                throw bad("gives the setting \(key) a default it does not take")
            }
        case .select:
            if Set(option.values.map(\.value)).count != option.values.count { throw bad("gives the setting \(key) a value twice") }
            if case .text(let text)? = option.defaultValue, !option.values.contains(where: { $0.value == text }) {
                throw bad("gives the setting \(key) a default that is not one of its values")
            }
        case .bool, .unknown: break
        }
        return option
    }

    private static func choices(_ value: JSONValue, _ place: String, lenient: Bool) throws -> [SettingChoice] {
        guard let array = value.array else { throw bad("\(place) must be an array") }
        if array.count < 2 { throw bad("\(place) needs at least two values") }
        if !lenient && array.count > maxSettingValues { throw bad("\(place) has more than \(maxSettingValues) values") }
        return try array.enumerated().map { index, item in
            let at = "\(place)[\(index)]"
            guard let object = item.object else { throw bad("\(at) must be an object") }
            for key in ["value", "label"] where object[key] == nil { throw bad("\(at) has no \"\(key)\"") }
            var choice = ""
            var label = ""
            for member in object.members {
                switch member.key {
                case "value": choice = try text(member.value, "\(at).value", isChoiceValue)
                case "label": label = try text(member.value, "\(at).label", isName)
                default: break
                }
            }
            return SettingChoice(value: choice, label: label)
        }
    }

    private static func files(_ value: JSONValue, _ walk: Walk) throws -> [ManifestFile] {
        guard let array = value.array else { throw bad("install.files must be an array") }
        return try array.enumerated().map { index, item in
            let at = "install.files[\(index)]"
            guard let object = item.object else { throw bad("\(at) must be an object") }
            for key in ["src", "dest", "mode"] where object[key] == nil { throw bad("\(at) has no \"\(key)\"") }
            var src = ""
            var dest = ""
            var mode = ""
            var config = false
            var hasConfig = false
            var replaces: [String]?
            for member in object.members {
                switch member.key {
                case "src": src = try text(member.value, "\(at).src", isSrc)
                case "dest":
                    dest = try text(member.value, "\(at).dest") { isDest($0, later: true) }
                    if !isDest(dest) { walk.laterFormat = true }
                case "mode": mode = try text(member.value, "\(at).mode", isMode)
                case "config":
                    guard let flag = member.value.bool else { throw bad("\(at).config must be true or false") }
                    config = flag
                    hasConfig = true
                case "replaces": replaces = try self.replaces(member.value, "\(at).replaces", walk)
                default: walk.laterFormat = true
                }
            }
            if src.hasSuffix("/") && (hasConfig || replaces != nil) { throw bad("sets config or replaces on the folder \(src)") }
            return ManifestFile(src: src, dest: dest, mode: mode, config: config, replaces: replaces ?? [])
        }
    }

    private static func replaces(_ value: JSONValue, _ place: String, _ walk: Walk) throws -> [String] {
        guard let object = value.object else { throw bad("\(place) must be an object") }
        if object["sha256"] == nil { throw bad("\(place) has no \"sha256\"") }
        var hashes = [String]()
        for member in object.members {
            if member.key != "sha256" {
                walk.laterFormat = true
                continue
            }
            guard let list = member.value.array else { throw bad("\(place).sha256 must be an array") }
            if list.isEmpty { throw bad("\(place).sha256 needs at least one hash") }
            hashes = try list.enumerated().map { try text($1, "\(place).sha256[\($0)]", TextRule.isSha256) }
        }
        return hashes
    }

    private static func links(_ value: JSONValue, _ walk: Walk) throws -> [ManifestLink] {
        guard let array = value.array else { throw bad("install.links must be an array") }
        return try array.enumerated().map { index, item in
            let at = "install.links[\(index)]"
            guard let object = item.object else { throw bad("\(at) must be an object") }
            for key in ["path", "target"] where object[key] == nil { throw bad("\(at) has no \"\(key)\"") }
            var path = ""
            var target = ""
            for member in object.members {
                switch member.key {
                case "path":
                    path = try text(member.value, "\(at).path") { isLinkPath($0, later: true) }
                    if !isLinkPath(path) { walk.laterFormat = true }
                case "target": target = try text(member.value, "\(at).target", isLinkTarget)
                default: walk.laterFormat = true
                }
            }
            return ManifestLink(path: path, target: target)
        }
    }

    private static func hooks(_ value: JSONValue, _ walk: Walk) throws -> [String: ManifestHook] {
        guard let object = value.object else { throw bad("install.hooks must be an object") }
        var out = [String: ManifestHook]()
        for member in object.members {
            let name = member.key
            if !hookNames.contains(name) {
                walk.laterFormat = true
                continue
            }
            let at = "install.hooks.\(name)"
            guard let hook = member.value.object else { throw bad("\(at) must be an object") }
            for key in ["script", "timeout"] where hook[key] == nil { throw bad("\(at) has no \"\(key)\"") }
            var script = ""
            var timeout: Int64 = 0
            for field in hook.members {
                switch field.key {
                case "script": script = try text(field.value, "\(at).script", isPath)
                case "timeout": timeout = try integer(field.value, "\(at).timeout", 1, 600)
                default: walk.laterFormat = true
                }
            }
            out[name] = ManifestHook(script: script, timeoutSeconds: Int(timeout))
        }
        return out
    }

    // MARK: the rules that span fields

    /// Refuses what breaks them, and returns what `install.files` places, folders opened up, without the links.
    private static func crossFields(_ manifest: PackageManifest) throws -> Set<String> {
        var paths = Set<String>()
        for content in manifest.contents {
            if content.path == PackageArchive.manifestName || content.path == PackageArchive.signatureName {
                throw bad("lists \(content.path) in contents")
            }
            if content.path.utf8.count > maxPathBytes { throw bad("lists a path longer than 255 bytes") }
            if !paths.insert(content.path).inserted { throw bad("lists \(content.path) twice") }
        }

        var placed = Set<String>()
        func place(_ dest: String) throws {
            if dest.utf8.count > maxPathBytes { throw bad("places a path longer than 255 bytes: \(dest)") }
            if !placed.insert(dest).inserted { throw bad("places \(dest) twice") }
        }
        for file in manifest.files {
            if file.src.hasSuffix("/") != file.dest.hasSuffix("/") {
                throw bad("maps \(file.src) to \(file.dest): a folder goes to a folder and a file to a file")
            }
            if file.src.hasSuffix("/") {
                let inside = manifest.contents.map(\.path).filter { bytesHavePrefix($0, file.src) }
                if inside.isEmpty { throw bad("installs the folder \(file.src), which holds nothing listed in contents") }
                for path in inside { try place(file.dest + String(decoding: path.utf8.dropFirst(file.src.utf8.count), as: UTF8.self)) }
            } else {
                if !paths.contains(file.src) { throw bad("installs \(file.src), which is not listed in contents") }
                try place(file.dest)
            }
        }
        for link in manifest.links { try place(link.path) }
        for hook in manifest.hooks.values where !paths.contains(hook.script) {
            throw bad("names \(hook.script) as a hook, which is not listed in contents")
        }
        var services = Set<String>()
        for service in manifest.serialServices where !services.insert(service.name).inserted {
            throw bad("declares the serial service \(service.name) twice")
        }
        var logs = Set<String>()
        for log in manifest.logs where !logs.insert(log).inserted { throw bad("names the log \(log) twice") }
        return placed.subtracting(manifest.links.map(\.path))
    }

    private static func channelRules(_ channels: [ManifestChannel], _ files: Set<String>) -> [ManifestChannel]? {
        var names = Set<String>()
        for channel in channels {
            if !names.insert(channel.name).inserted { return nil }
            if let program = channel.program, !files.contains("${app}/\(program)") { return nil }
        }
        return channels
    }

    // MARK: the string forms of the schema

    /// A prefix by bytes: Swift's own `hasPrefix` compares by characters, which a path's bytes need not follow.
    private static func bytesHavePrefix(_ text: String, _ prefix: String) -> Bool { text.utf8.starts(with: prefix.utf8) }

    /// Segments separated by single slashes: none empty, `.` or `..`, none with a backslash or a control character.
    private static func segments(_ text: Substring.UTF8View, trailingSlash: Bool) -> Bool {
        var path = Array(text)
        if trailingSlash && path.last == 0x2F { path.removeLast() }
        if path.isEmpty { return false }
        return path.split(separator: 0x2F, omittingEmptySubsequences: false).allSatisfy { segment in
            !segment.isEmpty && segment.elementsEqual([0x2E]) == false && segment.elementsEqual([0x2E, 0x2E]) == false
                && !segment.contains { $0 == 0x5C || $0 < 0x20 }
        }
    }

    private static func segments(_ text: String, trailingSlash: Bool) -> Bool { segments(Substring(text).utf8, trailingSlash: trailingSlash) }

    /// Whether `text` may name an entry of the archive: a relative path, with a slash at the end for a folder.
    static func isRelativePath(_ text: String, folder: Bool) -> Bool { segments(text, trailingSlash: folder) }

    /// Two or more labels joined by dots; a label is runs of `[a-z0-9]` joined by single hyphens.
    public static func isPackageId(_ text: String) -> Bool {
        if text.utf16.count > 128 || !TextRule.all(text, { _ in true }) { return false }
        let labels = text.utf8.split(separator: 0x2E, omittingEmptySubsequences: false)
        return labels.count >= 2 && labels.allSatisfy { label in
            !label.isEmpty && label.split(separator: 0x2D, omittingEmptySubsequences: false).allSatisfy { run in
                !run.isEmpty && run.allSatisfy { TextRule.lower($0) || TextRule.digit($0) }
            }
        }
    }

    static func isName(_ text: String) -> Bool { (1...64).contains(TextRule.length(text)) && TextRule.noControls(text) }

    private static func isRange(_ text: String) -> Bool { VersionRange(text) != nil }

    /// A relative path inside the archive.
    static func isPath(_ text: String) -> Bool { TextRule.length(text) <= 255 && segments(text, trailingSlash: false) }

    private static func isSrc(_ text: String) -> Bool { TextRule.length(text) <= 255 && segments(text, trailingSlash: true) }

    /// A variable a path may start with: `${`, a name of `[a-z0-9_]`, `}`. The variable at the start of `text`.
    private static func variable(_ text: String) -> String? {
        let bytes = Array(text.utf8)
        guard bytes.count >= 4, bytes[0] == 0x24, bytes[1] == 0x7B else { return nil }
        var at = 2
        while at < bytes.count, TextRule.lower(bytes[at]) || TextRule.digit(bytes[at]) || bytes[at] == 0x5F { at += 1 }
        guard at > 2, at < bytes.count, bytes[at] == 0x7D else { return nil }
        return String(decoding: bytes[0...at], as: UTF8.self)
    }

    private static func isDest(_ text: String, later: Bool = false) -> Bool {
        if TextRule.length(text) > 255 { return false }
        guard let variable = variable(text) else {
            return text.utf8.first == 0x2F && segments(Substring(text).utf8.dropFirst(), trailingSlash: true)
        }
        if !PackageManifest.folderVariables.contains(variable) && !later { return false }
        let prefix = variable + "/"
        guard bytesHavePrefix(text, prefix) else { return false }
        let rest = Substring(text).utf8.dropFirst(prefix.utf8.count)
        return rest.isEmpty || segments(rest, trailingSlash: true)
    }

    private static func isLinkPath(_ text: String, later: Bool = false) -> Bool {
        if TextRule.length(text) > 255 { return false }
        let variable = variable(text)
        if let variable, !PackageManifest.folderVariables.contains(variable), !later { return false }
        let rest = Substring(text).utf8.dropFirst(variable?.utf8.count ?? 0)
        return rest.first == 0x2F && segments(rest.dropFirst(), trailingSlash: false)
    }

    /// A `logs` entry's path of the right shape: a variable `${name}` or nothing, then segments that each start
    /// with a slash, the wildcards `*` and `?` only in the last, and an absolute path outside the agent's own
    /// folders. `spec/log-paths.vectors` has the cases.
    public static func isLogPath(_ text: String) -> Bool {
        if TextRule.length(text) > 255 { return false }
        let rest: Substring.UTF8View
        if text.utf8.first == 0x2F {
            if agentFolders.contains(where: { text == $0 || bytesHavePrefix(text, $0 + "/") }) { return false }
            rest = Substring(text).utf8
        } else {
            guard let variable = variable(text) else { return false }
            rest = Substring(text).utf8.dropFirst(variable.utf8.count)
        }
        guard rest.first == 0x2F, segments(rest.dropFirst(), trailingSlash: false) else { return false }
        let bytes = Array(rest)
        let lastSlash = bytes.lastIndex(of: 0x2F) ?? 0
        return !bytes[..<lastSlash].contains { $0 == 0x2A || $0 == 0x3F }
    }

    private static func isLinkTarget(_ text: String) -> Bool { (1...255).contains(TextRule.length(text)) && TextRule.noControls(text) }

    /// A channel's name: 1 to 32 of `[a-z0-9-]`, the first a letter or a digit.
    public static func isChannelName(_ text: String) -> Bool {
        (1...32).contains(text.utf16.count) && text.utf8.first != 0x2D
            && TextRule.all(text) { TextRule.lower($0) || TextRule.digit($0) || $0 == 0x2D }
    }

    private static func alnum(_ c: UInt8) -> Bool { TextRule.lower(c) || TextRule.upper(c) || TextRule.digit(c) }

    static func isSerialServiceName(_ text: String) -> Bool {
        (1...32).contains(text.utf16.count) && TextRule.all(text) { alnum($0) || $0 == 0x5F || $0 == 0x2D }
            && text != ProtocolConstants.serialServiceName && text != carSerialService
    }

    static func isProgramName(_ text: String) -> Bool {
        (1...64).contains(text.utf16.count) && text != "." && text != ".."
            && TextRule.all(text) { alnum($0) || $0 == 0x2E || $0 == 0x5F || $0 == 0x2B || $0 == 0x2D }
    }

    static func isSettingsFile(_ text: String) -> Bool {
        TextRule.length(text) <= 255 && bytesHavePrefix(text, "${data}/")
            && segments(Substring(text).utf8.dropFirst("${data}/".utf8.count), trailingSlash: false)
    }

    /// An option's key: `[A-Z][A-Z0-9_]{0,63}`.
    public static func isSettingKey(_ text: String) -> Bool {
        guard (1...64).contains(text.utf16.count), let first = text.utf8.first, TextRule.upper(first) else { return false }
        return TextRule.all(text) { TextRule.upper($0) || TextRule.digit($0) || $0 == 0x5F }
    }

    private static func isSettingDescription(_ text: String) -> Bool { TextRule.length(text) <= 500 && TextRule.noControls(text) }

    private static func isSettingUnit(_ text: String) -> Bool { (1...16).contains(TextRule.length(text)) && TextRule.noControls(text) }

    private static func isChoiceValue(_ text: String) -> Bool {
        (1...64).contains(text.utf16.count) && TextRule.all(text) { alnum($0) || $0 == 0x2E || $0 == 0x5F || $0 == 0x2D }
    }

    /// Whether a `text` option takes `value`: 1 to `maxLength` bytes of UTF-8, of the safe set
    /// `A-Z a-z 0-9 . _ : / @ + , -` or, with `anyCharacters`, with no control character and no space at its start
    /// or end. With `unknownCharacters`, only that there is no control character: the rest is the agent's to check.
    public static func isSettingText(_ value: String, maxLength: Int, anyCharacters: Bool, unknownCharacters: Bool = false) -> Bool {
        if value.isEmpty || TextRule.utf8Bytes(value) > maxLength { return false }
        if unknownCharacters { return TextRule.noControls(value) }
        if anyCharacters { return TextRule.noControls(value) && value.utf8.first != 0x20 && value.utf8.last != 0x20 }
        return TextRule.all(value) { alnum($0) || "._:/@+,-".utf8.contains($0) }
    }

    /// `0` and three octal digits.
    private static func isMode(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        return text.utf16.count == 4 && bytes.count == 4 && bytes[0] == 0x30 && bytes.dropFirst().allSatisfy { $0 >= 0x30 && $0 <= 0x37 }
    }

    // MARK: values

    private static func text(_ value: JSONValue, _ place: String, _ form: (String) -> Bool) throws -> String {
        guard let text = value.string else { throw bad("\(place) must be a string") }
        if !form(text) { throw bad("\(place) has a form or a length that is not allowed") }
        return text
    }

    private static func boolean(_ value: JSONValue, _ place: String) throws -> Bool {
        guard let flag = value.bool else { throw bad("\(place) must be true or false") }
        return flag
    }

    private static func integer(_ value: JSONValue, _ place: String, _ low: Int64, _ high: Int64) throws -> Int64 {
        guard let number = value.int else { throw bad("\(place) must be an integer") }
        if number < low || number > high { throw bad("\(place) is out of range") }
        return number
    }
}
