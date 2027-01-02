import XCTest

@testable import flutter_sing_box

final class TunnelStartOptionsTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tunnel_start_options_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private var configURL: URL { AppGroupConfig.activeConfigFileURL(base: directory) }

    func testAppExtensionOptionsStayUnchanged() throws {
        let options = try TunnelStartOptions.make(
            kind: .appExtension, appGroup: "TEAM.com.example.app", configFileURL: configURL)

        XCTAssertEqual(options, ["appGroup": "TEAM.com.example.app" as NSString])
    }

    func testSystemExtensionOptionsCarryWholeConfig() throws {
        let config = #"{"outbounds":[{"tag":"节点-a"}]}"#
        try config.write(to: configURL, atomically: true, encoding: .utf8)

        let options = try TunnelStartOptions.make(
            kind: .systemExtension, appGroup: "TEAM.com.example.app", configFileURL: configURL)

        XCTAssertEqual(options["configContent"] as? String, config)
        XCTAssertEqual(options["appGroup"] as? String, "TEAM.com.example.app")
    }

    func testSystemExtensionReportsMissingConfigBeforeStarting() {
        XCTAssertThrowsError(try TunnelStartOptions.make(
            kind: .systemExtension, appGroup: "TEAM.com.example.app", configFileURL: configURL)
        ) { error in
            XCTAssertTrue(error.localizedDescription.contains("read config at \(configURL.path)"))
        }
    }

    func testSystemExtensionReportsBlankConfigBeforeStarting() throws {
        try " \n".write(to: configURL, atomically: true, encoding: .utf8)

        XCTAssertThrowsError(try TunnelStartOptions.make(
            kind: .systemExtension, appGroup: "TEAM.com.example.app", configFileURL: configURL)
        ) { error in
            XCTAssertTrue(error.localizedDescription.contains("read config at \(configURL.path)"))
        }
    }

    func testKindFollowsWhatTheAppBundleContains() throws {
        XCTAssertEqual(TunnelExtensionKind.detect(appBundleURL: directory), .appExtension)

        let plugIns = directory.appendingPathComponent("Contents/PlugIns/PacketTunnel.appex")
        try FileManager.default.createDirectory(at: plugIns, withIntermediateDirectories: true)
        XCTAssertEqual(TunnelExtensionKind.detect(appBundleURL: directory), .appExtension)

        let systemExtension = directory.appendingPathComponent(
            "Contents/Library/SystemExtensions/com.example.app.SystemTunnel.systemextension")
        try FileManager.default.createDirectory(at: systemExtension, withIntermediateDirectories: true)
        XCTAssertEqual(TunnelExtensionKind.detect(appBundleURL: directory), .systemExtension)
    }
}
