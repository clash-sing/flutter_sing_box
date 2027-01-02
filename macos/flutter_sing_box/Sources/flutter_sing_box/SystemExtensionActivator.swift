import Foundation
import SystemExtensions

/// 提交一次系统扩展安装请求后，系统给出的回答。
enum SystemExtensionActivationOutcome: Equatable {
    /// 扩展已启用，可以启动隧道。
    case ready
    /// 要用户在系统设置里允许。请求仍留在系统里，允许以后要再连接一次。
    case needsUserApproval
    /// 要重启电脑才生效。
    case needsReboot
    case failed(code: Int, reason: String)

    /// 不能继续启动隧道时的错误；`ready` 时为 nil。
    /// `domain` 会作为 `FlutterError.code` 交给 Dart。
    var startError: NSError? {
        switch self {
        case .ready:
            return nil
        case .needsUserApproval:
            return Self.makeError("NEEDS_APPROVAL", code: -1, "系统扩展还没有获得允许，请在系统设置里允许，然后重新连接")
        case .needsReboot:
            return Self.makeError("NEEDS_REBOOT", code: -1, "系统扩展要重启电脑以后才能使用")
        case .failed(let code, let reason):
            return Self.makeError("FAILED", code: code, "系统扩展没有装上：\(reason)（错误码 \(code)）")
        }
    }

    static let errorDomainPrefix = "SYSTEM_EXTENSION_"

    private static func makeError(_ name: String, code: Int, _ message: String) -> NSError {
        NSError(
            domain: errorDomainPrefix + name,
            code: code,
            userInfo: [NSLocalizedDescriptionKey: message]
        )
    }
}

/// 向系统提交系统扩展的安装请求。
/// 每次请求只回答一次；[activate] 和系统的回调都在 [queue] 上执行。
final class SystemExtensionActivator: NSObject, OSSystemExtensionRequestDelegate {
    typealias Completion = (SystemExtensionActivationOutcome) -> Void

    private let queue: DispatchQueue
    private let submit: (OSSystemExtensionRequest) -> Void
    private var pending: [(request: OSSystemExtensionRequest, completion: Completion)] = []

    init(
        queue: DispatchQueue,
        submit: @escaping (OSSystemExtensionRequest) -> Void = OSSystemExtensionManager.shared.submitRequest
    ) {
        self.queue = queue
        self.submit = submit
    }

    func activate(extensionIdentifier: String, completion: @escaping Completion) {
        let request = OSSystemExtensionRequest.activationRequest(
            forExtensionWithIdentifier: extensionIdentifier,
            queue: queue
        )
        request.delegate = self
        pending.append((request, completion))
        submit(request)
    }

    private func finish(_ request: OSSystemExtensionRequest, _ outcome: SystemExtensionActivationOutcome) {
        // 等待用户允许时已经回答过：用户之后允许或拒绝，不再回答第二次
        guard let index = pending.firstIndex(where: { $0.request === request }) else { return }
        pending.remove(at: index).completion(outcome)
    }

    // MARK: - OSSystemExtensionRequestDelegate

    /// 总是换成 App 里带的那一份。已装的扩展版本号（`CFBundleVersion` 或 `CFBundleShortVersionString`）
    /// 不同时，系统才会调用这里，所以改了扩展的代码，要改版本号才能换上。
    /// 打开系统扩展开发者模式后，版本号相同也会调用。
    func request(
        _ request: OSSystemExtensionRequest,
        actionForReplacingExtension existing: OSSystemExtensionProperties,
        withExtension ext: OSSystemExtensionProperties
    ) -> OSSystemExtensionRequest.ReplacementAction {
        .replace
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        finish(request, .needsUserApproval)
    }

    func request(
        _ request: OSSystemExtensionRequest,
        didFinishWithResult result: OSSystemExtensionRequest.Result
    ) {
        switch result {
        case .completed:
            finish(request, .ready)
        case .willCompleteAfterReboot:
            finish(request, .needsReboot)
        @unknown default:
            finish(request, .failed(code: result.rawValue, reason: "系统返回了未知的结果"))
        }
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        let nsError = error as NSError
        var reason = nsError.localizedDescription
        if nsError.domain == OSSystemExtensionErrorDomain,
           nsError.code == OSSystemExtensionError.unsupportedParentBundleLocation.rawValue {
            reason = "请先把 App 移到「应用程序」文件夹"
        }
        finish(request, .failed(code: nsError.code, reason: reason))
    }
}
