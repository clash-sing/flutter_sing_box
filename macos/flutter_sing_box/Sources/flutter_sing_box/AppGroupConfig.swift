import Foundation

/// 从宿主 App 的 `Info.plist` 动态读取 Bundle / Team / App Group 标识，
/// 并解析主 App 与 PacketTunnel 扩展共享的容器路径。
enum AppGroupConfig {
    /// 宿主 App 基础 Bundle ID（对应宿主 xcconfig 的 `BASE_BUNDLE_IDENTIFIER`）。
    static var baseBundleIdentifier: String {
        if let configured = infoString(forKey: "BaseBundleIdentifier"), !configured.isEmpty {
            return configured
        }
        return Bundle.main.bundleIdentifier ?? "com.clashsing.app"
    }

    /// 隧道扩展 Bundle ID（对应宿主 xcconfig 的 `PACKET_TUNNEL_BUNDLE_IDENTIFIER`）。
    static var packetTunnelBundleIdentifier: String {
        if let configured = infoString(forKey: "PacketTunnelBundleIdentifier"), !configured.isEmpty {
            return configured
        }
        return "\(baseBundleIdentifier).PacketTunnel"
    }

    /// 签名 Team ID（未签名构建为空字符串）。
    static var teamIdentifier: String {
        infoString(forKey: "AppTeamIdentifier") ?? ""
    }

    /// macOS App Group 标识（格式：`<TeamID>.<BASE_BUNDLE_IDENTIFIER>`）。
    static var appGroupIdentifier: String {
        if let raw = infoString(forKey: "AppGroupIdentifier"),
           !raw.isEmpty,
           !raw.hasPrefix(".") {
            return raw
        }
        if !teamIdentifier.isEmpty {
            return "\(teamIdentifier).\(baseBundleIdentifier)"
        }
        return baseBundleIdentifier
    }

    /// 隧道配置在系统设置中展示的本地化名称。
    static var tunnelDisplayName: String {
        if let displayName = infoString(forKey: "CFBundleDisplayName"), !displayName.isEmpty {
            return displayName
        }
        if let bundleName = infoString(forKey: "CFBundleName"), !bundleName.isEmpty {
            return bundleName
        }
        return "Clash Sing"
    }

    /// 主 App 与 PacketTunnel 共享的根目录；若未签名或容器不可写，则降级到用户 Documents 目录。
    static func resolveSharedDirectoryURL() -> URL {
        let fm = FileManager.default
        if let containerURL = fm.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier),
           ensureWritableDirectory(containerURL) {
            return containerURL
        }
        let fallback = fm.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        _ = ensureWritableDirectory(fallback)
        return fallback
    }

    static func workingDirectoryURL(base: URL) -> URL {
        base.appendingPathComponent("working", isDirectory: true)
    }

    static func tempDirectoryURL(base: URL) -> URL {
        base.appendingPathComponent("temp", isDirectory: true)
    }

    /// Dart 端写入的当前生效配置（文件名与 `CoreStorage` 保持一致）。
    static func activeConfigFileURL(base: URL) -> URL {
        base.appendingPathComponent("using_config.json", isDirectory: false)
    }

    static func lastTunnelErrorFileURL(base: URL) -> URL {
        base.appendingPathComponent("last_tunnel_error.json", isDirectory: false)
    }

    @discardableResult
    static func ensureWritableDirectory(_ url: URL) -> Bool {
        let fm = FileManager.default
        do {
            if !fm.fileExists(atPath: url.path) {
                try fm.createDirectory(at: url, withIntermediateDirectories: true)
            }
            // 不使用 FileManager.isWritableFile(atPath:)：该方法忽略 macOS App Sandbox 动态扩展，
            // 对 App Group 容器根目录会误判为不可写；改为真实写入并立即删除唯一探针文件。
            let probeURL = url.appendingPathComponent(".probe_\(UUID().uuidString)", isDirectory: false)
            try Data().write(to: probeURL, options: .atomic)
            try? fm.removeItem(at: probeURL)
            return true
        } catch {
            return false
        }
    }

    private static func infoString(forKey key: String) -> String? {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: key) as? String else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
