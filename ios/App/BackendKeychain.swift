import Foundation
import Security
import RunSync

struct BackendKeychain {
    struct Credential: Codable, Sendable {
        let origin: URL
        let session: BackendSession
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "no.eirikbjorndal.BetterRun.backend",
         kSecAttrAccount as String: "device-session"]
    }

    func read() throws -> Credential? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw BackendIssue.storage }
        return try JSONDecoder().decode(Credential.self, from: data)
    }

    func replace(_ credential: Credential?) throws {
        guard let credential else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw BackendIssue.storage }
            return
        }
        let value = [kSecValueData as String: try JSONEncoder().encode(credential),
                     kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly] as [String: Any]
        switch SecItemUpdate(query as CFDictionary, value as CFDictionary) {
        case errSecSuccess:
            return
        case errSecItemNotFound:
            guard SecItemAdd(query.merging(value, uniquingKeysWith: { _, value in value }) as CFDictionary, nil) == errSecSuccess else {
                throw BackendIssue.storage
            }
        default:
            throw BackendIssue.storage
        }
    }
}
