import SystemExtensions
import XCTest

@testable import flutter_sing_box

/// 只构造安装请求、直接调用代理方法，不把请求交给系统。
final class SystemExtensionActivatorTests: XCTestCase {
    private var submitted: [OSSystemExtensionRequest] = []
    private var outcomes: [SystemExtensionActivationOutcome] = []
    private var activator: SystemExtensionActivator!

    override func setUp() {
        super.setUp()
        submitted = []
        outcomes = []
        activator = SystemExtensionActivator(queue: .main) { [unowned self] in submitted.append($0) }
    }

    private func activate() -> OSSystemExtensionRequest {
        activator.activate(extensionIdentifier: "com.example.app.SystemTunnel") { [unowned self] in
            outcomes.append($0)
        }
        return submitted.last!
    }

    func testSubmitsRequestForGivenExtensionAndWaitsForSystem() {
        let request = activate()

        XCTAssertEqual(request.identifier, "com.example.app.SystemTunnel")
        XCTAssertTrue(request.delegate === activator)
        XCTAssertEqual(outcomes, [], "系统没有回答以前不能给结果")
    }

    func testCompletedMeansReady() {
        let request = activate()
        activator.request(request, didFinishWithResult: .completed)

        XCTAssertEqual(outcomes, [.ready])
        XCTAssertNil(outcomes[0].startError)
    }

    func testRebootResultIsNotTreatedAsReady() {
        let request = activate()
        activator.request(request, didFinishWithResult: .willCompleteAfterReboot)

        XCTAssertEqual(outcomes, [.needsReboot])
        XCTAssertEqual(outcomes[0].startError?.domain, "SYSTEM_EXTENSION_NEEDS_REBOOT")
    }

    func testUnknownResultIsReportedAsFailure() throws {
        let request = activate()
        let unknown = try XCTUnwrap(OSSystemExtensionRequest.Result(rawValue: 99))
        activator.request(request, didFinishWithResult: unknown)

        XCTAssertEqual(outcomes.count, 1)
        XCTAssertEqual(outcomes[0].startError?.domain, "SYSTEM_EXTENSION_FAILED")
    }

    func testNeedsApprovalIsReportedOnceEvenIfUserApprovesLater() {
        let request = activate()
        activator.requestNeedsUserApproval(request)
        activator.request(request, didFinishWithResult: .completed)

        XCTAssertEqual(outcomes, [.needsUserApproval])
        XCTAssertEqual(outcomes[0].startError?.domain, "SYSTEM_EXTENSION_NEEDS_APPROVAL")
    }

    func testFailureKeepsSystemErrorCode() {
        let request = activate()
        let error = NSError(
            domain: OSSystemExtensionErrorDomain,
            code: OSSystemExtensionError.codeSignatureInvalid.rawValue,
            userInfo: [NSLocalizedDescriptionKey: "signature"]
        )
        activator.request(request, didFailWithError: error)

        let startError = outcomes.first?.startError
        XCTAssertEqual(startError?.domain, "SYSTEM_EXTENSION_FAILED")
        XCTAssertEqual(startError?.code, OSSystemExtensionError.codeSignatureInvalid.rawValue)
        XCTAssertEqual(startError?.localizedDescription.contains("signature"), true)
    }

    func testWrongLocationTellsUserToMoveApp() {
        let request = activate()
        let error = NSError(
            domain: OSSystemExtensionErrorDomain,
            code: OSSystemExtensionError.unsupportedParentBundleLocation.rawValue
        )
        activator.request(request, didFailWithError: error)

        XCTAssertEqual(outcomes.first?.startError?.localizedDescription.contains("应用程序"), true)
    }

    func testEachRequestAnswersItsOwnCaller() {
        var firstOutcomes: [SystemExtensionActivationOutcome] = []
        var secondOutcomes: [SystemExtensionActivationOutcome] = []
        activator.activate(extensionIdentifier: "com.example.app.SystemTunnel") { firstOutcomes.append($0) }
        activator.activate(extensionIdentifier: "com.example.app.SystemTunnel") { secondOutcomes.append($0) }
        activator.request(submitted[1], didFinishWithResult: .completed)
        XCTAssertEqual(firstOutcomes, [], "系统只回答了第二个请求")
        XCTAssertEqual(secondOutcomes, [.ready])

        let superseded = NSError(
            domain: OSSystemExtensionErrorDomain,
            code: OSSystemExtensionError.requestSuperseded.rawValue
        )
        activator.request(submitted[0], didFailWithError: superseded)
        XCTAssertEqual(firstOutcomes.map { $0.startError?.code }, [superseded.code])
        XCTAssertEqual(secondOutcomes, [.ready])
    }
}
