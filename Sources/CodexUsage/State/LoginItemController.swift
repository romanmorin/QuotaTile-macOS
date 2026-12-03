import Combine
import ServiceManagement

@MainActor protocol LoginItemService {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}
@MainActor struct SystemLoginItemService: LoginItemService {
    var status: SMAppService.Status { SMAppService.mainApp.status }
    func register() throws { try SMAppService.mainApp.register() }
    func unregister() throws { try SMAppService.mainApp.unregister() }
}
@MainActor final class LoginItemController: ObservableObject {
    @Published private(set) var status: SMAppService.Status
    @Published private(set) var error: String?
    private let service: any LoginItemService
    init(service: any LoginItemService = SystemLoginItemService()) {
        self.service = service
        status = service.status
    }
    var requested: Bool { status == .enabled || status == .requiresApproval }
    var statusDescription: String {
        switch status {
        case .enabled: "Enabled in macOS."
        case .notRegistered: "Not registered."
        case .requiresApproval: "Registered; approval required in System Settings → General → Login Items."
        case .notFound: "macOS cannot find the login item. Keep the signed app in a stable location."
        @unknown default: "macOS reported an unknown registration state."
        }
    }
    func refreshStatus() { status = service.status }
    func setEnabled(_ enabled: Bool) {
        error = nil
        do {
            if enabled { try service.register() } else { try service.unregister() }
        } catch {
            self.error = "macOS could not change Launch at Login. Check Login Items in System Settings and keep the signed app in a stable location."
        }
        // Readback is state only; it never invokes the toggle action again.
        refreshStatus()
    }
}
