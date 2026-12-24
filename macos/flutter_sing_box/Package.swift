// swift-tools-version: 5.9
import Foundation
import PackageDescription

let libboxVersion: Version = "1.14.10"

let libboxDependency: Package.Dependency = {
    if let localPath = ProcessInfo.processInfo.environment["LIBBOX_LOCAL_PACKAGE_PATH"],
       !localPath.isEmpty {
        return .package(name: "libbox-apple", path: localPath)
    }
    return .package(
        url: "https://github.com/singbox-libbox/libbox-apple.git",
        exact: libboxVersion
    )
}()

let package = Package(
    name: "flutter_sing_box",
    platforms: [
        .macOS(.v13),
    ],
    products: [
        .library(name: "flutter-sing-box", targets: ["flutter_sing_box"]),
    ],
    dependencies: [
        .package(name: "FlutterFramework", path: "../FlutterFramework"),
        libboxDependency,
    ],
    targets: [
        .target(
            name: "flutter_sing_box",
            dependencies: [
                .product(name: "FlutterFramework", package: "FlutterFramework"),
                .product(name: "Libbox", package: "libbox-apple"),
            ],
            resources: [
                .process("PrivacyInfo.xcprivacy"),
            ],
            linkerSettings: [
                .linkedFramework("NetworkExtension"),
                .linkedFramework("SystemConfiguration"),
                .linkedFramework("IOUSBHost"),
                .linkedFramework("AppKit"),
                .linkedLibrary("resolv"),
            ]
        ),
    ]
)
