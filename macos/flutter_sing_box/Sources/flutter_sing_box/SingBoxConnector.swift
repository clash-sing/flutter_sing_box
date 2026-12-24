import FlutterMacOS
import Foundation
import Libbox

/// 负责在宿主进程侧连接 `PacketTunnel` 暴露的 `<AppGroup>/command.sock`，
/// 并将实时状态、策略组、Clash 模式、日志与代理生命周期状态通过 5 条 EventChannel 推送给 Dart 层。
final class SingBoxConnector: NSObject {
    private static let eventChannelConnectedStatus = "connected_status_event"
    private static let eventChannelGroup = "group_event"
    private static let eventChannelClashMode = "clash_mode_event"
    private static let eventChannelLog = "log_event"
    private static let eventChannelProxyState = "proxy_state_event"

    private let workQueue = DispatchQueue(label: "com.clashsing.flutter_sing_box.connector")
    private let stateLock = NSLock()

    private var statusSink: FlutterEventSink?
    private var groupSink: FlutterEventSink?
    private var clashModeSink: FlutterEventSink?
    private var logSink: FlutterEventSink?
    private var proxyStateSink: FlutterEventSink?

    private var lastProxyStateName: String = "Stopped"
    private var lastGroupsJson: String?
    private var lastClashMode: ClientClashModePayload?

    private var commandClient: LibboxCommandClient?
    private var connectWorkItem: DispatchWorkItem?
    private var isConnectedDesired = false
    private var connectionToken: UInt64 = 0

    private var streamHandlers: [ChannelStreamHandler] = []

    init(binaryMessenger: FlutterBinaryMessenger) {
        super.init()
        registerEventChannels(messenger: binaryMessenger)
    }

    private func registerEventChannels(messenger: FlutterBinaryMessenger) {
        let statusHandler = ChannelStreamHandler(
            onListen: { [weak self] sink in
                self?.withLock { self?.statusSink = sink }
            },
            onCancel: { [weak self] in
                self?.withLock { self?.statusSink = nil }
            }
        )
        FlutterEventChannel(name: Self.eventChannelConnectedStatus, binaryMessenger: messenger)
            .setStreamHandler(statusHandler)
        streamHandlers.append(statusHandler)

        let groupHandler = ChannelStreamHandler(
            onListen: { [weak self] sink in
                guard let self else { return }
                let cached = self.withLock { () -> String? in
                    self.groupSink = sink
                    return self.lastGroupsJson
                }
                if let cached {
                    DispatchQueue.main.async { sink(cached) }
                }
            },
            onCancel: { [weak self] in
                self?.withLock { self?.groupSink = nil }
            }
        )
        FlutterEventChannel(name: Self.eventChannelGroup, binaryMessenger: messenger)
            .setStreamHandler(groupHandler)
        streamHandlers.append(groupHandler)

        let clashModeHandler = ChannelStreamHandler(
            onListen: { [weak self] sink in
                guard let self else { return }
                let cached = self.withLock { () -> ClientClashModePayload? in
                    self.clashModeSink = sink
                    return self.lastClashMode
                }
                if let cached, let json = ClientPayloadEncoder.encodeToString(cached) {
                    DispatchQueue.main.async { sink(json) }
                }
            },
            onCancel: { [weak self] in
                self?.withLock { self?.clashModeSink = nil }
            }
        )
        FlutterEventChannel(name: Self.eventChannelClashMode, binaryMessenger: messenger)
            .setStreamHandler(clashModeHandler)
        streamHandlers.append(clashModeHandler)

        let logHandler = ChannelStreamHandler(
            onListen: { [weak self] sink in
                self?.withLock { self?.logSink = sink }
            },
            onCancel: { [weak self] in
                self?.withLock { self?.logSink = nil }
            }
        )
        FlutterEventChannel(name: Self.eventChannelLog, binaryMessenger: messenger)
            .setStreamHandler(logHandler)
        streamHandlers.append(logHandler)

        let proxyStateHandler = ChannelStreamHandler(
            onListen: { [weak self] sink in
                guard let self else { return }
                let cached = self.withLock { () -> String in
                    self.proxyStateSink = sink
                    return self.lastProxyStateName
                }
                DispatchQueue.main.async { sink(cached) }
            },
            onCancel: { [weak self] in
                self?.withLock { self?.proxyStateSink = nil }
            }
        )
        FlutterEventChannel(name: Self.eventChannelProxyState, binaryMessenger: messenger)
            .setStreamHandler(proxyStateHandler)
        streamHandlers.append(proxyStateHandler)
    }

