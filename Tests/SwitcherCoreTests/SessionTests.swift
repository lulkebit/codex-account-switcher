import Darwin
import Foundation
import SwitcherCore
import Testing

private enum FixtureError: Error {
    case saveFailed
    case lockFailed
}

final class MemoryVault: SessionVault, @unchecked Sendable {
    private let lock = NSLock()
    private var sessions: [String: Session] = [:]
    private let failSave: Bool

    init(failSave: Bool = false) {
        self.failSave = failSave
    }

    func all() throws -> [Session] {
        lock.lock()
        defer { lock.unlock() }
        return Array(sessions.values)
    }

    func save(_ session: Session) throws {
        if failSave { throw FixtureError.saveFailed }
        lock.lock()
        defer { lock.unlock() }
        sessions[session.id] = session
    }

    func remove(id: String) throws {
        lock.lock()
        defer { lock.unlock() }
        sessions.removeValue(forKey: id)
    }
}

func fixtureData(
    user: String = "user-a",
    account: String = "workspace-a",
    rotation: String = "1",
    mode: String = "chatgpt",
    claimAccount: String? = nil
) throws -> Data {
    let claims: [String: Any] = [
        "email": "test@example.invalid",
        "https://api.openai.com/auth": [
            "chatgpt_user_id": user,
            "chatgpt_account_id": claimAccount ?? account,
            "chatgpt_plan_type": "plus",
        ],
    ]
    let payload = try JSONSerialization.data(withJSONObject: claims, options: [.sortedKeys])
        .base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
    let document: [String: Any] = [
        "auth_mode": mode,
        "OPENAI_API_KEY": NSNull(),
        "tokens": [
            "id_token": "eyJhbGciOiJSUzI1NiJ9.\(payload).c2ln",
            "access_token": "synthetic-access-\(rotation)",
            "refresh_token": "synthetic-refresh-\(rotation)",
            "account_id": account,
        ],
    ]
    return try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys])
}

struct Fixture {
    let root: URL
    let home: URL
    var auth: URL { home.appendingPathComponent("auth.json") }
    var store: AuthStore { AuthStore(home: home) }

    init() throws {
        let manager = FileManager.default
        root = manager.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("switcher-test-\(UUID().uuidString)", isDirectory: true)
        home = root.appendingPathComponent("codex", isDirectory: true)
        try manager.createDirectory(at: home, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: root)
    }

    func writePrivate(_ data: Data, to url: URL) throws {
        try data.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

@Test func parsesOnlyChatGPTIdentities() throws {
    let first = try Session(data: fixtureData())
    let rotated = try Session(data: fixtureData(rotation: "2"))
    let otherWorkspace = try Session(data: fixtureData(account: "workspace-b"))
    let otherUser = try Session(data: fixtureData(user: "user-b"))
    #expect(first.email == "test@example.invalid")
    #expect(first.plan == "plus")
    #expect(first.id == rotated.id)
    #expect(first.data != rotated.data)
    #expect(first.id != otherWorkspace.id)
    #expect(first.id != otherUser.id)
    #expect(throws: (any Error).self) { try Session(data: Data("not json".utf8)) }
    #expect(throws: (any Error).self) { try Session(data: fixtureData(mode: "apikey")) }
    #expect(throws: (any Error).self) { try Session(data: fixtureData(claimAccount: "wrong")) }
}

@Test func rejectsMalformedAndIncompleteTokens() throws {
    let badDocuments = [
        #"{"auth_mode":"chatgpt","tokens":{"id_token":"invalid","account_id":"a","access_token":"a","refresh_token":"r"}}"#,
        #"{"auth_mode":"chatgpt","tokens":{"id_token":"a.b.c","account_id":"a"}}"#,
        #"{"auth_mode":"chatgpt","OPENAI_API_KEY":"synthetic-key","tokens":{}}"#,
        #"[]"#,
    ]
    for document in badDocuments {
        #expect(throws: (any Error).self) { try Session(data: Data(document.utf8)) }
    }
}

@Test func replacementPreservesOtherFilesAndBacksUpCurrentSession() throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let old = try Session(data: fixtureData())
    let target = try Session(data: fixtureData(user: "user-b", account: "workspace-b"))
    let vault = MemoryVault()
    let config = fixture.home.appendingPathComponent("config.toml")
    let history = fixture.home.appendingPathComponent("history.jsonl")
    let sessions = fixture.home.appendingPathComponent("sessions", isDirectory: true)
    try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: false)
    let chat = sessions.appendingPathComponent("chat.jsonl")
    let configData = Data("cli_auth_credentials_store = \"file\"\n".utf8)
    let historyData = Data("{\"text\":\"history\"}\n".utf8)
    let chatData = Data("{\"text\":\"chat\"}\n".utf8)
    try configData.write(to: config)
    try historyData.write(to: history)
    try chatData.write(to: chat)
    try fixture.writePrivate(old.data, to: fixture.auth)

