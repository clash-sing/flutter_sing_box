import Foundation

/// 宿主 App 里带的是哪一种隧道扩展。
enum TunnelExtensionKind {
    /// `Contents/PlugIns/*.appex`：和 App 是同一个用户，通过 App Group 目录读配置。
    case appExtension
    /// `Contents/Library/SystemExtensions/*.systemextension`：以 root 运行，读不到 App 的目录。
    case systemExtension

    static func detect(appBundleURL: URL = Bundle.main.bundleURL) -> TunnelExtensionKind {
        let directory = appBundleURL.appendingPathComponent("Contents/Library/SystemExtensions", isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.contains { $0.hasSuffix(".systemextension") } ? .systemExtension : .appExtension
    }
}

/// `startVPNTunnel(options:)` 的参数。键名要和宿主工程里扩展读取的一致。
enum TunnelStartOptions {
    static let appGroupKey = "appGroup"
    /// 生效配置的全文，只在系统扩展时带上。
    static let configContentKey = "configContent"

    static func make(
        kind: TunnelExtensionKind,
        appGroup: String,
        configFileURL: URL
    ) throws -> [String: NSObject] {
        var options: [String: NSObject] = [appGroupKey: appGroup as NSString]
        if kind == .systemExtension {
            options[configContentKey] = try readConfig(at: configFileURL) as NSString
        }
        return options
    }

    private static func readConfig(at url: URL) throws -> String {
        let content: String
        do {
            content = try String(contentsOf: url, encoding: .utf8)
        } catch {
            throw makeError(url, error.localizedDescription)
        }
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw makeError(url, "file is empty")
        }
        return content
    }

    /// 写法和其它平台读不到配置时一致（`read config at <路径>: <原因>`），App 靠它归类。
    private static func makeError(_ url: URL, _ reason: String) -> NSError {
        NSError(
            domain: "flutter_sing_box",
            code: -4,
            userInfo: [NSLocalizedDescriptionKey: "read config at \(url.path): \(reason)"]
        )
    }
}