    /// 推送正常的代理生命周期状态（`"Stopped"` / `"Starting"` / `"Started"` / `"Stopping"`）。
    func emitProxyState(_ stateName: String) {
        let sink = withLock { () -> FlutterEventSink? in
            lastProxyStateName = stateName
            return proxyStateSink
        }
        guard let sink else { return }
        DispatchQueue.main.async {
            sink(stateName)
        }
    }

    /// 推送异常停止错误（Dart 侧转为 `ProxyStopped(errMessage: message)`）。
    func emitProxyError(_ message: String) {
        let sink = withLock { () -> FlutterEventSink? in
            lastProxyStateName = "Stopped"
            return proxyStateSink
        }
        guard let sink else { return }
        DispatchQueue.main.async {
            sink(FlutterError(code: "Stopped", message: message, details: nil))
        }
    }

    /// 连接 `PacketTunnel` 的 `command.sock` 并订阅 Status / Group / ClashMode / Log 四个流。
    func connect() {
        workQueue.async { [weak self] in
            guard let self else { return }
            self.isConnectedDesired = true
            self.connectionToken &+= 1
            let token = self.connectionToken
            self.closeActiveClientLocked()
            self.scheduleConnectAttempt(token: token, attempt: 0)
        }
    }

    /// 断开与 `command.sock` 的连接并清空实时缓存。
    func disconnect() {
        workQueue.async { [weak self] in
            guard let self else { return }
            self.isConnectedDesired = false
            self.connectionToken &+= 1
            self.connectWorkItem?.cancel()
            self.connectWorkItem = nil
            self.closeActiveClientLocked()
            self.withLock {
                self.lastGroupsJson = nil
                self.lastClashMode = nil
            }
        }
    }

    /// 通过独立短连接执行控制指令（不依赖长连接状态）。
    func runStandaloneCommand(_ action: @escaping (LibboxCommandClient) throws -> Void, completion: @escaping (Error?) -> Void) {
        workQueue.async {
            guard let client = LibboxNewStandaloneCommandClient() else {
                completion(NSError(
                    domain: "flutter_sing_box",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: "无法创建 LibboxCommandClient 实例"]
                ))
                return
            }
            do {
                try action(client)
                completion(nil)
            } catch {
                completion(error)
            }
        }
    }

    private func closeActiveClientLocked() {
        if let client = commandClient {
            try? client.disconnect()
            commandClient = nil
        }
    }

    private func scheduleConnectAttempt(token: UInt64, attempt: Int) {
        guard isConnectedDesired, token == connectionToken else { return }

        let options = LibboxCommandClientOptions()
        options.statusInterval = 1_000_000_000 // 1 秒
        options.addCommand(LibboxCommandStatus)
        options.addCommand(LibboxCommandGroup)
        options.addCommand(LibboxCommandClashMode)
        options.addCommand(LibboxCommandLog)

        guard let client = LibboxNewCommandClient(self, options) else {
            return
        }
        do {
            try client.connect()
            commandClient = client
        } catch {
            try? client.disconnect()
            let maxAttempts = 12
            guard attempt < maxAttempts else { return }
            let delaySeconds = min(0.2 * Double(attempt + 1), 1.0)
            let workItem = DispatchWorkItem { [weak self] in
                self?.scheduleConnectAttempt(token: token, attempt: attempt + 1)
            }
            connectWorkItem = workItem
            workQueue.asyncAfter(deadline: .now() + delaySeconds, execute: workItem)
        }
    }

    private func withLock<T>(_ block: () -> T) -> T {
        stateLock.lock()
        defer { stateLock.unlock() }
        return block()
    }
}