    let snapshot = try fixture.store.read()
    #expect(snapshot?.data == old.data)
    try fixture.store.replace(expected: snapshot, with: target, preservingIn: vault)
    #expect(try fixture.store.read()?.data == target.data)
    #expect(try vault.all().map(\.data) == [old.data])
    #expect(try Data(contentsOf: config) == configData)
    #expect(try Data(contentsOf: history) == historyData)
    #expect(try Data(contentsOf: chat) == chatData)
    let attributes = try FileManager.default.attributesOfItem(atPath: fixture.auth.path)
    #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
}

@Test func detectsTokenRotationEvenForSameIdentity() throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let old = try Session(data: fixtureData())
    let rotated = try Session(data: fixtureData(rotation: "2"))
    let target = try Session(data: fixtureData(user: "user-b"))
    let vault = MemoryVault()
    try fixture.writePrivate(rotated.data, to: fixture.auth)

    #expect(throws: (any Error).self) {
        try fixture.store.replace(expected: old, with: target, preservingIn: vault)
    }
    #expect(try fixture.store.read()?.data == rotated.data)
    #expect(try vault.all().isEmpty)
}

@Test func failedBackupDoesNotChangeAuthentication() throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let old = try Session(data: fixtureData())
    let target = try Session(data: fixtureData(user: "user-b"))
    try fixture.writePrivate(old.data, to: fixture.auth)

    #expect(throws: (any Error).self) {
        try fixture.store.replace(expected: old, with: target, preservingIn: MemoryVault(failSave: true))
    }
    #expect(try fixture.store.read()?.data == old.data)
}

@Test func rollbackIsConditionalAndHandlesMissingPreviousSession() throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let old = try Session(data: fixtureData())
    let target = try Session(data: fixtureData(user: "user-b"))
    let rotatedTarget = try Session(data: fixtureData(user: "user-b", rotation: "2"))
    let vault = MemoryVault()
    try fixture.writePrivate(old.data, to: fixture.auth)
    try fixture.store.replace(expected: old, with: target, preservingIn: vault)

    try fixture.writePrivate(rotatedTarget.data, to: fixture.auth)
    #expect(throws: (any Error).self) { try fixture.store.restore(expected: target, previous: old) }
    #expect(try fixture.store.read()?.data == rotatedTarget.data)

    try fixture.writePrivate(target.data, to: fixture.auth)
    try fixture.store.restore(expected: target, previous: old)
    #expect(try fixture.store.read()?.data == old.data)
    try fixture.store.restore(expected: old, previous: nil)
    #expect(try fixture.store.read() == nil)
}

@Test func missingAuthCanBeReplacedAndRestored() throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let target = try Session(data: fixtureData())
    let vault = MemoryVault()
    #expect(try fixture.store.read() == nil)
    try fixture.store.replace(expected: nil, with: target, preservingIn: vault)
    #expect(try fixture.store.read()?.data == target.data)
    #expect(try vault.all().isEmpty)
    try fixture.store.restore(expected: target, previous: nil)
    #expect(try fixture.store.read() == nil)
}

