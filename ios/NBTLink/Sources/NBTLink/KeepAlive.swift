// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)

/// When a quiet link is pinged and when it is given up, as `spec/protocol/constants.txt` sets it for a serial link.
/// The agent follows the same rule from its side (`Agent::keepAlive`).
///
///  - With nothing heard for `pingAfterMs`, a `ping` goes out, and another each time as long passes with nothing
///    heard still.
///  - With nothing heard for `silenceMs`, the link is ended. Its pings have gone out by then, unless this side was
///    held up: the phone slept, or its process was suspended. Then none goes out late.
///  - Anything that arrives counts as heard, not only the answer to a ping.
///
/// It holds no clock and sends nothing: `step` is told the time and says what is due.
public struct KeepAlive {
    public enum Step: Equatable {
        /// Nothing is due for `millis`.
        case wait(Int64)
        /// Send a `ping` now.
        case ping
        /// End the link: nothing has been heard for `silentMs`. `pinged`: the pings went out, and none was answered.
        case close(silentMs: Int64, pinged: Bool)
    }

    private let pingAfterMs: Int64
    private let silenceMs: Int64
    private var heardMs: Int64
    private var pingedMs: Int64
    private var pings: Int64 = 0

    public init(pingAfterMs: Int64, silenceMs: Int64, startMs: Int64) {
        self.pingAfterMs = pingAfterMs
        self.silenceMs = silenceMs
        heardMs = startMs
        pingedMs = startMs
    }

    /// What is due at `nowMs`, on a link where bytes last arrived at `lastHeardMs`. A `.ping` counts as sent.
    public mutating func step(nowMs: Int64, lastHeardMs: Int64) -> Step {
        if lastHeardMs > heardMs {
            heardMs = lastHeardMs
            pings = 0
        }
        let silent = nowMs - heardMs
        if silent >= silenceMs { return .close(silentMs: silent, pinged: pings >= silenceMs / pingAfterMs - 1) }
        let wait = max(pingAfterMs - silent, pingAfterMs - (nowMs - pingedMs))
        if wait > 0 { return .wait(min(wait, silenceMs - silent)) }
        pingedMs = nowMs
        pings += 1
        return .ping
    }
}
