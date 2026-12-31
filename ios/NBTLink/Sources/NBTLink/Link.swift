// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
import Foundation

/// A reliable, ordered stream of bytes to a head unit: TCP, an accessory session, or a pipe in a test. Framing,
/// messages and the client sit above this and never learn which it is.
public protocol Link: AnyObject, Sendable {
    /// What carries the link, for logs and the screen: `tcp`, `serial`, `local`.
    var kind: String { get }

    /// Whether the magic bytes have gone out on this link already, written by whoever opened it.
    var magicSent: Bool { get }

    /// The next bytes, as soon as any arrive; nil once the other side has closed.
    ///
    /// - Throws: when the link fails, or `close()` ends it.
    func read() async throws -> Data?

    /// Returns once the link has taken all of `data`. Calls are made one at a time.
    func write(_ data: Data) async throws

    /// Ends the link. A read or a write that waits on it fails. Safe to call twice, and from any thread.
    func close()
}

public extension Link {
    var magicSent: Bool { false }
}

public enum LinkKind {
    /// A Bluetooth serial link, which gets smaller frames and a keep-alive: see `AgentSession`.
    public static let serial = "serial"
    public static let tcp = "tcp"
    public static let local = "local"
}

/// The link ended, or was never usable. The message is shown to the user.
public struct LinkClosedError: Error, LocalizedError, CustomStringConvertible {
    public let reason: String
    public init(_ reason: String) { self.reason = reason }
    public var description: String { reason }
    public var errorDescription: String? { reason }
}

/// The other side answered a request with an error. `code` is from the protocol's fixed list. `error` is the whole
/// error object as it came, for an error that says more than its code and message, as `invalid` does with its `keys`.
public struct RemoteError: Error, LocalizedError, CustomStringConvertible {
    public let code: String
    public let message: String
    public let error: JSONObject
    public var description: String { "\(code): \(message)" }
    public var errorDescription: String? { description }
}

/// The other side is not an agent this app can talk to, or sent an answer it cannot read.
public struct ProtocolError: Error, LocalizedError, CustomStringConvertible {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
    public var errorDescription: String? { message }
}

/// Why a link is ended that was silent for longer than the other side allows: for the user, who connects again.
public let wentSilentText = "The link was silent for too long, and the head unit has let it go. Connect again."

/// Milliseconds on a clock that is never set back and that goes on while the phone sleeps.
public func continuousMillis() -> Int64 {
    Int64(clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1_000_000)
}

/// Two ends of a link inside one process, for tests: what one writes the other reads.
public final class PipeLink: Link, @unchecked Sendable {
    public let kind: String
    private let lock = NSLock()
    private var pending = [Data]()
    private var waiter: CheckedContinuation<Data?, Error>?
    private var closed = false
    private var peerClosed = false
    private weak var other: PipeLink?
    private var strongOther: PipeLink?

    private init(kind: String) { self.kind = kind }

    public static func pair(kind: String = LinkKind.serial) -> (PipeLink, PipeLink) {
        let a = PipeLink(kind: kind)
        let b = PipeLink(kind: kind)
        a.strongOther = b
        b.other = a
        return (a, b)
    }

    private var far: PipeLink? { strongOther ?? other }

    public func read() async throws -> Data? {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if closed {
                lock.unlock()
                continuation.resume(throwing: LinkClosedError("closed"))
            } else if !pending.isEmpty {
                let data = pending.removeFirst()
                lock.unlock()
                continuation.resume(returning: data)
            } else if peerClosed {
                lock.unlock()
                continuation.resume(returning: nil)
            } else {
                waiter = continuation
                lock.unlock()
            }
        }
    }

    public func write(_ data: Data) async throws {
        let isClosed = lock.withLock { closed }
        if isClosed { throw LinkClosedError("closed") }
        far?.deliver(data)
    }

    private func deliver(_ data: Data?) {
        lock.lock()
        if closed {
            lock.unlock()
            return
        }
        if let data {
            if let waiting = waiter {
                waiter = nil
                lock.unlock()
                waiting.resume(returning: data)
                return
            }
            pending.append(data)
        } else {
            peerClosed = true
            if let waiting = waiter {
                waiter = nil
                lock.unlock()
                waiting.resume(returning: nil)
                return
            }
        }
        lock.unlock()
    }

    public func close() {
        lock.lock()
        if closed {
            lock.unlock()
            return
        }
        closed = true
        let waiting = waiter
        waiter = nil
        lock.unlock()
        waiting?.resume(throwing: LinkClosedError("closed"))
        far?.deliver(nil)
    }
}
