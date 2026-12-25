import Foundation
import Security

/// Where the signed-in session lives between launches.
public protocol AtprotoSessionStore: Sendable {
    func read() throws -> Data?
    func write(_ data: Data?) throws
}

public struct KeychainSessionStore: AtprotoSessionStore {
    private let service: String

    public init(service: String = "no.eirikbjorndal.BetterRun.atproto") { self.service = service }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "session"]
    }

    public func read() throws -> Data? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        switch SecItemCopyMatching(request as CFDictionary, &result) {
        case errSecItemNotFound: return nil
        case errSecSuccess:
            guard let data = result as? Data else { throw AtprotoError.keychain }
            return data
        default: throw AtprotoError.keychain
        }
    }

    public func write(_ data: Data?) throws {
        guard let data else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw AtprotoError.keychain }
            return
        }
        let value: [String: Any] = [kSecValueData as String: data,
                                    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(value) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw AtprotoError.keychain }
    }
}
