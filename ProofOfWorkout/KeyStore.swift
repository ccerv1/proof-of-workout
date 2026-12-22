import Foundation
import Security

/// The 16-byte key that lets this iPhone read the ring. It never leaves the
/// device: not in exports, backups or iCloud Keychain.
enum KeyStore {
    private static let query: [CFString: Any] = [
        kSecClass: kSecClassGenericPassword,
        kSecAttrService: "ring-key",
        kSecAttrAccount: "default",
    ]

    struct Failure: LocalizedError {
        let status: OSStatus
        var errorDescription: String? { "The iPhone's Keychain is not available (\(status))." }
    }

    /// Returns nil only when there really is no key. Any other problem throws, so
    /// a locked Keychain can never lead to a second key replacing the first.
    static func load() throws -> [UInt8]? {
        var request = query
        request[kSecReturnData] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data, data.count == 16 else {
            throw Failure(status: status)
        }
        return [UInt8](data)
    }

    /// Reuses an existing key, because a ring may already have accepted it.
    static func loadOrCreate() throws -> [UInt8] {
        if let key = try load() { return key }
        var key = [UInt8](repeating: 0, count: 16)
        let random = SecRandomCopyBytes(kSecRandomDefault, key.count, &key)
        guard random == errSecSuccess else { throw Failure(status: random) }
        var item = query
        item[kSecValueData] = Data(key)
        item[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failure(status: status) }
        return key
    }
}
