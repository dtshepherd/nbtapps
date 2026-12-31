// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
import Foundation
import NBTLink
import XCTest

/// The good and deliberately broken packages every reader is held to (`headunit/tests/make_packages.py`), read
/// from the copies the Android app's tests keep, so that this reader, the agent's and the Android app's agree
/// case by case.
final class PackageCorpusTests: XCTestCase {
    static let folder = Spec.folder
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("android/app/src/test/resources/agent/packages")

    private func vectors() throws -> [String: Any] {
        let data = try Data(contentsOf: Self.folder.appendingPathComponent("vectors.json"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func entries(_ name: String) throws -> [[String: Any]] { try XCTUnwrap(vectors()[name] as? [[String: Any]]) }

    private func packageKey() throws -> Data {
        let keys = try XCTUnwrap(vectors()["keys"] as? [String: String])
        return try XCTUnwrap(Hex.decode(keys["package"] ?? "", count: 32))
    }

    private func file(_ entry: [String: Any]) -> URL { Self.folder.appendingPathComponent(entry["file"] as? String ?? "") }

    private func what(_ entry: [String: Any]) -> String { "\(entry["file"] ?? "") (\(entry["what"] ?? ""))" }

    func testEveryGoodPackageIsTakenAndReadAsTheCorpusSays() throws {
        let good = try entries("good")
        XCTAssertGreaterThanOrEqual(good.count, 21, "the corpus looks cut short")
        let key = try packageKey()
        for entry in good {
            let verified: VerifiedPackage
            do {
                verified = try PackageArchive.verify(file: file(entry), trustedKeys: [key])
            } catch {
                XCTFail("\(what(entry)): \(error)")
                continue
            }
            XCTAssertEqual(verified.manifest.id, entry["id"] as? String, what(entry))
            XCTAssertEqual(verified.manifest.version, entry["version"] as? String, what(entry))
            XCTAssertEqual(verified.manifest.name, entry["name"] as? String, what(entry))
            XCTAssertEqual(verified.sha256, entry["sha256"] as? String, what(entry))
            XCTAssertEqual(verified.size, (entry["size"] as? NSNumber)?.int64Value, what(entry))
            XCTAssertEqual(verified.manifestSha256, entry["manifestSha256"] as? String, what(entry))
            XCTAssertEqual(verified.manifest.flags, entry["flags"] as? [String], what(entry))
            XCTAssertEqual(Hex.encode(verified.signature), entry["signature"] as? String, what(entry))
            XCTAssertEqual(Hex.encode(verified.key), entry["key"] as? String, what(entry))
            XCTAssertFalse(verified.manifest.laterFormat, what(entry))
        }
    }

    func testEveryBrokenPackageIsRefusedWithTheAgentsCodeButOneTheAppTakes() throws {
        let bad = try entries("bad")
        XCTAssertGreaterThanOrEqual(bad.count, 71, "the corpus looks cut short")
        let key = try packageKey()
        let taken = bad.filter { $0["app"] != nil }
        XCTAssertGreaterThanOrEqual(taken.filter { $0["app"] as? String == "no-settings" }.count, 50)
        XCTAssertGreaterThanOrEqual(taken.filter { $0["app"] as? String == "later-format" }.count, 6)
        let hello = try XCTUnwrap(entries("good").first { $0["file"] as? String == "good/org.nbtapp.hello-1.2.0.nbtpkg" })
        let helloFlags = try XCTUnwrap(hello["flags"] as? [String])

        for entry in bad where entry["app"] == nil {
            do {
                _ = try PackageArchive.verify(file: file(entry), trustedKeys: [key])
                XCTFail("\(what(entry)) was accepted")
            } catch let error as PackageFormatError {
                XCTAssertEqual(error.code, entry["code"] as? String, "\(what(entry)): \(error.message)")
            } catch {
                XCTFail("\(what(entry)): \(error)")
            }
        }
        for entry in taken {
            let manifest: PackageManifest
            do {
                manifest = try PackageArchive.verify(file: file(entry), trustedKeys: [key]).manifest
            } catch {
                XCTFail("\(what(entry)): \(error)")
                continue
            }
            XCTAssertEqual(manifest.id, "org.nbtapp.hello", what(entry))
            switch entry["app"] as? String {
            case "no-settings":
                XCTAssertNil(manifest.settings, what(entry))
                XCTAssertFalse(manifest.laterFormat, what(entry))
            case "no-channels":
                XCTAssertTrue(manifest.channels.isEmpty, what(entry))
                XCTAssertFalse(manifest.laterFormat, what(entry))
            case "later-format":
                XCTAssertTrue(manifest.laterFormat, what(entry))
                let starts = manifest.channels.contains { $0.program != nil } ? ["starts-program"] : []
                XCTAssertEqual(manifest.flags, helloFlags + starts, what(entry))
            default:
                XCTFail("\(what(entry)): app is \(entry["app"] ?? "")")
            }
        }
    }

    func testWhatTheAgentTakesAndThePackageToolRefusesIsTaken() throws {
        let skipped = try entries("skipped")
        XCTAssertGreaterThanOrEqual(skipped.count, 4)
        let key = try packageKey()
        for entry in skipped {
            let manifest = try PackageArchive.verify(file: file(entry), trustedKeys: [key]).manifest
            XCTAssertFalse(manifest.laterFormat, what(entry))
            switch entry["names"] as? String {
            case "requires.app": XCTAssertEqual(manifest.requires, PackageRequirements(agent: nil, app: ">=0.8.0"), what(entry))
            case "channels": XCTAssertEqual(manifest.channels.map(\.name), ["echo"], what(entry))
            case "logs[1].path":
                XCTAssertEqual(manifest.logs.count, 2, what(entry))
                XCTAssertEqual(manifest.logs.first, "${data}/hello.log", what(entry))
            default: XCTFail("\(what(entry)) names \(entry["names"] ?? "")")
            }
        }
    }

    func testADetachedSignatureIsCheckedInPlaceOfTheArchivesOwn() throws {
        let detached = try entries("detached")
        XCTAssertGreaterThanOrEqual(detached.count, 7)
        let key = try packageKey()
        for entry in detached {
            let signature = try XCTUnwrap(Hex.decode(entry["signature"] as? String ?? ""))
            var outcome = ""
            do {
                let verified = try PackageArchive.verify(file: file(entry), trustedKeys: [key], detachedSignature: signature)
                XCTAssertEqual(verified.signature, signature, what(entry))
                XCTAssertEqual(verified.key, key, what(entry))
            } catch let error as PackageFormatError {
                outcome = error.code
            }
            XCTAssertEqual(outcome, entry["code"] as? String, what(entry))
        }
    }

    func testLogPathsReadAsTheSpecSays() throws {
        var cases = 0
        for line in try Spec.lines("log-paths.vectors") {
            let text = line.components(separatedBy: "  #")[0]
            guard let space = text.firstIndex(of: " ") else { continue }
            let verdict = String(text[..<space])
            var bytes = [UInt8]()
            var rest = Array(text[text.index(after: space)...].utf8)[...]
            while let byte = rest.first {
                if byte == 0x25, rest.count >= 3, let value = UInt8(String(decoding: rest.dropFirst().prefix(2), as: UTF8.self), radix: 16) {
                    bytes.append(value)
                    rest = rest.dropFirst(3)
                } else {
                    bytes.append(byte)
                    rest = rest.dropFirst()
                }
            }
            // A path that is not UTF-8 never reaches the rule: the JSON profile refuses the manifest first.
            guard let path = String(bytes: bytes, encoding: .utf8) else { continue }
            cases += 1
            switch verdict {
            case "ok", "skip": XCTAssertTrue(ManifestParser.isLogPath(path), line)
            case "bad": XCTAssertFalse(ManifestParser.isLogPath(path), line)
            default: XCTFail("unknown verdict: \(line)")
            }
        }
        XCTAssertGreaterThan(cases, 40)
    }

    func testVersionsOrderAndRangesMatchAsSemverSays() {
        let ordered = ["1.0.0-alpha", "1.0.0-alpha.1", "1.0.0-alpha.beta", "1.0.0-beta", "1.0.0-beta.2", "1.0.0-beta.11", "1.0.0-rc.1", "1.0.0", "1.0.1", "1.1.0", "2.0.0"]
        let parsed = ordered.compactMap { SemVer($0) }
        XCTAssertEqual(parsed.count, ordered.count)
        XCTAssertEqual(parsed.sorted(), parsed)
        for bad in ["1.0", "01.0.0", "1.0.0-", "1.0.0+", "1.0.0 ", "v1.0.0", "1234567890.0.0", ""] {
            XCTAssertNil(SemVer(bad), bad)
        }
        XCTAssertEqual(SemVer("1.2.3+build.5"), SemVer("1.2.3"))
        XCTAssertTrue(VersionRange.matches("2.5.0", range: ">=2.0.0 <3.0.0"))
        XCTAssertFalse(VersionRange.matches("3.0.0", range: ">=2.0.0 <3.0.0"))
        XCTAssertTrue(VersionRange.matches("1.0.0", range: nil))
        XCTAssertTrue(VersionRange.matches("1.0.0", range: "1.0.0"))
        XCTAssertFalse(VersionRange.matches("1.0.0", range: ">=1.0.0  <2.0.0"))
        XCTAssertFalse(VersionRange.matches("nope", range: nil))
    }
}
