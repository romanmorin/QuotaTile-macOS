import XCTest
import ServiceManagement
@testable import CodexUsage

@MainActor final class FakeLoginService: LoginItemService {
    var status: SMAppService.Status = .notRegistered
    var registrationResult: SMAppService.Status = .enabled
    var fails = false
    var registrations = 0
    var unregistrations = 0
    func register() throws { registrations += 1; if fails { throw CocoaError(.fileWriteNoPermission) }; status = registrationResult }
    func unregister() throws { unregistrations += 1; if fails { throw CocoaError(.fileWriteNoPermission) }; status = .notRegistered }
}
@MainActor final class LoginItemTests: XCTestCase {
    func testEnableDisableExactlyOnceWithReadback() {
        let service = FakeLoginService(); let controller = LoginItemController(service: service)
        controller.setEnabled(true); XCTAssertTrue(controller.requested)
        controller.setEnabled(false); XCTAssertFalse(controller.requested)
        XCTAssertEqual(service.registrations, 1); XCTAssertEqual(service.unregistrations, 1)
    }
    func testApprovalRequiredDoesNotUnregisterItself() {
        let service = FakeLoginService(); service.registrationResult = .requiresApproval
        let controller = LoginItemController(service: service); controller.setEnabled(true)
        XCTAssertTrue(controller.requested)
        XCTAssertEqual(controller.status, .requiresApproval)
        XCTAssertEqual(service.unregistrations, 0)
        XCTAssertTrue(controller.statusDescription.contains("approval"))
    }
    func testFailuresKeepActualSystemStateAndSurfaceError() {
        let service = FakeLoginService(); service.status = .enabled; service.fails = true
        let controller = LoginItemController(service: service); controller.setEnabled(false)
        XCTAssertTrue(controller.requested); XCTAssertNotNil(controller.error)
        XCTAssertEqual(service.unregistrations, 1)
    }
    func testExternalChangesRefreshWithoutMutations() {
        let service = FakeLoginService(); let controller = LoginItemController(service: service)
        service.status = .notFound; controller.refreshStatus()
        XCTAssertEqual(controller.status, .notFound)
        XCTAssertFalse(controller.requested)
        XCTAssertEqual(service.registrations + service.unregistrations, 0)
    }
}
