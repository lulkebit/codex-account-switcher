import Darwin
import Foundation

public struct UsageWindow: Sendable, Codable {
    public let remainingPercent: Int
    public let minutes: Int?
    public let resetsAt: Date?

    public init(remainingPercent: Int, minutes: Int?, resetsAt: Date?) {
        self.remainingPercent = remainingPercent
        self.minutes = minutes
        self.resetsAt = resetsAt
    }
}

public struct UsageSnapshot: Sendable, Codable {
    public let windows: [UsageWindow]
    public let fetchedAt: Date

    public init(windows: [UsageWindow], fetchedAt: Date) {
        self.windows = windows
        self.fetchedAt = fetchedAt
    }
}

public enum CodexClientError: Error, Equatable, Sendable {
    case temporaryHome
    case launchFailed
    case timedOut
    case interrupted
    case processFailed(Int32)
    case missingSession
    case invalidResponse
    case requestFailed
    case cleanupFailed
    case sessionChanged
    case preservationFailed
}

public struct CodexClient: Sendable {
    private let executable: URL
    private let loginTimeout: Duration
    private let usageTimeout: Duration

    public init(executable: URL) {
        self.init(executable: executable, loginTimeout: .seconds(300), usageTimeout: .seconds(15))
    }

    init(executable: URL, loginTimeout: Duration, usageTimeout: Duration) {
        self.executable = executable
        self.loginTimeout = loginTimeout
        self.usageTimeout = usageTimeout
    }

    public func login() async throws -> Session {
        try await withTemporaryHome { home in
            let process = try launch(["login"], home: home, isolated: true)
            do {
                let deadline = ContinuousClock.now.advanced(by: loginTimeout)
                while process.isRunning { try await Self.pause(until: deadline) }
                try Task.checkCancellation()
                guard process.terminationStatus == 0 else {
                    throw CodexClientError.processFailed(process.terminationStatus)
                }
            } catch {
                try await stop(process)
                throw error
            }
            guard let session = try AuthStore(home: home).read() else {
                throw CodexClientError.missingSession
            }
            return session
        }
    }

    public func usage(home: URL) async throws -> UsageSnapshot {
        guard try AuthStore(home: home).read() != nil else { throw CodexClientError.missingSession }
        return try await readUsage(home: home, isolated: false)
    }

    public func usage(for session: Session, preservingIn vault: any SessionVault) async throws -> UsageSnapshot {
        try await withTemporaryHome { home in
            let store = AuthStore(home: home)
            try store.replace(expected: nil, with: session, preservingIn: vault)
            let outcome: Result<UsageSnapshot, Error>
            do {
                outcome = .success(try await readUsage(home: home, isolated: true))
            } catch {
                outcome = .failure(error)
            }

            if let refreshed = try store.read() {
                guard refreshed.id == session.id else { throw CodexClientError.sessionChanged }
                if refreshed.data != session.data {
                    try preserve(refreshed, replacing: session, in: vault)
                }
            } else if case .success = outcome {
                throw CodexClientError.missingSession
            }
            return try outcome.get()
        }
    }

    private func preserve(_ refreshed: Session, replacing original: Session, in vault: any SessionVault) throws {
        let saved: Session?
        do {
            saved = try vault.all().first { $0.id == original.id }
        } catch {
            throw CodexClientError.preservationFailed
        }
        guard saved?.data == original.data else { throw CodexClientError.sessionChanged }
        do {
            try vault.save(refreshed)
        } catch {
            throw CodexClientError.preservationFailed
        }
    }

