import Foundation
import ServiceManagement

/// Starting the app at login. macOS keeps the real state, which the user can also change in System Settings.
@MainActor
public struct LoginItem {
    public enum Status: Sendable {
        case enabled
        case disabled
        /// Registered, but turned off by the user in System Settings.
        case needsApproval
        /// Not running as an app bundle.
        case unavailable
    }

    public var status: () -> Status
    public var setEnabled: (Bool) throws -> Void

    public init(status: @escaping () -> Status, setEnabled: @escaping (Bool) throws -> Void) {
        self.status = status
        self.setEnabled = setEnabled
    }

    public static let system = LoginItem(
        status: {
            guard Bundle.main.bundleURL.pathExtension == "app" else { return .unavailable }
            return switch SMAppService.mainApp.status {
            case .enabled: .enabled
            case .requiresApproval: .needsApproval
            default: .disabled
            }
        },
        setEnabled: { enabled in
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        }
    )
}
