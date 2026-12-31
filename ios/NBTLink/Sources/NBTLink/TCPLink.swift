// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
import Foundation
import Network

/// Plain TCP to an agent, with no encryption and no frame MAC: the link of the test bench. The agent at the other
/// end is the bench build of `nbtagent`, started with `--debug-tcp PORT` by `headunit/tools/bench.py`, which leaves
/// the port on its machine's loopback address only; the iOS Simulator reaches it as `127.0.0.1:PORT`.
///
/// The agent asks for pairing and `auth` on this link as it does on Bluetooth serial, so the app's whole path can be
/// tried on the bench; but the pairing key crosses in the clear when it is issued, and anything on the way can read
/// and change what follows. The agent's build for a head unit has no TCP link at all until authenticated TCP exists.
public final class TCPLink: Link, @unchecked Sendable {
    public let kind = LinkKind.tcp
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "nbt.tcp-link")

    private init(connection: NWConnection) { self.connection = connection }

    /// Opens a link to `host:port`, or fails after `timeout` seconds.
    public static func connect(host: String, port: UInt16, timeout: TimeInterval = 10) async throws -> TCPLink {
        guard let endpointPort = NWEndpoint.Port(rawValue: port), port != 0 else { throw LinkClosedError("\(port) is not a port") }
        let tcp = NWProtocolTCP.Options()
        // Messages are small and each waits for its answer: they must not sit in the socket to be batched.
        tcp.noDelay = true
        tcp.connectionTimeout = Int(timeout)
        let connection = NWConnection(host: NWEndpoint.Host(host), port: endpointPort, using: NWParameters(tls: nil, tcp: tcp))
        let link = TCPLink(connection: connection)
        let once = Once()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        if once.take() { continuation.resume() }
                    case .failed(let error), .waiting(let error):
                        // Waiting means no route or a refusal: the bench is there or it is not, so it is not waited for.
                        if once.take() {
                            connection.cancel()
                            continuation.resume(throwing: LinkClosedError("Couldn't reach \(host):\(port): \(error.localizedDescription)"))
                        }
                    case .cancelled:
                        if once.take() { continuation.resume(throwing: LinkClosedError("The connect was given up")) }
                    default: break
                    }
                }
                connection.start(queue: link.queue)
            }
        } onCancel: {
            connection.cancel()
        }
        connection.stateUpdateHandler = nil
        return link
    }

    public func read() async throws -> Data? {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { data, _, complete, error in
                if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else if let error {
                    continuation.resume(throwing: error)
                } else if complete {
                    continuation.resume(returning: nil)
                } else {
                    continuation.resume(returning: Data())
                }
            }
        }
    }

    public func write(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    public func close() { connection.cancel() }
}

/// True once, to whoever asks first.
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var taken = false

    func take() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if taken { return false }
        taken = true
        return true
    }
}