extension SingBoxConnector: LibboxCommandClientHandlerProtocol {
    func connected() {}

    func disconnected(_ message: String?) {
        workQueue.async { [weak self] in
            guard let self, self.isConnectedDesired else { return }
            let token = self.connectionToken
            self.closeActiveClientLocked()
            let workItem = DispatchWorkItem { [weak self] in
                self?.scheduleConnectAttempt(token: token, attempt: 0)
            }
            self.connectWorkItem = workItem
            self.workQueue.asyncAfter(deadline: .now() + 0.5, execute: workItem)
        }
    }

    func setDefaultLogLevel(_ level: Int32) {}

    func clearLogs() {}

    func writeLogs(_ messageList: (any LibboxLogIteratorProtocol)?) {
        guard let messageList else { return }
        let sink = withLock { logSink }
        guard let sink else { return }
        var logs: [ClientLogPayload] = []
        while messageList.hasNext() {
            if let entry = messageList.next() {
                logs.append(ClientLogPayload(entry: entry))
            }
        }
        guard !logs.isEmpty, let json = ClientPayloadEncoder.encodeToString(logs) else { return }
        DispatchQueue.main.async {
            sink(json)
        }
    }

    func writeStatus(_ message: LibboxStatusMessage?) {
        guard let message else { return }
        let sink = withLock { statusSink }
        guard let sink else { return }
        let payload = ClientStatusPayload(message: message)
        guard let json = ClientPayloadEncoder.encodeToString(payload) else { return }
        DispatchQueue.main.async {
            sink(json)
        }
    }

    func writeGroups(_ message: (any LibboxOutboundGroupIteratorProtocol)?) {
        guard let message else { return }
        var groups: [ClientGroupPayload] = []
        while message.hasNext() {
            if let group = message.next() {
                groups.append(ClientGroupPayload(group: group))
            }
        }
        guard let json = ClientPayloadEncoder.encodeToString(groups) else { return }
        let sink = withLock { () -> FlutterEventSink? in
            lastGroupsJson = json
            return groupSink
        }
        guard let sink else { return }
        DispatchQueue.main.async {
            sink(json)
        }
    }

    func initializeClashMode(_ modeList: (any LibboxStringIteratorProtocol)?, currentMode: String?) {
        var modes: [String] = []
        if let modeList {
            while modeList.hasNext() {
                modes.append(modeList.next())
            }
        }
        let payload = ClientClashModePayload(modes: modes, currentMode: currentMode ?? "")
        guard let json = ClientPayloadEncoder.encodeToString(payload) else { return }
        let sink = withLock { () -> FlutterEventSink? in
            lastClashMode = payload
            return clashModeSink
        }
        guard let sink else { return }
        DispatchQueue.main.async {
            sink(json)
        }
    }

    func updateClashMode(_ newMode: String?) {
        guard let newMode else { return }
        let result = withLock { () -> (ClientClashModePayload?, FlutterEventSink?) in
            guard var current = lastClashMode else { return (nil, nil) }
            current.currentMode = newMode
            lastClashMode = current
            return (current, clashModeSink)
        }
        guard let payload = result.0,
              let sink = result.1,
              let json = ClientPayloadEncoder.encodeToString(payload) else { return }
        DispatchQueue.main.async {
            sink(json)
        }
    }

    func write(_ events: LibboxConnectionEvents?) {}

    func writeOutbounds(_ message: (any LibboxOutboundGroupItemIteratorProtocol)?) {}
}

private final class ChannelStreamHandler: NSObject, FlutterStreamHandler {
    private let onListenBlock: (@escaping FlutterEventSink) -> Void
    private let onCancelBlock: () -> Void

    init(
        onListen: @escaping (@escaping FlutterEventSink) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.onListenBlock = onListen
        self.onCancelBlock = onCancel
    }

    func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        onListenBlock(events)
        return nil
    }

    func onCancel(withArguments arguments: Any?) -> FlutterError? {
        onCancelBlock()
        return nil
    }
}
