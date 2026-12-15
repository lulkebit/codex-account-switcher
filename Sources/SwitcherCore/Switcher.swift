import Foundation

public struct AccountSummary: Sendable {
    public let id: String
    public let email: String
    public let plan: String?
    public let isActive: Bool
    public let usage: UsageSnapshot?

    public init(id: String, email: String, plan: String?, isActive: Bool, usage: UsageSnapshot?) {
        self.id = id
        self.email = email
        self.plan = plan
        self.isActive = isActive
        self.usage = usage
    }
}

public enum SwitchError: Error, Equatable, Sendable {
    case busy, noLogin, unknownAccount, alreadyActive, accountChanged
    case quitFailed, launchFailed, rollbackFailed, usageUnavailable, loginFailed
}

public protocol Desktop: Sendable {
    @MainActor var isRunning: Bool { get }
    @MainActor func quit() async throws
    @MainActor func launch() async throws
}

public protocol SwitcherClient: Sendable {
    func login() async throws -> Session
    func usage(home: URL) async throws -> UsageSnapshot
    func usage(for session: Session, preservingIn vault: any SessionVault) async throws -> UsageSnapshot
}

extension CodexClient: SwitcherClient {}

public actor Switcher {
    private let store: AuthStore
    private let home: URL
    private let vault: any SessionVault
    private let client: any SwitcherClient
    private let desktop: any Desktop
    private let defaults: UserDefaults
    private let usageKey = "local.codex-account-switcher.usage"
    private var busy = false

    public init(home: URL, vault: any SessionVault, client: any SwitcherClient,
                desktop: any Desktop, usageSuite: String? = nil) {
        self.home = home
        self.store = AuthStore(home: home)
        self.vault = vault
        self.client = client
        self.desktop = desktop
        if let usageSuite, let suite = UserDefaults(suiteName: usageSuite) {
            self.defaults = suite
        } else {
            self.defaults = .standard
        }
    }

    public func accounts() throws -> [AccountSummary] {
        let active = try store.read()
        let usage = savedUsage()
        return try vault.all().map { session in
            AccountSummary(id: session.id, email: session.email, plan: session.plan,
                           isActive: session.id == active?.id, usage: usage[session.id])
        }.sorted { ($0.email, $0.id) < ($1.email, $1.id) }
    }

    public func saveCurrent() async throws {
        try begin()
        defer { busy = false }
        guard let current = try store.read() else { throw SwitchError.noLogin }
        try vault.save(current)
    }

    @discardableResult
    public func addAccount() async throws -> String {
        try begin()
        defer { busy = false }
        let session = try await client.login()
        try Task.checkCancellation()
        if try store.read()?.id == session.id { throw SwitchError.alreadyActive }
        try vault.save(session)
        return session.id
    }

    public func refreshUsage(id: String? = nil) async throws {
        try begin()
        defer { busy = false }
        let sessions = try vault.all().filter { id == nil || $0.id == id }
        guard !sessions.isEmpty else { throw SwitchError.unknownAccount }
        var failed = false
        for session in sessions {
            try Task.checkCancellation()
            do {
                try await refreshUsageFor(id: session.id)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failed = true
            }
        }
        if failed { throw SwitchError.usageUnavailable }
    }

    private func refreshUsageFor(id: String) async throws {
        guard let session = try vault.all().first(where: { $0.id == id }) else {
            throw SwitchError.unknownAccount
        }
        let activeID = try store.read()?.id
        let snapshot: UsageSnapshot
        if activeID == id {
            snapshot = try await client.usage(home: home)
        } else {
            snapshot = try await client.usage(for: session, preservingIn: vault)
        }
        try Task.checkCancellation()
        guard try store.read()?.id == activeID else { throw SwitchError.accountChanged }
        var usage = savedUsage()
        usage[id] = snapshot
        try saveUsage(usage)
    }

    public func activate(id: String) async throws {
        try begin()
        defer { busy = false }
        guard let target = try vault.all().first(where: { $0.id == id }) else {
            throw SwitchError.unknownAccount
        }
        let before = try store.read()
        guard before?.id != target.id else { throw SwitchError.alreadyActive }
        if let before, try !vault.all().contains(where: { $0.id == before.id }) {
            throw SwitchError.unknownAccount
        }
        let wasRunning = await desktop.isRunning
        if wasRunning {
            do {
                try await desktop.quit()
                guard await !desktop.isRunning else { throw SwitchError.quitFailed }
            } catch {
                if await !desktop.isRunning { try? await desktop.launch() }
                throw SwitchError.quitFailed
            }
        }

        let current: Session?
        do {
            current = try store.read()
            guard current?.id == before?.id else { throw SwitchError.accountChanged }
            guard await !desktop.isRunning else { throw SwitchError.quitFailed }
            try store.replace(expected: current, with: target, preservingIn: vault)
        } catch {
            if wasRunning {
                do { try await desktop.launch() } catch { throw SwitchError.rollbackFailed }
            }
            throw error
        }

        do {
            try await desktop.launch()
        } catch {
            do {
                try store.restore(expected: target, previous: current)
                if wasRunning { try await desktop.launch() }
            } catch {
                throw SwitchError.rollbackFailed
            }
            throw SwitchError.launchFailed
        }
    }

    public func remove(id: String) throws {
        try begin()
        defer { busy = false }
        try vault.remove(id: id)
        var usage = savedUsage()
        usage.removeValue(forKey: id)
        try saveUsage(usage)
    }

    private func begin() throws {
        guard !busy else { throw SwitchError.busy }
        busy = true
    }

    private func savedUsage() -> [String: UsageSnapshot] {
        guard let data = defaults.data(forKey: usageKey) else { return [:] }
        return (try? JSONDecoder().decode([String: UsageSnapshot].self, from: data)) ?? [:]
    }

    private func saveUsage(_ usage: [String: UsageSnapshot]) throws {
        defaults.set(try JSONEncoder().encode(usage), forKey: usageKey)
    }
}
