import Foundation
import Security

public enum KeychainVaultError: Error, Equatable, Sendable {
    case operationFailed(Int32)
    case invalidRecord
}

public struct KeychainVault: SessionVault {
    private let service: String
    private let keychainPath: String

    public init(service: String) {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Keychains/login.keychain-db")
        self.init(service: service, keychain: url)
    }

    init(service: String, keychain: URL) {
        self.service = service
        keychainPath = keychain.path
    }

    public func all() throws -> [Session] {
        let keychain = try loginKeychain()
        var query = search(in: keychain)
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        query[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        try check(status)
        guard let records = result as? [[String: Any]] else {
            throw KeychainVaultError.invalidRecord
        }
        return try records.map { record in
            guard let id = record[kSecAttrAccount as String] as? String else {
                throw KeychainVaultError.invalidRecord
            }
            var item = search(in: keychain, id: id)
            item[kSecReturnData as String] = true
            var value: CFTypeRef?
            try check(SecItemCopyMatching(item as CFDictionary, &value))
            guard let data = value as? Data,
                  let session = try? Session(data: data), session.id == id else {
                throw KeychainVaultError.invalidRecord
            }
            return session
        }
    }

    public func save(_ session: Session) throws {
        let keychain = try loginKeychain()
        let attributes = [kSecValueData as String: session.data]
        var item = identityQuery(id: session.id)
        item[kSecUseKeychain as String] = keychain
        item[kSecValueData as String] = session.data

        let status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            try check(SecItemUpdate(search(in: keychain, id: session.id) as CFDictionary,
                                    attributes as CFDictionary))
        } else {
            try check(status)
        }
    }

    public func remove(id: String) throws {
        let query = search(in: try loginKeychain(), id: id)
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private func search(in keychain: SecKeychain, id: String? = nil) -> [String: Any] {
        var query = identityQuery(id: id)
        query[kSecMatchSearchList as String] = [keychain]
        return query
    }

    private func identityQuery(id: String?) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service
        ]
        if let id { query[kSecAttrAccount as String] = id }
        return query
    }

    // The local file-based login keychain supports ad-hoc builds and local item ACLs.
    private func loginKeychain() throws -> SecKeychain {
        var keychain: SecKeychain?
        try check(SecKeychainOpen(keychainPath, &keychain))
        guard let keychain else { throw KeychainVaultError.invalidRecord }
        return keychain
    }

    private func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            throw KeychainVaultError.operationFailed(status)
        }
    }
}