    private func readUsage(home: URL, isolated: Bool) async throws -> UsageSnapshot {
        let stdin = Pipe()
        let stdout = Pipe()
        let input = stdin.fileHandleForWriting
        let output = stdout.fileHandleForReading
        defer { try? output.close() }
        defer { try? input.close() }
        guard fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1) != -1,
              fcntl(input.fileDescriptor, F_SETFL, O_NONBLOCK) != -1,
              fcntl(output.fileDescriptor, F_SETFL, O_NONBLOCK) != -1 else {
            throw CodexClientError.launchFailed
        }
        let process = try launch(["app-server", "--stdio"], home: home, isolated: isolated,
                                 stdin: stdin, stdout: stdout)
        var wire = Wire(input: input.fileDescriptor, output: output.fileDescriptor,
                        deadline: ContinuousClock.now.advanced(by: usageTimeout))
        let outcome: Result<UsageSnapshot, Error>
        do {
            try await wire.send([
                "id": 1, "method": "initialize",
                "params": ["clientInfo": ["name": "codex_account_switcher", "version": "0.2.1"]]
            ])
            _ = try await wire.response(id: 1)
            try await wire.send(["method": "initialized"])
            try await wire.send(["id": 2, "method": "account/rateLimits/read"])
            let reply = try await wire.response(id: 2)
            outcome = .success(try Self.usageSnapshot(from: reply))
        } catch {
            outcome = .failure(error)
        }
        try? input.close()
        try await stop(process, allowEOF: true)
        try Task.checkCancellation()
        return try outcome.get()
    }

    private func launch(
        _ arguments: [String], home: URL, isolated: Bool, stdin: Pipe? = nil, stdout: Pipe? = nil
    ) throws -> Process {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = home
        process.standardInput = stdin.map { $0 as Any } ?? FileHandle.nullDevice
        process.standardOutput = stdout.map { $0 as Any } ?? FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.environment = [
            "CODEX_HOME": home.path,
            "HOME": isolated ? home.path : FileManager.default.homeDirectoryForCurrentUser.path,
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "LANG": "en_US.UTF-8"
        ]
        do {
            try process.run()
            return process
        } catch {
            throw CodexClientError.launchFailed
        }
    }

    private func withTemporaryHome<T>(
        _ operation: (URL) async throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        let root = FileManager.default.temporaryDirectory
        var pattern = root.appendingPathComponent("codex-switcher.XXXXXX").path.utf8CString
        guard let path = pattern.withUnsafeMutableBufferPointer({ buffer in
            mkdtemp(buffer.baseAddress).map { String(cString: $0) }
        }) else { throw CodexClientError.temporaryHome }

        let home = URL(fileURLWithPath: path, isDirectory: true)
        let outcome: Result<T, Error>
        do {
            outcome = .success(try await operation(home))
        } catch {
            outcome = .failure(error)
        }
        do {
            try FileManager.default.removeItem(at: home)
        } catch {
            throw CodexClientError.cleanupFailed
        }
        return try outcome.get()
    }

    private func stop(_ process: Process, allowEOF: Bool = false) async throws {
        // Reap the child even when the caller has cancelled the operation.
        try await Task.detached {
            if allowEOF, await Self.waitForExit(process, for: .milliseconds(200)) { return }
            if process.isRunning { process.terminate() }
            if await Self.waitForExit(process, for: .milliseconds(400)) { return }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            guard await Self.waitForExit(process, for: .seconds(1)) else {
                throw CodexClientError.cleanupFailed
            }
        }.value
    }

    private static func waitForExit(_ process: Process, for duration: Duration) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: duration)
        while process.isRunning, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        return !process.isRunning
    }

    private static func pause(until deadline: ContinuousClock.Instant) async throws {
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw CodexClientError.timedOut }
        try await Task.sleep(for: .milliseconds(20))
    }

    private static func usageSnapshot(from data: Data) throws -> UsageSnapshot {
        guard let reply = try? JSONDecoder().decode(UsageReply.self, from: data),
              let limits = reply.result.rateLimitsByLimitId?.codex ?? reply.result.rateLimits else {
            throw CodexClientError.invalidResponse
        }
        let windows = [limits.primary, limits.secondary].compactMap { $0 }
        guard !windows.isEmpty, windows.allSatisfy({ $0.usedPercent >= 0 }) else {
            throw CodexClientError.invalidResponse
        }
        return UsageSnapshot(windows: windows.map { window in
            UsageWindow(
                remainingPercent: 100 - min(100, window.usedPercent),
                minutes: window.windowDurationMins.flatMap { $0 > 0 ? $0 : nil },
                resetsAt: window.resetsAt.map { Date(timeIntervalSince1970: $0) }
            )
        }, fetchedAt: Date())
    }

    private struct UsageReply: Decodable {
        let result: Limits

        struct Limits: Decodable {
            let rateLimits: Bucket?
            let rateLimitsByLimitId: MeteredLimits?
        }

        struct MeteredLimits: Decodable {
            let codex: Bucket?
        }

        struct Bucket: Decodable {
            let primary: Window?
            let secondary: Window?
        }

        struct Window: Decodable {
            let usedPercent: Int
            let windowDurationMins: Int?
            let resetsAt: Double?
        }
    }

    private struct Wire {
        let input: Int32
        let output: Int32
        let deadline: ContinuousClock.Instant
        private var pending = Data()
        private let lineLimit = 1024 * 1024

        init(input: Int32, output: Int32, deadline: ContinuousClock.Instant) {
            self.input = input
            self.output = output
            self.deadline = deadline
        }

        func send(_ message: [String: Any]) async throws {
            var data = try JSONSerialization.data(withJSONObject: message)
            data.append(10)
            var sent = 0
            while sent < data.count {
                try Task.checkCancellation()
                guard ContinuousClock.now < deadline else { throw CodexClientError.timedOut }
                let count = data.withUnsafeBytes { bytes in
                    Darwin.write(input, bytes.baseAddress?.advanced(by: sent), bytes.count - sent)
                }
                if count > 0 {
                    sent += count
                } else if count == -1, errno == EAGAIN {
                    try await CodexClient.pause(until: deadline)
                } else if count != -1 || errno != EINTR {
                    throw CodexClientError.interrupted
                }
            }
        }

        mutating func response(id: Int) async throws -> Data {
            var buffer = [UInt8](repeating: 0, count: 16_384)
            while true {
                try Task.checkCancellation()
                guard ContinuousClock.now < deadline else { throw CodexClientError.timedOut }
                if let newline = pending.firstIndex(of: 10) {
                    guard newline - pending.startIndex <= lineLimit else { throw CodexClientError.invalidResponse }
                    let line = Data(pending[..<newline])
                    pending.removeSubrange(...newline)
                    guard let header = try? JSONDecoder().decode(ResponseHeader.self, from: line),
                          header.method == nil, header.id == id else { continue }
                    if header.error != nil { throw CodexClientError.requestFailed }
                    guard header.result != nil else { throw CodexClientError.invalidResponse }
                    return line
                }
                guard pending.count <= lineLimit else { throw CodexClientError.invalidResponse }
                let count = buffer.withUnsafeMutableBytes { Darwin.read(output, $0.baseAddress, $0.count) }
                if count > 0 {
                    pending.append(contentsOf: buffer.prefix(count))
                } else if count == -1, errno == EAGAIN {
                    try await CodexClient.pause(until: deadline)
                } else if count != -1 || errno != EINTR {
                    throw CodexClientError.interrupted
                }
            }
        }

        private struct ResponseHeader: Decodable {
            let id: Int?
            let method: String?
            let result: Object?
            let error: Object?
        }

        private struct Object: Decodable {
            init(from decoder: any Decoder) throws {
                _ = try decoder.container(keyedBy: Key.self)
            }

            private enum Key: String, CodingKey { case placeholder }
        }
    }
}
