import ServiceManagement

@MainActor
protocol LoginItemService {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginItemService {}

@MainActor
struct LaunchAtLogin {
    private let service: any LoginItemService

    init(service: any LoginItemService) {
        self.service = service
    }

    var status: SMAppService.Status { service.status }

    /// Returns true when the user needs to approve the app in System Settings.
    func toggle() throws -> Bool {
        switch status {
        case .enabled:
            try service.unregister()
            return false
        case .requiresApproval:
            return true
        case .notRegistered:
            do {
                try service.register()
            } catch {
                // macOS may report denied consent as a registration error.
                if status == .requiresApproval { return true }
                throw error
            }
            switch status {
            case .enabled: return false
            case .requiresApproval: return true
            default: throw LoginItemError.unavailable
            }
        default:
            throw LoginItemError.unavailable
        }
    }

    private enum LoginItemError: Error {
        case unavailable
    }
}
