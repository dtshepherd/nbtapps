// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
#if os(iOS) && canImport(ExternalAccessory)
import ExternalAccessory
import Foundation

/// A session with an accessory under the External Accessory framework (iAP2), as a link. Experimental, and untried on
/// a car.
///
/// iOS gives an app no way to open a Bluetooth serial (RFCOMM) link to a service UUID, which is how the agent is
/// reached from Android. The one stream of bytes over classic Bluetooth that iOS offers an app is this: a session with
/// an accessory that says, in its iAP2 identification, that it speaks a protocol the app lists under
/// `UISupportedExternalAccessoryProtocols` in its Info.plist. A head unit is such an accessory, but the agent does not
/// take such sessions today: whatever answers a session opened here is the head unit's own software, not the agent.
/// The class is here so that the app can show which accessories and protocols a car offers, and so that a link is
/// ready on the day the agent has an end for it. It keeps to a serial link's frame size and keep-alive.
public final class AccessoryLink: NSObject, Link, StreamDelegate, @unchecked Sendable {
    public let kind = LinkKind.serial
    private let session: EASession
    private let input: InputStream
    private let output: OutputStream
    private let lock = NSLock()
    private var received = Data()
    private var readWaiter: CheckedContinuation<Data?, Error>?
    private var unsent = Data()
    private var writeWaiter: CheckedContinuation<Void, Error>?
    private var ended = false
    private var failure: Error?

    /// Opens a session with `accessory` for `protocolString`, which the accessory must list and the app's Info.plist too.
    public init(accessory: EAAccessory, protocolString: String) throws {
        guard let session = EASession(accessory: accessory, forProtocol: protocolString),
              let input = session.inputStream, let output = session.outputStream
        else { throw LinkClosedError("The accessory took no session for \(protocolString)") }
        self.session = session
        self.input = input
        self.output = output
        super.init()
        for stream in [input, output] as [Stream] {
            stream.delegate = self
            stream.schedule(in: .main, forMode: .common)
            stream.open()
        }
    }

    public func read() async throws -> Data? {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if !received.isEmpty {
                let data = received
                received = Data()
                lock.unlock()
                continuation.resume(returning: data)
            } else if let failure {
                lock.unlock()
                continuation.resume(throwing: failure)
            } else if ended {
                lock.unlock()
                continuation.resume(returning: nil)
            } else {
                readWaiter = continuation
                lock.unlock()
            }
        }
    }

    public func write(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            lock.lock()
            if ended || failure != nil {
                let error = failure ?? LinkClosedError("closed")
                lock.unlock()
                continuation.resume(throwing: error)
                return
            }
            unsent.append(data)
            writeWaiter = continuation
            lock.unlock()
            DispatchQueue.main.async { self.pump() }
        }
    }

    public func close() {
        DispatchQueue.main.async { self.finish(error: LinkClosedError("closed")) }
    }

    public func stream(_ stream: Stream, handle event: Stream.Event) {
        switch event {
        case .hasBytesAvailable:
            var buffer = [UInt8](repeating: 0, count: 4096)
            while input.hasBytesAvailable {
                let count = input.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                lock.lock()
                received.append(contentsOf: buffer[0..<count])
                let waiter = readWaiter
                var data: Data?
                if waiter != nil {
                    readWaiter = nil
                    data = received
                    received = Data()
                }
                lock.unlock()
                if let data { waiter?.resume(returning: data) }
            }
        case .hasSpaceAvailable: pump()
        case .endEncountered: finish(error: nil)
        case .errorOccurred: finish(error: stream.streamError ?? LinkClosedError("The accessory's session failed"))
        default: break
        }
    }

    /// Writes what the stream takes of what is unsent. On the main thread.
    private func pump() {
        lock.lock()
        while !unsent.isEmpty && output.hasSpaceAvailable {
            let count = unsent.withUnsafeBytes { output.write($0.bindMemory(to: UInt8.self).baseAddress!, maxLength: $0.count) }
            if count <= 0 { break }
            unsent.removeFirst(count)
        }
        let waiter = unsent.isEmpty ? writeWaiter : nil
        if waiter != nil { writeWaiter = nil }
        lock.unlock()
        waiter?.resume()
    }

    /// Ends the session. On the main thread.
    private func finish(error: Error?) {
        lock.lock()
        if ended {
            lock.unlock()
            return
        }
        ended = true
        failure = error
        let (reader, writer) = (readWaiter, writeWaiter)
        readWaiter = nil
        writeWaiter = nil
        lock.unlock()
        for stream in [input, output] as [Stream] {
            stream.close()
            stream.remove(from: .main, forMode: .common)
            stream.delegate = nil
        }
        if let error {
            reader?.resume(throwing: error)
        } else {
            reader?.resume(returning: nil)
        }
        writer?.resume(throwing: error ?? LinkClosedError("closed"))
    }
}
#endif
