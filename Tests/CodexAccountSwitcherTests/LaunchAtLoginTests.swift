import ServiceManagement
import Testing
@testable import CodexAccountSwitcher

private let unregisteredStatuses: [SMAppService.Status] = [.notRegistered, .notFound]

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
    @Test(arguments: [SMAppService.Status.enabled, .requiresApproval])
    func enablePreservesExistingRegistration(status: SMAppService.Status) throws {
        let service = FakeLoginItem()
        service.status = status
        let item = LaunchAtLogin(service: service)
        #expect(try item.enable() == status)
        #expect(service.calls.isEmpty)
    }

    @Test(arguments: unregisteredStatuses, [false, true])
    func togglesRegistrationWithoutOpeningSettings(
        initialStatus: SMAppService.Status, registrationThrows: Bool
    ) throws {
        let service = FakeLoginItem()
        service.status = initialStatus
        service.shouldFail = registrationThrows
        let item = LaunchAtLogin(service: service)
        #expect(item.status == initialStatus)
        #expect(try item.toggle() == false)
        #expect(item.status == .enabled)

        service.shouldFail = false
        #expect(try item.toggle() == false)
        #expect(item.status == .notRegistered)
        #expect(service.calls == [.register, .unregister])
    }

    @Test(arguments: unregisteredStatuses, [false, true])
    func requestsApprovalAndReflectsExternalChanges(
        initialStatus: SMAppService.Status, registrationThrows: Bool
    ) throws {
        let service = FakeLoginItem()
        service.status = initialStatus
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

    @Test(arguments: unregisteredStatuses)
    func propagatesServiceErrorsWithoutChangingState(initialStatus: SMAppService.Status) {
        let service = FakeLoginItem()
        service.status = initialStatus
        service.statusAfterRegister = initialStatus
        service.shouldFail = true
        let item = LaunchAtLogin(service: service)
        #expect(throws: FakeLoginItem.Failure.self) { try item.toggle() }
        #expect(item.status == initialStatus)

        service.status = .enabled
        #expect(throws: FakeLoginItem.Failure.self) { try item.toggle() }
        #expect(item.status == .enabled)
        #expect(service.calls == [.register, .unregister])
    }

    @Test(arguments: unregisteredStatuses)
    func rejectsIneffectiveRegistration(initialStatus: SMAppService.Status) {
        let service = FakeLoginItem()
        service.status = initialStatus
        service.statusAfterRegister = initialStatus
        let item = LaunchAtLogin(service: service)
        #expect(throws: (any Error).self) { try item.toggle() }
        #expect(item.status == initialStatus)
        #expect(service.calls == [.register])
    }
}
