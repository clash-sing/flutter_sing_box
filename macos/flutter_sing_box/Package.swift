// swift-tools-version: 5.9
import PackageDescription

let libboxVersion: Version = "1.14.13"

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
        .package(
            url: "https://github.com/singbox-libbox/libbox-apple.git",
            exact: libboxVersion
        ),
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
                .linkedFramework("SystemExtensions"),
                .linkedFramework("SystemConfiguration"),
                .linkedFramework("IOUSBHost"),
                .linkedFramework("AppKit"),
                .linkedLibrary("resolv"),
            ]
        ),
        .testTarget(
            name: "flutter_sing_box_tests",
            dependencies: ["flutter_sing_box"]
        ),
    ]
)
