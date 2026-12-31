// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)

/// The names and numbers the agent and this app must both hold, and hold alike: `headunit/spec/protocol/constants.txt`,
/// as this code has them. That file says what each one is. `ProtocolConstantsTests` reads the file and fails when the
/// two differ.
public enum ProtocolConstants {
    public static let protocolVersion = 1

    public static let frameMaxPayload = 65536
    public static let frameMinPayload = 1024

    public static let serialServiceName = "NBTApp"
    public static let serialServiceUUID = "58876F35-7F3F-4592-B65D-9912589A4F51"
    public static let serialMaxFrame = 4096
    public static let serialPingAfterMs: Int64 = 10_000
    public static let serialSilenceMs: Int64 = 30_000
    public static let serialDecideMs: Int64 = 500
    public static let serialLingerMs: Int64 = 5_000
    public static let serialKnockMagic = "NBTK"
    public static let serialKnockAttempts = 5
    public static let serialKnockGapMs: Int64 = 250
    public static let serialKnockHoldMs: Int64 = 1_000
    public static let serialKnockDialupUUID = "00001103-0000-1000-8000-00805F9B34FB"
    public static let serialKnockDialupWaitMs: Int64 = 1_500

    public static let pairingCodeDigits = 6
    public static let pairingWindowSeconds = 120
    public static let pairingTries = 3
    public static let pairingPauseSeconds = 30

    public static let authNonceBytes = 16

    public static let capabilityAutostart = "autostart"
    public static let capabilityDetachedSignature = "detached-signature"
    public static let capabilityFiles = "files"
    public static let capabilityChecks = "checks"
    public static let capabilitySerialReset = "serial-reset"
    public static let capabilitySerialDial = "serial-dial"
    public static let capabilitySerialKnock = "serial-knock"
    public static let capabilitySerialKnockDialup = "serial-knock-dialup"
    public static let capabilitySettings = "settings"
    public static let capabilityChannels = "channels"

    public static let settingsMaxValueBytes = 255

    public static let streamLast = 32767
    public static let channelFirstStream = 32768
    public static let channelMaxMessage = 4096
    public static let channelCredit = 16
    public static let channelPerLink = 8
    public static let channelStartWaitMs: Int64 = 5_000
    public static let channelStartRetryMs: Int64 = 100

    /// Every constant under the name `constants.txt` gives it, as the text that file has for it.
    public static let all: [String: String] = [
        "protocol.version": "\(protocolVersion)",
        "frame.maxPayload": "\(frameMaxPayload)",
        "frame.minPayload": "\(frameMinPayload)",
        "serial.serviceName": serialServiceName,
        "serial.serviceUuid": serialServiceUUID,
        "serial.maxFrame": "\(serialMaxFrame)",
        "serial.pingAfterMs": "\(serialPingAfterMs)",
        "serial.silenceMs": "\(serialSilenceMs)",
        "serial.decideMs": "\(serialDecideMs)",
        "serial.lingerMs": "\(serialLingerMs)",
        "serial.knockMagic": serialKnockMagic,
        "serial.knockAttempts": "\(serialKnockAttempts)",
        "serial.knockGapMs": "\(serialKnockGapMs)",
        "serial.knockHoldMs": "\(serialKnockHoldMs)",
        "serial.knockDialupUuid": serialKnockDialupUUID,
        "serial.knockDialupWaitMs": "\(serialKnockDialupWaitMs)",
        "pairing.codeDigits": "\(pairingCodeDigits)",
        "pairing.windowSeconds": "\(pairingWindowSeconds)",
        "pairing.tries": "\(pairingTries)",
        "pairing.pauseSeconds": "\(pairingPauseSeconds)",
        "auth.nonceBytes": "\(authNonceBytes)",
        "capability.autostart": capabilityAutostart,
        "capability.detachedSignature": capabilityDetachedSignature,
        "capability.files": capabilityFiles,
        "capability.checks": capabilityChecks,
        "capability.serialReset": capabilitySerialReset,
        "capability.serialDial": capabilitySerialDial,
        "capability.serialKnock": capabilitySerialKnock,
        "capability.serialKnockDialup": capabilitySerialKnockDialup,
        "capability.settings": capabilitySettings,
        "settings.maxValueBytes": "\(settingsMaxValueBytes)",
        "capability.channels": capabilityChannels,
        "stream.last": "\(streamLast)",
        "channel.firstStream": "\(channelFirstStream)",
        "channel.maxMessage": "\(channelMaxMessage)",
        "channel.credit": "\(channelCredit)",
        "channel.perLink": "\(channelPerLink)",
        "channel.startWaitMs": "\(channelStartWaitMs)",
        "channel.startRetryMs": "\(channelStartRetryMs)",
    ]
}
