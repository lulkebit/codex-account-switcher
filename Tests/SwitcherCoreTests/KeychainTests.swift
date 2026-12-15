import Foundation
import Security
import Testing
@testable import SwitcherCore

struct KeychainTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CODEX_SWITCHER_TEST_KEYCHAIN"] == "1"))
    func roundTripsTwoLargeSessionsInAPrivateKeychain() throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: folder) }

        // A private keychain outside the login/System locations is excluded from the search list
        // by Apple's StorageManager. Cleanup unlinks the temporary folder directly.
        let path = folder.appendingPathComponent("switcher-fixture.keychain")
        try #require(!path.path.contains("/login.keychain"))
        let password = Data(UUID().uuidString.utf8)
        var keychain: SecKeychain?
        let status = password.withUnsafeBytes {
            SecKeychainCreate(path.path, UInt32($0.count), $0.baseAddress, false, nil, &keychain)
        }
        try #require(status == errSecSuccess)
        try #require(keychain != nil)
        let vault = KeychainVault(service: "account-switcher.fixture", keychain: path)
        let first = try session(workspace: "first", marker: "a")
        let rotated = try session(workspace: "first", marker: "b")
        let second = try session(workspace: "second", marker: "c")

        try vault.save(first)
        try vault.save(rotated)
        try vault.save(second)
        let saved = try vault.all()
        #expect(saved.count == 2)
        #expect(saved.first { $0.id == rotated.id }?.data == rotated.data)
        #expect(saved.first { $0.id == second.id }?.data == second.data)

        try vault.remove(id: rotated.id)
        let remaining = try vault.all()
        #expect(remaining.map(\.data) == [second.data])
    }

    private func session(workspace: String, marker: String) throws -> Session {
        let claims = """
            {"email":"fixture@example.test","https://api.openai.com/auth":{"chatgpt_user_id":"test-user"}}
            """
        let payload = Data(claims.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let token = String(repeating: marker, count: 10 * 1024)
        let document = [
            "auth_mode": "chatgpt",
            "tokens": [
                "id_token": "aGVhZGVy.\(payload).c2ln",
                "account_id": workspace,
                "access_token": token,
                "refresh_token": "fixture_token"
            ]
        ] as [String: Any]
        return try Session(data: JSONSerialization.data(withJSONObject: document))
    }
}
