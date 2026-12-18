import Foundation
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
        if status == .enabled {
            try service.unregister()
            return false
        }
        return try enable() == .requiresApproval
    }

    func enable() throws -> SMAppService.Status {
        switch status {
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        case .notRegistered, .notFound:
            // macOS can report .notFound before the first registration of the main app.
            var registrationError: (any Error)?
            do {
                try service.register()
            } catch {
                registrationError = error
            }
            // The resulting status can confirm registration or pending approval even after an error.
            switch status {
            case .enabled: return .enabled
            case .requiresApproval: return .requiresApproval
            default: throw registrationError ?? LoginItemError.registrationUnconfirmed
            }
        @unknown default:
            throw LoginItemError.unavailable
        }
    }

    private enum LoginItemError: Error {
        case registrationUnconfirmed
        case unavailable
    }

    static func errorMessage(for error: any Error) -> String {
        switch error {
        case LoginItemError.registrationUnconfirmed:
            return "macOS did not confirm that Codex Account Switcher was added to Login Items."
        case LoginItemError.unavailable:
            return "The current login item status is unavailable."
        default:
            let systemError = error as NSError
            return "macOS could not update the login item for Codex Account Switcher.\n\n\(systemError.domain) (\(systemError.code))"
        }
    }
}

extension SMAppService.Status {
    var diagnosticName: String {
        switch self {
        case .enabled: "enabled"
        case .requiresApproval: "requiresApproval"
        case .notRegistered: "notRegistered"
        case .notFound: "notFound"
        @unknown default: "unknown"
        }
    }
}
