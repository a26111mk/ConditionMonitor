import Foundation
import Security

protocol NameTagTokenVault {
    func read() throws -> String?
    func write(_ token: String) throws
    func delete() throws
}

struct KeychainNameTagTokenVault: NameTagTokenVault {
    private let service = "ConditionMonitor.NameTag"
    private let account = "wifi-auth-token"

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    func read() throws -> String? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let token = String(data: data, encoding: .utf8) else {
            throw TokenVaultError.unavailable
        }
        return token
    }

    func write(_ token: String) throws {
        if token.isEmpty { try delete(); return }
        let data = Data(token.utf8)
        let status = SecItemUpdate(query as CFDictionary,
                                   [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
                throw TokenVaultError.unavailable
            }
        } else if status != errSecSuccess {
            throw TokenVaultError.unavailable
        }
    }

    func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw TokenVaultError.unavailable
        }
    }
}

enum TokenVaultError: LocalizedError {
    case unavailable
    var errorDescription: String? { "認証トークンをKeychainに保存・読み取りできません。" }
}
