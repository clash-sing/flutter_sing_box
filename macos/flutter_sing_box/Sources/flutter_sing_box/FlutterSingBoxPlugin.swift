import FlutterMacOS
import Foundation
import Libbox

/// macOS 端 `flutter_sing_box` 原生插件入口：
/// 对接 `flutter_sing_box_method` MethodChannel 与 5 条 EventChannel。
public final class FlutterSingBoxPlugin: NSObject, FlutterPlugin {
    private static let methodChannelName = "flutter_sing_box_method"

    private let sharedDirectoryURL: URL
    private let connector: SingBoxConnector
    private let tunnelManager: SingBoxTunnelManager
    private var isLibboxSetup = false

    public static func register(with registrar: FlutterPluginRegistrar) {
        let channel = FlutterMethodChannel(
            name: methodChannelName,
            binaryMessenger: registrar.messenger
        )
        let instance = FlutterSingBoxPlugin(binaryMessenger: registrar.messenger)
        registrar.addMethodCallDelegate(instance, channel: channel)
    }

    init(binaryMessenger: FlutterBinaryMessenger) {
        self.sharedDirectoryURL = AppGroupConfig.resolveSharedDirectoryURL()
        self.connector = SingBoxConnector(binaryMessenger: binaryMessenger)
        self.tunnelManager = SingBoxTunnelManager(
            connector: connector,
            sharedDirectoryURL: sharedDirectoryURL
        )
        super.init()
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "getSharedDirectory":
            result(sharedDirectoryURL.path)

        case "init":
            setupLibboxIfNeeded()
            tunnelManager.loadExistingManager { error in
                DispatchQueue.main.async {
                    if let error {
                        result(Self.flutterError(from: error))
                    } else {
                        result(nil)
                    }
                }
            }

        case "startVpn":
            setupLibboxIfNeeded()
            tunnelManager.startVpn { error in
                DispatchQueue.main.async {
                    if let error {
                        result(Self.flutterError(from: error))
                    } else {
                        result(nil)
                    }
                }
            }

        case "stopVpn":
            tunnelManager.stopVpn { error in
                DispatchQueue.main.async {
                    if let error {
                        result(Self.flutterError(from: error))
                    } else {
                        result(nil)
                    }
                }
            }

        case "serviceReload":
            tunnelManager.serviceReload { error in
                DispatchQueue.main.async {
                    if let error {
                        result(Self.flutterError(from: error))
                    } else {
                        result(nil)
                    }
                }
            }

        case "setClashMode":
            guard let mode = call.arguments as? String, !mode.isEmpty else {
                result(FlutterError(code: "INVALID_ARGUMENTS", message: "mode 不能为空", details: nil))
                return
            }
            connector.runStandaloneCommand({ client in
                try client.setClashMode(mode)
            }) { error in
                DispatchQueue.main.async {
                    if let error {
                        result(Self.flutterError(from: error))
                    } else {
                        result(nil)
                    }
                }
            }

        case "selectOutbound":
            guard let args = call.arguments as? [String: Any],
                  let groupTag = args["groupTag"] as? String,
                  let outboundTag = args["outboundTag"] as? String else {
                result(FlutterError(code: "INVALID_ARGUMENTS", message: "groupTag 或 outboundTag 缺失", details: nil))
                return
            }
            connector.runStandaloneCommand({ client in
                try client.selectOutbound(groupTag, outboundTag: outboundTag)
            }) { error in
                DispatchQueue.main.async {
                    if let error {
                        result(Self.flutterError(from: error))
                    } else {
                        result(nil)
                    }
                }
            }

        case "setGroupExpand":
            guard let args = call.arguments as? [String: Any],
                  let groupTag = args["groupTag"] as? String,
                  let isExpand = args["isExpand"] as? Bool else {
                result(FlutterError(code: "INVALID_ARGUMENTS", message: "groupTag 或 isExpand 缺失", details: nil))
                return
            }
            connector.runStandaloneCommand({ client in
                try client.setGroupExpand(groupTag, isExpand: isExpand)
            }) { error in
                DispatchQueue.main.async {
                    if let error {
                        result(Self.flutterError(from: error))
                    } else {
                        result(nil)
                    }
                }
            }

        case "urlTest":
            guard let groupTag = call.arguments as? String, !groupTag.isEmpty else {
                result(FlutterError(code: "INVALID_ARGUMENTS", message: "groupTag 不能为空", details: nil))
                return
            }
            connector.runStandaloneCommand({ client in
                try client.urlTest(groupTag)
            }) { error in
                DispatchQueue.main.async {
                    if let error {
                        result(Self.flutterError(from: error))
                    } else {
                        result(nil)
                    }
                }
            }

        case "getSingBoxVersion":
            result(LibboxVersion())

        default:
            result(FlutterMethodNotImplemented)
        }
    }

    private func setupLibboxIfNeeded() {
        guard !isLibboxSetup else { return }
        let workingDir = AppGroupConfig.workingDirectoryURL(base: sharedDirectoryURL)
        let tempDir = AppGroupConfig.tempDirectoryURL(base: sharedDirectoryURL)
        _ = AppGroupConfig.ensureWritableDirectory(workingDir)
        _ = AppGroupConfig.ensureWritableDirectory(tempDir)

        let options = LibboxSetupOptions()
        options.basePath = sharedDirectoryURL.path
        options.workingPath = workingDir.path
        options.tempPath = tempDir.path
        options.fixAndroidStack = false
        #if DEBUG
        options.debug = true
        #else
        options.debug = false
        #endif

        var setupError: NSError?
        LibboxSetup(options, &setupError)
        isLibboxSetup = (setupError == nil)
    }

    private static func flutterError(from error: Error) -> FlutterError {
        let nsError = error as NSError
        if nsError.domain == "VPN_PERMISSION_DENIED"
            || nsError.domain.hasPrefix(SystemExtensionActivationOutcome.errorDomainPrefix) {
            return FlutterError(
                code: nsError.domain,
                message: nsError.localizedDescription,
                details: nil
            )
        }
        return FlutterError(
            code: "NATIVE_ERROR",
            message: nsError.localizedDescription,
            details: nil
        )
    }
}
