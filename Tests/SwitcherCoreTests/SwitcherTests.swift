import Foundation
import SwitcherCore
import Testing

private enum FakeError: Error {
    case failed
}

private actor FakeClient: SwitcherClient {
    let loginSession: Session
    private var percentages: [String: Int] = [:]
    private var failing: Set<String> = []
    private var blockNext = false
    private var blocked = false
    private var release: CheckedContinuation<Void, Never>?
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var maximumConcurrent = 0
    private var concurrent = 0
    private(set) var calls: [String] = []

    init(loginSession: Session) {
        self.loginSession = loginSession
    }

    func login() async throws -> Session { loginSession }

    func usage(home: URL) async throws -> UsageSnapshot {
        guard let session = try AuthStore(home: home).read() else { throw FakeError.failed }
        calls.append("live:" + session.id)
        return try await measure(id: session.id)
    }

    func usage(for session: Session, preservingIn vault: any SessionVault) async throws -> UsageSnapshot {
        calls.append("isolated:" + session.id)
        return try await measure(id: session.id)
    }

    func setPercent(_ percent: Int, for id: String) { percentages[id] = percent }
    func fail(_ id: String) { failing.insert(id) }
    func blockNextUsage() { blockNext = true }

    func waitUntilBlocked() async {
        if blocked { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func unblock() {
        release?.resume()
        release = nil
    }

    private func measure(id: String) async throws -> UsageSnapshot {
        concurrent += 1
        maximumConcurrent = max(maximumConcurrent, concurrent)
        defer { concurrent -= 1 }
        if blockNext {
            blockNext = false
            blocked = true
            for waiter in waiters { waiter.resume() }
            waiters.removeAll()
            await withCheckedContinuation { release = $0 }
            blocked = false
        }
        if failing.contains(id) { throw FakeError.failed }
        return UsageSnapshot(
            windows: [UsageWindow(remainingPercent: percentages[id] ?? 50, minutes: 300, resetsAt: nil)],
            fetchedAt: Date(timeIntervalSince1970: 123456)
        )
    }
}

@MainActor
private final class FakeDesktop: Desktop {
    var running = true
    var rejectQuit = false
    var launchFailures = 0
    var onQuit: (() throws -> Void)?
    var onLaunch: (() throws -> Void)?
    var quitCount = 0
    var launchCount = 0

    var isRunning: Bool { running }

    func quit() async throws {
        quitCount += 1
        if rejectQuit { throw FakeError.failed }
        try onQuit?()
        running = false
    }

    func launch() async throws {
        launchCount += 1
        let hook = onLaunch
        onLaunch = nil
        try hook?()
        if launchFailures > 0 {
            launchFailures -= 1
            throw FakeError.failed
        }
        running = true
    }
}

@MainActor
private struct SwitchFixture {
    let files: Fixture
    let a: Session
    let b: Session
    let vault: MemoryVault
    let client: FakeClient
    let desktop: FakeDesktop
    let suite: String
    let switcher: Switcher

    init() throws {
        files = try Fixture()
        a = try Session(data: fixtureData())
        b = try Session(data: fixtureData(user: "user-b", account: "workspace-b"))
        vault = MemoryVault()
        client = FakeClient(loginSession: b)
        desktop = FakeDesktop()
        suite = "local.codex-account-switcher.tests." + UUID().uuidString
        switcher = Switcher(home: files.home, vault: vault, client: client, desktop: desktop, usageSuite: suite)
        try files.writePrivate(a.data, to: files.auth)
    }

    func cleanUp() {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        files.cleanUp()
    }

    func saveBoth() async throws {
        try await switcher.saveCurrent()
        let added = try await switcher.addAccount()
        #expect(added == b.id)
    }
}

@MainActor
private func expectSwitchError(_ expected: SwitchError, _ action: () async throws -> Void) async {
    do {
        try await action()
        Issue.record("Expected a switch error")
    } catch {
        #expect(error as? SwitchError == expected)
    }
}

@Test @MainActor
func savesAndRefreshesBothAccountsWithoutSwitching() async throws {
    let f = try SwitchFixture()
    defer { f.cleanUp() }
    try await f.saveBoth()
    #expect(try f.files.store.read()?.data == f.a.data)
    var accounts = try await f.switcher.accounts()
    #expect(accounts.count == 2)
    #expect(accounts.first(where: { $0.id == f.a.id })?.isActive == true)
    #expect(accounts.first(where: { $0.id == f.b.id })?.isActive == false)
    #expect(f.desktop.quitCount == 0)

    await f.client.setPercent(72, for: f.a.id)
    await f.client.setPercent(38, for: f.b.id)
    try await f.switcher.refreshUsage()
    accounts = try await f.switcher.accounts()
    #expect(accounts.first(where: { $0.id == f.a.id })?.usage?.windows.first?.remainingPercent == 72)
    #expect(accounts.first(where: { $0.id == f.b.id })?.usage?.windows.first?.remainingPercent == 38)
    #expect(await f.client.maximumConcurrent == 1)
    #expect(await f.client.calls.contains("live:" + f.a.id))
    #expect(await f.client.calls.contains("isolated:" + f.b.id))

    await f.client.setPercent(44, for: f.a.id)
    await f.client.fail(f.b.id)
    await expectSwitchError(.usageUnavailable) { try await f.switcher.refreshUsage() }
    accounts = try await f.switcher.accounts()
    #expect(accounts.first(where: { $0.id == f.a.id })?.usage?.windows.first?.remainingPercent == 44)
    #expect(accounts.first(where: { $0.id == f.b.id })?.usage?.windows.first?.remainingPercent == 38)
}

@Test @MainActor
func switchesBackUsingRotatedTokensAndPreservesChats() async throws {
    let f = try SwitchFixture()
    defer { f.cleanUp() }
    try await f.saveBoth()
    let rotated = try Session(data: fixtureData(rotation: "rotated"))
    let chat = f.files.home.appendingPathComponent("chat.jsonl")
    let contents = Data("synthetic chat".utf8)
    try contents.write(to: chat)
    let files = f.files
    f.desktop.onQuit = { try files.writePrivate(rotated.data, to: files.auth) }

    try await f.switcher.activate(id: f.b.id)
    #expect(try f.files.store.read()?.data == f.b.data)
    #expect(try f.vault.all().first(where: { $0.id == f.a.id })?.data == rotated.data)
    f.desktop.onQuit = nil
    try await f.switcher.activate(id: f.a.id)
    #expect(try f.files.store.read()?.data == rotated.data)
    #expect(try Data(contentsOf: chat) == contents)
    #expect(f.desktop.quitCount == 2)
    #expect(f.desktop.launchCount == 2)
}

@Test @MainActor
func rejectedQuitAndUnsavedLiveAccountNeverReplaceAuth() async throws {
    let f = try SwitchFixture()
    defer { f.cleanUp() }
    try f.vault.save(f.b)
    await expectSwitchError(.unknownAccount) { try await f.switcher.activate(id: f.b.id) }
    #expect(f.desktop.quitCount == 0)
    #expect(try f.files.store.read()?.data == f.a.data)

    try await f.switcher.saveCurrent()
    f.desktop.rejectQuit = true
    await expectSwitchError(.quitFailed) { try await f.switcher.activate(id: f.b.id) }
    #expect(try f.files.store.read()?.data == f.a.data)
    #expect(f.desktop.running)
    #expect(f.desktop.launchCount == 0)
}

@Test @MainActor
func failedLaunchRollsBackUnlessAuthChangedConcurrently() async throws {
    let f = try SwitchFixture()
    defer { f.cleanUp() }
    try await f.saveBoth()
    f.desktop.launchFailures = 1
    await expectSwitchError(.launchFailed) { try await f.switcher.activate(id: f.b.id) }
    #expect(try f.files.store.read()?.data == f.a.data)
    #expect(f.desktop.running)
    #expect(f.desktop.launchCount == 2)

    let other = try Session(data: fixtureData(user: "user-c", account: "workspace-c"))
    let files = f.files
    f.desktop.onLaunch = { try files.writePrivate(other.data, to: files.auth) }
    f.desktop.launchFailures = 1
    await expectSwitchError(.rollbackFailed) { try await f.switcher.activate(id: f.b.id) }
    #expect(try f.files.store.read()?.data == other.data)
    #expect(!f.desktop.running)
}

@Test @MainActor
func removingProfileLeavesLiveLoginAndDropsUsage() async throws {
    let f = try SwitchFixture()
    defer { f.cleanUp() }
    try await f.saveBoth()
    try await f.switcher.refreshUsage(id: f.a.id)
    try await f.switcher.remove(id: f.a.id)
    #expect(try f.files.store.read()?.data == f.a.data)
    #expect(try f.vault.all().map(\.id) == [f.b.id])
    #expect(f.desktop.quitCount == 0)
    try f.vault.save(f.a)
    let accounts = try await f.switcher.accounts()
    #expect(accounts.first(where: { $0.id == f.a.id })?.usage == nil)
}

@Test @MainActor
func rejectsConcurrentActionsAcrossAwait() async throws {
    let f = try SwitchFixture()
    defer { f.cleanUp() }
    try await f.saveBoth()
    await f.client.blockNextUsage()
    let refresh = Task { try await f.switcher.refreshUsage(id: f.a.id) }
    await f.client.waitUntilBlocked()
    await expectSwitchError(.busy) { try await f.switcher.activate(id: f.b.id) }
    await f.client.unblock()
    try await refresh.value
    #expect(try f.files.store.read()?.data == f.a.data)
    #expect(f.desktop.quitCount == 0)
}
