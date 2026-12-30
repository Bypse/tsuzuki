import Foundation
import Security

/// Stores server sign-ins. Readable after the first unlock, so background refresh can use them.
enum Keychain {
    private static func query(_ key: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "app.tsuzuki", kSecAttrAccount: key]
    }

    @discardableResult
    static func set<T: Encodable>(_ value: T, for key: String) -> Bool {
        guard let data = try? JSONEncoder().encode(value) else { return false }
        SecItemDelete(query(key) as CFDictionary)
        var item = query(key)
        item[kSecValueData] = data
        item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func get<T: Decodable>(_ type: T.Type, for key: String) -> T? {
        var item = query(key)
        item[kSecReturnData] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func remove(_ key: String) { SecItemDelete(query(key) as CFDictionary) }
}
