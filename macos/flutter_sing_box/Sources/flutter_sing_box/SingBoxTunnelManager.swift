import Foundation
import NetworkExtension

/// 宿主进程侧的 `NETunnelProviderManager` 控制面管理器：
/// 负责创建/加载 VPN 配置、启动/停止隧道、通过 `sendProviderMessage` 触发热重载、
/// 监听 `NEVPNStatusDidChange` 并处理双通道错误上报（`last_tunnel_error.json` + `fetchLastDisconnectError`）。
final class SingBoxTunnelManager {
    private let connector: SingBoxConnector
    private let sharedDirectoryURL: URL
    private let queue = DispatchQueue(label: "com.clashsing.flutter_sing_box.tunnel_manager")
    private let extensionKind = TunnelExtensionKind.detect()
    private lazy var systemExtensionActivator = SystemExtensionActivator(queue: queue)

    private var manager: NETunnelProviderManager?
    private var statusObserver: NSObjectProtocol?
    private var lastStatus: NEVPNStatus = .invalid
    private var hadActiveAttempt = false
    private var wasConnected = false
    private var isUserInitiatedStop = false
    private var startGeneration: UInt64 = 0

    init(connector: SingBoxConnector, sharedDirectoryURL: URL) {
        self.connector = connector
        self.sharedDirectoryURL = sharedDirectoryURL
        observeVPNStatus()
    }

    deinit {
        if let observer = statusObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// 初始化时同步一次已存在的系统 VPN 配置状态（支持 App 重启后自动重连运行中的隧道）。
    func loadExistingManager(completion: ((Error?) -> Void)? = nil) {
        NETunnelProviderManager.loadAllFromPreferences { [weak self] managers, error in
            guard let self else { return }
            if let error {
                completion?(error)
                return
            }
            let targetBundleId = AppGroupConfig.packetTunnelBundleIdentifier
            let matched = managers?.first { manager in
                (manager.protocolConfiguration as? NETunnelProviderProtocol)?
                    .providerBundleIdentifier == targetBundleId
            }
            self.queue.async {
                self.manager = matched
                if let matched {
                    self.handleStatusChange(connection: matched.connection, emitErrorOnDisconnect: false)
                } else {
                    self.lastStatus = .disconnected
                    self.connector.emitProxyState("Stopped")
                }
                completion?(nil)
            }
        }
    }

    /// 启动 VPN 隧道；首次调用会自动创建并保存系统 VPN 配置。
    func startVpn(completion: @escaping (Error?) -> Void) {
        clearLastTunnelErrorFile()
        queue.async { [weak self] in
            guard let self else { return }
            self.startGeneration &+= 1
            let attemptGen = self.startGeneration
            self.isUserInitiatedStop = false

            self.prepareTunnel(attemptGen: attemptGen) { [weak self] result in
                guard let self else { return }
                self.queue.async {
                    // 偏好异步加载/保存期间若用户已取消或发起了新一轮连接，立即放弃本次启动，
                    // 防止回调回来后把已取消的隧道又重新拉起。
                    guard !self.isUserInitiatedStop, self.startGeneration == attemptGen else {
                        completion(nil)
                        return
                    }
                    switch result {
                    case .failure(let error):
                        completion(self.normalizeStartError(error))
                    case .success(let manager):
                        self.manager = manager
                        do {
                            let options = try TunnelStartOptions.make(
                                kind: self.extensionKind,
                                appGroup: AppGroupConfig.appGroupIdentifier,
                                configFileURL: AppGroupConfig.activeConfigFileURL(base: self.sharedDirectoryURL)
                            )
                            try manager.connection.startVPNTunnel(options: options)
                            completion(nil)
                        } catch {
                            completion(self.normalizeStartError(error))
                        }
                    }
                }
            }
        }
    }

    /// 停止 VPN 隧道。
    func stopVpn(completion: @escaping (Error?) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            self.startGeneration &+= 1
            self.isUserInitiatedStop = true
            if let manager = self.manager {
                self.abortIfStarting(manager.connection)
                manager.connection.stopVPNTunnel()
                completion(nil)
                return
            }
            self.loadExistingManager { [weak self] _ in
                guard let self else { return }
                self.queue.async {
                    self.startGeneration &+= 1
                    self.isUserInitiatedStop = true
                    if let connection = self.manager?.connection {
                        self.abortIfStarting(connection)
                        connection.stopVPNTunnel()
                    }
                    completion(nil)
                }
            }
        }
    }

