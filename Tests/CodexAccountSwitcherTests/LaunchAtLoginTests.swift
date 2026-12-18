import ServiceManagement
import Testing
@testable import CodexAccountSwitcher

@MainActor
private final class FakeLoginItem: LoginItemService {
    enum Call { case register, unregister }
    struct Failure: Error {}

    var status: SMAppService.Status = .notRegistered
    var statusAfterRegister: SMAppService.Status = .enabled
    var shouldFail = false
    private(set) var calls: [Call] = []

    func register() throws {
        calls.append(.register)
        status = statusAfterRegister
        if shouldFail { throw Failure() }
    }

    func unregister() throws {
        calls.append(.unregister)
        if shouldFail { throw Failure() }
        status = .notRegistered
    }
}

@MainActor
struct LaunchAtLoginTests {
    @Test func togglesRegistrationWithoutOpeningSettings() throws {
        let service = FakeLoginItem()
        let item = LaunchAtLogin(service: service)
        #expect(item.status == .notRegistered)
        #expect(try item.toggle() == false)
        #expect(item.status == .enabled)
        #expect(try item.toggle() == false)
        #expect(item.status == .notRegistered)
        #expect(service.calls == [.register, .unregister])
    }

    @Test(arguments: [false, true])
    func requestsApprovalAndReflectsExternalChanges(registrationThrows: Bool) throws {
        let service = FakeLoginItem()
        service.statusAfterRegister = .requiresApproval
        service.shouldFail = registrationThrows
        let item = LaunchAtLogin(service: service)
        #expect(try item.toggle())
        #expect(item.status == .requiresApproval)
        #expect(try item.toggle())
        #expect(service.calls == [.register])

        service.status = .enabled
        #expect(item.status == .enabled)
    }

    @Test func propagatesServiceErrorsWithoutChangingState() {
        let service = FakeLoginItem()
        service.statusAfterRegister = .notRegistered
        service.shouldFail = true
        let item = LaunchAtLogin(service: service)
        #expect(throws: FakeLoginItem.Failure.self) { try item.toggle() }
        #expect(item.status == .notRegistered)

        service.status = .enabled
        #expect(throws: FakeLoginItem.Failure.self) { try item.toggle() }
        #expect(item.status == .enabled)
        #expect(service.calls == [.register, .unregister])
    }

    @Test func rejectsMissingItemAndIneffectiveRegistration() {
        let service = FakeLoginItem()
        let item = LaunchAtLogin(service: service)
        service.status = .notFound
        #expect(throws: (any Error).self) { try item.toggle() }
        #expect(service.calls.isEmpty)

        service.status = .notRegistered
        service.statusAfterRegister = .notRegistered
        #expect(throws: (any Error).self) { try item.toggle() }
        #expect(item.status == .notRegistered)
        #expect(service.calls == [.register])
    }
}
