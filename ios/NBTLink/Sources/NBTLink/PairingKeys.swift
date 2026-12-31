// SPDX-License-Identifier: LicenseRef-PolyForm-Strict-1.0.0
// Required Notice: Copyright (c) 2026 Tom Pryor - NBTApps (https://github.com/tom-pryor/nbtapps)
import CryptoKit
import Foundation
import Security

/// The pairing keys head units have issued to this phone: one to a head unit, filed under the id its agent gives in
/// `hello`. A key is 32 bytes that the agent made when the user typed the code from the car's screen into the app
/// (`pairing.issue`), and it is what `auth` proves on every link after that.
///
/// All that is asked of a key is an HMAC-SHA256 under it, which is all `auth` needs.
public protocol PairingKeys: Sendable {
    func has(_ headUnitId: String) throws -> Bool
    /// Keeps `key` for `headUnitId` in place of any it had.
    func put(_ headUnitId: String, key: Data) throws
    /// Does nothing if there is none.
    func remove(_ headUnitId: String) throws
    /// HMAC-SHA256 of `message` under the key of `headUnitId`, or nil if it has none.
    func mac(_ headUnitId: String, message: Data) throws -> Data?
}

public enum PairingKey {
    public static let bytes = 32

    public static func mac(key: Data, message: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: key)))
    }
}

/// The place the keys are kept failed.
public struct KeyStoreError: Error, LocalizedError {
    public let status: OSStatus
    public var errorDescription: String? { "The phone's key store failed (\(status))" }
}

/// The keys in the keychain, as generic passwords of this app that stay on this device: they are in no backup that
/// another device restores, and are readable once the phone has been unlocked after a start. Unlike the Android
/// Keystore's, a keychain item can be read back by the app that owns it; nothing here does.
public struct KeychainPairingKeys: PairingKeys {
    private let service: String

    public init(service: String = "com.nbtapps.store.pairing") { self.service = service }

    private func query(_ headUnitId: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: headUnitId]
    }

    private func key(_ headUnitId: String) throws -> Data? {
        var find = query(headUnitId)
        find[kSecReturnData as String] = true
        find[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: CFTypeRef?
        let status = SecItemCopyMatching(find as CFDictionary, &found)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeyStoreError(status: status) }
        return found as? Data
    }

    public func has(_ headUnitId: String) throws -> Bool { try key(headUnitId) != nil }

    public func put(_ headUnitId: String, key: Data) throws {
        precondition(key.count == PairingKey.bytes, "a pairing key is \(PairingKey.bytes) bytes")
        try remove(headUnitId)
        var add = query(headUnitId)
        add[kSecValueData as String] = key
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeyStoreError(status: status) }
    }

    public func remove(_ headUnitId: String) throws {
        let status = SecItemDelete(query(headUnitId) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeyStoreError(status: status) }
    }

    public func mac(_ headUnitId: String, message: Data) throws -> Data? {
        try key(headUnitId).map { PairingKey.mac(key: $0, message: message) }
    }
}

/// The keys in memory, and in a file when one is named: for tests and the `nbtprobe` tool, never for the app. The file
/// holds the keys as they are.
public final class PlainPairingKeys: PairingKeys, @unchecked Sendable {
    private let lock = NSLock()
    private var keys = [String: Data]()
    private let file: URL?

    public init(file: URL? = nil) {
        self.file = file
        if let file, let data = try? Data(contentsOf: file), let object = try? JSON.parseObject(data) {
            for member in object.members {
                if let text = member.value.string, let key = Hex.decode(text, count: PairingKey.bytes) { keys[member.key] = key }
            }
        }
    }

    public func has(_ headUnitId: String) -> Bool { lock.withLock { keys[headUnitId] != nil } }

    public func put(_ headUnitId: String, key: Data) throws {
        lock.withLock { keys[headUnitId] = key }
        try save()
    }

    public func remove(_ headUnitId: String) throws {
        lock.withLock { keys[headUnitId] = nil }
        try save()
    }

    public func mac(_ headUnitId: String, message: Data) -> Data? {
        lock.withLock { keys[headUnitId] }.map { PairingKey.mac(key: $0, message: message) }
    }

    private func save() throws {
        guard let file else { return }
        let all = lock.withLock { keys }
        let object = JSONObject(all.sorted { $0.key < $1.key }.map { ($0.key, JSONValue.string(Hex.encode($0.value))) })
        try JSON.encode(object).write(to: file, options: [.atomic])
    }
}