@Test func rejectsSymlinkedAuthAndLockWithoutTouchingDestination() throws {
    for name in ["auth.json", "auth.lock"] {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let old = try Session(data: fixtureData())
        let target = try Session(data: fixtureData(user: "user-b"))
        let outside = fixture.root.appendingPathComponent("outside")
        let marker = name == "auth.json" ? old.data : Data("lock marker".utf8)
        try fixture.writePrivate(marker, to: outside)
        if name == "auth.lock" { try fixture.writePrivate(old.data, to: fixture.auth) }
        try FileManager.default.createSymbolicLink(
            atPath: fixture.home.appendingPathComponent(name).path,
            withDestinationPath: outside.path
        )

        #expect(throws: (any Error).self) {
            try fixture.store.replace(expected: old, with: target, preservingIn: MemoryVault())
        }
        #expect(try Data(contentsOf: outside) == marker)
    }
}

@Test func rejectsUnsafePermissionsAndUnsupportedCredentialStores() throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let old = try Session(data: fixtureData())
    let target = try Session(data: fixtureData(user: "user-b"))
    try fixture.writePrivate(old.data, to: fixture.auth)
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fixture.auth.path)
    #expect(throws: (any Error).self) { try fixture.store.read() }
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fixture.auth.path)

    let config = fixture.home.appendingPathComponent("config.toml")
    for mode in ["keyring", "auto", "ephemeral"] {
        let data = Data("cli_auth_credentials_store = \"\(mode)\"\n".utf8)
        try data.write(to: config)
        #expect(throws: (any Error).self) {
            try fixture.store.replace(expected: old, with: target, preservingIn: MemoryVault())
        }
        #expect(try Data(contentsOf: fixture.auth) == old.data)
        #expect(try Data(contentsOf: config) == data)
    }
}

@Test func lockSerializesComparisonWithConcurrentRotation() throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let old = try Session(data: fixtureData())
    let rotated = try Session(data: fixtureData(rotation: "2"))
    let target = try Session(data: fixtureData(user: "user-b"))
    try fixture.writePrivate(old.data, to: fixture.auth)
    let lockPath = fixture.home.appendingPathComponent("auth.lock").path
    let descriptor = Darwin.open(lockPath, O_CREAT | O_RDWR, 0o600)
    guard descriptor >= 0 else { throw FixtureError.lockFailed }
    guard flock(descriptor, LOCK_EX) == 0 else {
        Darwin.close(descriptor)
        throw FixtureError.lockFailed
    }

    let group = DispatchGroup()
    group.enter()
    let auth = fixture.auth
    DispatchQueue.global().async {
        defer {
            flock(descriptor, LOCK_UN)
            Darwin.close(descriptor)
            group.leave()
        }
        usleep(100_000)
        try? rotated.data.write(to: auth)
    }
    let vault = MemoryVault()
    #expect(throws: (any Error).self) {
        try fixture.store.replace(expected: old, with: target, preservingIn: vault)
    }
    group.wait()
    #expect(try fixture.store.read()?.data == rotated.data)
    #expect(try vault.all().isEmpty)
}

@Test func ignoresCredentialSettingInsideMultilinePrompt() throws {
    let fixture = try Fixture()
    defer { fixture.cleanUp() }
    let old = try Session(data: fixtureData())
    try fixture.writePrivate(old.data, to: fixture.auth)
    let config = fixture.home.appendingPathComponent("config.toml")
    let contents = Data(#"""
    developer_instructions = """
    This is prompt text.
    cli_auth_credentials_store = "keyring"
    """
    cli_auth_credentials_store = "file"
    """#.utf8)
    try contents.write(to: config)
    #expect(try fixture.store.read()?.data == old.data)
}