    /// 隧道仍在启动阶段被用户取消时，先向扩展发一条非阻塞 `"abort"` 消息，
    /// 让扩展在 `setTunnelNetworkSettings` / `NWPathMonitor` 等待前快速短路退出。
    private func abortIfStarting(_ connection: NEVPNConnection) {
        guard connection.status == .connecting || connection.status == .reasserting,
              let session = connection as? NETunnelProviderSession,
              let message = "abort".data(using: .utf8) else {
            return
        }
        try? session.sendProviderMessage(message, responseHandler: nil)
    }

    /// 通过 `NETunnelProviderSession.sendProviderMessage` 触发扩展内配置原地热重载。
    func serviceReload(completion: @escaping (Error?) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            guard let session = self.manager?.connection as? NETunnelProviderSession,
                  session.status == .connected else {
                completion(NSError(
                    domain: "flutter_sing_box",
                    code: -2,
                    userInfo: [NSLocalizedDescriptionKey: "VPN 未连接，无法重载配置"]
                ))
                return
            }
            guard let message = "reload".data(using: .utf8) else {
                completion(nil)
                return
            }
            do {
                try session.sendProviderMessage(message) { responseData in
                    guard let responseData,
                          let response = String(data: responseData, encoding: .utf8),
                          response.hasPrefix("ERR:") else {
                        completion(nil)
                        return
                    }
                    let errMessage = String(response.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
                    completion(NSError(
                        domain: "flutter_sing_box",
                        code: -3,
                        userInfo: [NSLocalizedDescriptionKey: errMessage.isEmpty ? "配置重载失败" : errMessage]
                    ))
                }
            } catch {
                completion(error)
            }
        }
    }

    /// 启动前的准备。App 里带的是系统扩展时，先请系统安装，确认可用以后才保存 VPN 配置；
    /// 系统要用户允许、要重启或安装失败时，都作为这一次启动的错误返回。
    private func prepareTunnel(
        attemptGen: UInt64,
        completion: @escaping (Result<NETunnelProviderManager, Error>) -> Void
    ) {
        guard extensionKind == .systemExtension else {
            ensureConfiguredManager(completion: completion)
            return
        }
        systemExtensionActivator.activate(
            extensionIdentifier: AppGroupConfig.packetTunnelBundleIdentifier
        ) { [weak self] outcome in
            guard let self else { return }
            if let error = outcome.startError {
                completion(.failure(error))
                return
            }
            // 安装期间用户已取消：不再弹出添加 VPN 配置的系统提示
            guard !self.isUserInitiatedStop, self.startGeneration == attemptGen else {
                completion(.failure(CancellationError()))
                return
            }
            self.ensureConfiguredManager(completion: completion)
        }
    }

    private func ensureConfiguredManager(completion: @escaping (Result<NETunnelProviderManager, Error>) -> Void) {
        NETunnelProviderManager.loadAllFromPreferences { managers, error in
            if let error {
                completion(.failure(error))
                return
            }
            let targetBundleId = AppGroupConfig.packetTunnelBundleIdentifier
            let manager = managers?.first { item in
                (item.protocolConfiguration as? NETunnelProviderProtocol)?
                    .providerBundleIdentifier == targetBundleId
            } ?? NETunnelProviderManager()

            let proto = (manager.protocolConfiguration as? NETunnelProviderProtocol) ?? NETunnelProviderProtocol()
            proto.providerBundleIdentifier = targetBundleId
            proto.serverAddress = "sing-box"
            proto.includeAllNetworks = false

            manager.protocolConfiguration = proto
            manager.localizedDescription = AppGroupConfig.tunnelDisplayName
            manager.isEnabled = true

            manager.saveToPreferences { saveError in
                if let saveError {
                    completion(.failure(saveError))
                    return
                }
                manager.loadFromPreferences { loadError in
                    if let loadError {
                        completion(.failure(loadError))
                        return
                    }
                    completion(.success(manager))
                }
            }
        }
    }

