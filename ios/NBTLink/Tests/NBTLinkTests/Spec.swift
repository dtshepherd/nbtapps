// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
import Foundation
import NBTLink
import XCTest

/// The files of `headunit/spec`, which every implementation of the protocol is held to: read where they are, in this
/// checkout, so there is no copy to fall behind.
enum Spec {
    static let folder = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("headunit/spec")

    /// The lines of `name` that say something: not empty, and no comment.
    static func lines(_ name: String) throws -> [String] {
        try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            .filter { !$0.hasPrefix("#") }
    }

    static func hex(_ text: Substring) -> Data {
        if text == "-" { return Data() }
        guard let data = Hex.decode(String(text)) else { fatalError("not hex: \(text)") }
        return data
    }
}

/// Requests to `peer` that are expected to be refused with `code`.
func assertRefused(_ code: String, file: StaticString = #filePath, line: UInt = #line, _ body: () async throws -> Void) async {
    do {
        try await body()
        XCTFail("not refused", file: file, line: line)
    } catch let error as RemoteError {
        XCTAssertEqual(error.code, code, file: file, line: line)
    } catch {
        XCTFail("\(error)", file: file, line: line)
    }
}
