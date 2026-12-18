import Foundation
import Security

/// Secure key-value storage for provider credentials.
public protocol SecretStore: AnyObject, Sendable {
    func string(forKey key: String) -> String?
    func setString(_ value: String?, forKey key: String) throws
}

public enum SecretStoreError: Error, Equatable, Sendable {
    case keychain(OSStatus)
}

/// Production macOS Keychain-backed secret store.
public final class KeychainSecretStore: SecretStore, @unchecked Sendable {
    public static let defaultService = "com.aimeter.secrets"

    private let service: String

    public init(service: String = KeychainSecretStore.defaultService) {
        self.service = service
    }

    public func string(forKey key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func setString(_ value: String?, forKey key: String) throws {
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]

        if let value {
            let data = Data(value.utf8)
            let updateStatus = SecItemUpdate(
                baseQuery as CFDictionary,
                [kSecValueData as String: data] as CFDictionary
            )
            if updateStatus == errSecItemNotFound {
                var addQuery = baseQuery
                addQuery[kSecValueData as String] = data
                addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
                let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
                guard addStatus == errSecSuccess else {
                    throw SecretStoreError.keychain(addStatus)
                }
            } else if updateStatus != errSecSuccess {
                throw SecretStoreError.keychain(updateStatus)
            }
        } else {
            let deleteStatus = SecItemDelete(baseQuery as CFDictionary)
            guard deleteStatus == errSecSuccess || deleteStatus == errSecItemNotFound else {
                throw SecretStoreError.keychain(deleteStatus)
            }
        }
    }
}

/// Thread-safe in-memory secret store for tests and previews.
public final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var secrets: [String: String]

    public init(secrets: [String: String] = [:]) {
        self.secrets = secrets
    }

    public func string(forKey key: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return secrets[key]
    }

    public func setString(_ value: String?, forKey key: String) throws {
        lock.lock()
        defer { lock.unlock() }
        secrets[key] = value
    }
}
