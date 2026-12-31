// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
import Foundation
import zlib

/// One frame of the phone and agent protocol.
public struct Frame: Equatable, Sendable {
    public var type: Int
    public var flags: Int
    public var stream: Int
    public var payload: Data

    public init(type: Int, flags: Int, stream: Int, payload: Data) {
        self.type = type
        self.flags = flags
        self.stream = stream
        self.payload = payload
    }

    /// The last DATA frame of its stream.
    public var last: Bool { flags & FrameCodec.flagLast != 0 }
}

/// The bytes are not a frame of this protocol. The link is closed over it; there is no resync.
public struct FrameError: Error, CustomStringConvertible {
    public let description: String
}

/// Frames as the plan document's "Framing" section sets them. Integers are little-endian:
///
///     u8  type      1 = MSG (UTF-8 JSON), 2 = DATA (binary)
///     u8  flags     bit 0: reserved for a compressed payload; bit 1: last DATA frame of its stream
///     u16 stream    0 for MSG; for DATA, the stream its blob.fetch, files.fetch or channel.open reply named
///     u32 length    payload bytes, at most 65,536 or the lower maxFrame from hello
///         payload
///     u32 check     CRC32 over the header and the payload
///
/// The agent's `agent/frame.cpp` is the other implementation, and `headunit/spec/protocol/frames.vectors` holds the
/// frames both must agree on.
public enum FrameCodec {
    public static let headerBytes = 8
    public static let checkBytes = 4
    public static let typeMsg = 1
    public static let typeData = 2
    public static let flagCompressed = 1
    public static let flagLast = 2

    /// `NBTL`: what the side that dialled sends before its first frame.
    public static let magic = Data([0x4E, 0x42, 0x54, 0x4C])

    public static func encode(type: Int, flags: Int, stream: Int, payload: Data) -> Data {
        var out = Data(capacity: headerBytes + payload.count + checkBytes)
        out.append(UInt8(type))
        out.append(UInt8(flags))
        out.append(UInt8(stream & 0xFF))
        out.append(UInt8(stream >> 8 & 0xFF))
        append32(UInt32(payload.count), to: &out)
        out.append(payload)
        append32(crc(out), to: &out)
        return out
    }

    static func crc(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { buffer in
            UInt32(truncatingIfNeeded: crc32(0, buffer.bindMemory(to: Bytef.self).baseAddress, uInt(buffer.count)))
        }
    }

    private static func append32(_ value: UInt32, to out: inout Data) {
        for shift in stride(from: 0, to: 32, by: 8) { out.append(UInt8(value >> UInt32(shift) & 0xFF)) }
    }
}

/// Turns a stream of bytes, cut anywhere, back into frames.
public struct FrameDecoder {
    /// The largest payload accepted: 65,536, or the lower `maxFrame` once `hello` has set it.
    public var maxPayload = ProtocolConstants.frameMaxPayload

    private var buffer = Data()
    private var failed = false

    public init() {}

    public mutating func feed<Bytes: Sequence>(_ bytes: Bytes) where Bytes.Element == UInt8 {
        if !failed { buffer.append(contentsOf: bytes) }
    }

    /// The next whole frame, or nil if more bytes are needed first.
    ///
    /// - Throws: `FrameError` if the bytes are not a frame. Every later call throws too.
    public mutating func next() throws -> Frame? {
        if failed { throw FrameError(description: "the link has already failed") }
        guard buffer.count >= FrameCodec.headerBytes else { return nil }
        let head = [UInt8](buffer.prefix(FrameCodec.headerBytes))
        let type = Int(head[0])
        let flags = Int(head[1])
        let stream = Int(head[2]) | Int(head[3]) << 8
        let length = Int(head[4]) | Int(head[5]) << 8 | Int(head[6]) << 16 | Int(head[7]) << 24

        // The header is judged before its payload is waited for, so a wrong length is refused at once and never
        // buffered.
        var why: String?
        if type != FrameCodec.typeMsg && type != FrameCodec.typeData {
            why = "unknown frame type \(type)"
        } else if flags & FrameCodec.flagCompressed != 0 {
            why = "a compressed payload, which this version does not have"
        } else if flags & ~(FrameCodec.flagCompressed | FrameCodec.flagLast) != 0 {
            why = "unknown frame flags \(flags)"
        } else if type == FrameCodec.typeMsg && flags != 0 {
            why = "a MSG frame with flags"
        } else if type == FrameCodec.typeMsg && stream != 0 {
            why = "a MSG frame with a stream number"
        } else if type == FrameCodec.typeData && stream == 0 {
            why = "a DATA frame with no stream number"
        } else if length > maxPayload {
            why = "a frame of \(length) bytes; the limit is \(maxPayload)"
        }
        if let why { throw fail(why) }

        let body = FrameCodec.headerBytes + length
        guard buffer.count >= body + FrameCodec.checkBytes else { return nil }
        let whole = Data(buffer.prefix(body + FrameCodec.checkBytes))
        let check = whole.suffix(FrameCodec.checkBytes).enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << UInt32(8 * $1.offset) }
        guard FrameCodec.crc(whole.prefix(body)) == check else { throw fail("a frame whose check value is wrong") }
        buffer = Data(buffer.dropFirst(body + FrameCodec.checkBytes))
        return Frame(type: type, flags: flags, stream: stream, payload: Data(whole[FrameCodec.headerBytes..<body]))
    }

    private mutating func fail(_ why: String) -> FrameError {
        failed = true
        buffer = Data()
        return FrameError(description: why)
    }
}