    private func observeVPNStatus() {
        statusObserver = NotificationCenter.default.addObserver(
            forName: .NEVPNStatusDidChange,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            guard let self,
                  let connection = notification.object as? NEVPNConnection else {
                return
            }
            self.queue.async {
                // 仅响应当前宿主扩展对应的连接事件
                if let activeManager = self.manager, activeManager.connection !== connection {
                    return
                }
                self.handleStatusChange(connection: connection, emitErrorOnDisconnect: true)
            }
        }
    }

    private func handleStatusChange(connection: NEVPNConnection, emitErrorOnDisconnect: Bool) {
        let newStatus = connection.status
        lastStatus = newStatus

        switch newStatus {
        case .connecting:
            hadActiveAttempt = true
            wasConnected = false
            connector.emitProxyState("Starting")
        case .reasserting:
            hadActiveAttempt = true
            connector.emitProxyState("Starting")
        case .connected:
            hadActiveAttempt = true
            wasConnected = true
            isUserInitiatedStop = false
            connector.emitProxyState("Started")
            connector.connect()
        case .disconnecting:
            // 保留 hadActiveAttempt：扩展启动失败时会依次经历 connecting → disconnecting → disconnected。
            // 仅已建立连接或用户主动取消时才向外发送 "Stopping"，避免启动失败被误判为「断开出错」。
            if wasConnected || isUserInitiatedStop {
                connector.emitProxyState("Stopping")
            }
        case .disconnected, .invalid:
            connector.disconnect()
            let shouldReportError = emitErrorOnDisconnect && hadActiveAttempt && !isUserInitiatedStop
            hadActiveAttempt = false
            wasConnected = false
            isUserInitiatedStop = false
            if shouldReportError {
                reportDisconnectReason(connection: connection)
            } else {
                connector.emitProxyState("Stopped")
            }
        @unknown default:
            connector.emitProxyState("Stopped")
        }
    }

    private func reportDisconnectReason(connection: NEVPNConnection) {
        // 通道 1：优先读取扩展写入的 `<AppGroup>/last_tunnel_error.json`
        if let record = consumeLastTunnelErrorFile() {
            connector.emitProxyError(record.message)
            return
        }
        // 通道 2：兜底读取系统记录的断开错误（macOS 13.0+）
        connection.fetchLastDisconnectError { [weak self] error in
            guard let self else { return }
            if let error {
                let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
                if !message.isEmpty {
                    self.connector.emitProxyError(message)
                    return
                }
            }
            self.connector.emitProxyState("Stopped")
        }
    }

    private func clearLastTunnelErrorFile() {
        let fileURL = AppGroupConfig.lastTunnelErrorFileURL(base: sharedDirectoryURL)
        try? FileManager.default.removeItem(at: fileURL)
    }

    private func consumeLastTunnelErrorFile() -> TunnelErrorRecord? {
        let fileURL = AppGroupConfig.lastTunnelErrorFileURL(base: sharedDirectoryURL)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return nil
        }
        defer {
            try? FileManager.default.removeItem(at: fileURL)
        }
        guard let data = try? Data(contentsOf: fileURL),
              let record = try? JSONDecoder().decode(TunnelErrorRecord.self, from: data),
              !record.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        // 忽略超过 60 秒的陈旧错误文件
        if Date().timeIntervalSince1970 - record.timestamp > 60 {
            return nil
        }
        return record
    }

    private func normalizeStartError(_ error: Error) -> NSError {
        let nsError = error as NSError
        if nsError.domain == NEVPNErrorDomain {
            let code = NEVPNError.Code(rawValue: nsError.code)
            if code == .configurationReadWriteFailed
                || code == .configurationDisabled
                || code == .configurationInvalid {
                return NSError(
                    domain: "VPN_PERMISSION_DENIED",
                    code: nsError.code,
                    userInfo: [NSLocalizedDescriptionKey: nsError.localizedDescription]
                )
            }
        }
        return nsError
    }
}
