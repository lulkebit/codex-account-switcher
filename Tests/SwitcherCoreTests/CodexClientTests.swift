import Darwin
import Foundation
import Testing
@testable import SwitcherCore

struct CodexClientTests {
    @Test func loginUsesAndRemovesItsOwnPrivateHome() async throws {
        let fixture = try Fixture()
        let session = try fixture.session(token: "first_token")
        let client = try fixture.client(script: """
            test "$#" -eq 1 && test "$1" = login || exit 91
            test "$(pwd -P)" = "$(cd "$CODEX_HOME" && pwd -P)" && test "$HOME" = "$CODEX_HOME" || exit 92
            test "$(stat -f %Lp "$CODEX_HOME")" = 700 || exit 93
            \(fixture.recordChild)
            \(fixture.writeAuth(session))
            """)

        let enrolled = try await client.login()
        #expect(enrolled.data == session.data)
        try fixture.checkCleanedUp()
    }

    @Test func usageNegotiatesStdioAndUsesOnlyTheMatchingCodexResponse() async throws {
        let fixture = try Fixture()
        try fixture.seedAuth()
        let client = try fixture.client(script: """
            \(fixture.handshake)
            printf '%s\n' '{"method":"account/rateLimits/updated","id":2,"params":{"rateLimits":{"primary":{"usedPercent":99}}}}'
            printf '%s\n' '{"id":"2","result":{"rateLimits":{"primary":{"usedPercent":98}}}}'
            printf '%s\n' '{"id":3,"result":{"rateLimits":{"primary":{"usedPercent":97}}}}'
            printf '%s\n' '{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":97}},"rateLimitsByLimitId":{"codex":{"primary":{"usedPercent":35,"windowDurationMins":300,"resetsAt":1700000000},"secondary":{"usedPercent":16,"windowDurationMins":10080}},"other":{"primary":{"usedPercent":99}}}}}'
            read -r unused || :
            """)

        let snapshot = try await client.usage(home: fixture.root)
        #expect(snapshot.windows.map(\.remainingPercent) == [65, 84])
        #expect(snapshot.windows.map(\.minutes) == [300, 10_080])
        #expect(snapshot.windows.first?.resetsAt == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(snapshot.windows.last?.resetsAt == nil)
    }

    @Test func CLIErrorAndTimeoutAreBoundedAndRedacted() async throws {
        let fixture = try Fixture()
        try fixture.seedAuth()
        let failing = try fixture.client(script: """
            \(fixture.handshake)
            printf '%s\n' '{"id":2,"error":{"code":-32000,"message":"synthetic_private_value"}}'
            """)
        await #expect(throws: CodexClientError.requestFailed) {
            try await failing.usage(home: fixture.root)
        }

        let slow = try fixture.client(script: """
            \(fixture.recordChild)
            exec sleep 30
            """, timeout: .milliseconds(300))
        await #expect(throws: CodexClientError.timedOut) {
            try await slow.login()
        }
        try fixture.checkCleanedUp()
    }

    @Test func emptyRateLimitsAreUnavailable() async throws {
        let fixture = try Fixture()
        try fixture.seedAuth()
        let client = try fixture.client(script: """
            \(fixture.handshake)
            printf '%s\n' '{"id":2,"result":{"rateLimits":{"primary":null,"secondary":null}}}'
            """)

        await #expect(throws: CodexClientError.invalidResponse) {
            try await client.usage(home: fixture.root)
        }
    }

    @Test func cancelledIsolatedUsageSavesRotatedTokensBeforeCleanup() async throws {
        let fixture = try Fixture()
        let original = try fixture.session(token: "stored_token")
        let refreshed = try fixture.session(token: "refreshed_token")
        let vault = TestVault(original)
        let client = try fixture.client(script: """
            \(fixture.handshake)
            test "$HOME" = "$CODEX_HOME" && test "$(stat -f %Lp "$CODEX_HOME")" = 700 || exit 93
            test "$(stat -f %Lp "$CODEX_HOME/auth.json")" = 600 || exit 94
            \(fixture.writeAuth(refreshed))
            \(fixture.recordChild)
            exec sleep 30
            """)
        let task = Task { try await client.usage(for: original, preservingIn: vault) }
        defer { task.cancel() }
        try await fixture.waitUntilChildRecorded()
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try vault.all().first?.data == refreshed.data)
        try fixture.checkCleanedUp()
    }

    @Test func isolatedUsageKeepsAnIndependentlyUpdatedVaultEntry() async throws {
        let fixture = try Fixture()
        let original = try fixture.session(token: "stored_token")
        let refreshed = try fixture.session(token: "refreshed_token")
        let concurrent = try fixture.session(token: "concurrent_token")
        let vault = TestVault(concurrent)
        let client = try fixture.client(script: """
            \(fixture.handshake)
            \(fixture.writeAuth(refreshed))
            \(fixture.recordChild)
            printf '%s\n' '{"id":2,"result":{"rateLimits":{"primary":null,"secondary":null}}}'
            """)

        await #expect(throws: CodexClientError.sessionChanged) {
            try await client.usage(for: original, preservingIn: vault)
        }
        #expect(try vault.all().first?.data == concurrent.data)
        try fixture.checkCleanedUp()
    }

    private final class TestVault: @unchecked Sendable, SessionVault {
        private let lock = NSLock()
        private var session: Session?

        init(_ session: Session) { self.session = session }
        func all() throws -> [Session] { lock.withLock { session.map { [$0] } ?? [] } }
        func save(_ session: Session) throws { lock.withLock { self.session = session } }
        func remove(id: String) throws { lock.withLock { if session?.id == id { session = nil } } }
    }

    private final class Fixture: Sendable {
        let root: URL

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        var handshake: String {
            """
            test "$#" -eq 2 && test "$1" = app-server && test "$2" = --stdio || exit 91
            read -r line && case "$line" in *'"initialize"'*) ;; *) exit 92;; esac
            printf '%s\n' '{"id":9,"result":{}}' '{"id":1,"result":{}}'
            read -r line && case "$line" in *'"initialized"'*) ;; *) exit 93;; esac
            read -r line && case "$line" in *'rateLimits'*) ;; *) exit 94;; esac
            """
        }

        var recordChild: String {
            "printf '%s\\n' \"$CODEX_HOME\" \"$$\" > '\(evidence.path)'"
        }

        private var evidence: URL { root.appendingPathComponent("child") }

        func client(script: String, timeout: Duration = .seconds(3)) throws -> CodexClient {
            let executable = root.appendingPathComponent(UUID().uuidString)
            try Data(("#!/bin/sh\nset -e\n" + script + "\n").utf8).write(to: executable)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
            return CodexClient(executable: executable, loginTimeout: timeout, usageTimeout: timeout)
        }

        func seedAuth() throws {
            let file = root.appendingPathComponent("auth.json")
            try session(token: "first_token").data.write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }

        func session(token: String) throws -> Session {
            let claims = """
                {"email":"fixture@example.test","https://api.openai.com/auth":{"chatgpt_user_id":"test-user"}}
                """
            let payload = Data(claims.utf8).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
            let json = """
                {"auth_mode":"chatgpt","tokens":{"id_token":"aGVhZGVy.\(payload).c2ln","access_token":"\(token)","refresh_token":"fixture_token","account_id":"test-workspace"}}
                """
            return try Session(data: Data(json.utf8))
        }

        func writeAuth(_ session: Session) -> String {
            let body = String(decoding: session.data, as: UTF8.self)
            return "umask 077; printf '%s' '\(body)' > \"$CODEX_HOME/auth.json\""
        }

        func waitUntilChildRecorded() async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while ContinuousClock.now < deadline {
                if let value = try? String(contentsOf: evidence, encoding: .utf8),
                   value.split(separator: "\n").count == 2 { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw CodexClientError.timedOut
        }

        func checkCleanedUp() throws {
            let value = try String(contentsOf: evidence, encoding: .utf8)
            let fields = value.split(separator: "\n")
            let path = try #require(fields.first.map(String.init))
            let pid = try #require(fields.last.flatMap { Int32($0) })
            #expect(!FileManager.default.fileExists(atPath: path))
            let status = kill(pid, 0)
            let error = errno
            #expect(status == -1 && error == ESRCH)
        }
    }
}
