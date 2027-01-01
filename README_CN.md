# flutter_sing_box

[![pub package](https://img.shields.io/pub/v/flutter_sing_box.svg)](https://pub.dev/packages/flutter_sing_box)
[![license](https://img.shields.io/github/license/clash-sing/flutter_sing_box.svg)](https://github.com/clash-sing/flutter_sing_box/blob/main/LICENSE)

[English](https://github.com/clash-sing/flutter_sing_box/blob/main/README.md) | 中文简体

一个基于 [sing-box](https://github.com/SagerNet/sing-box) 的强大 Flutter 插件，sing-box 是一个通用的代理平台。本插件在 Android（arm64-v8a、armeabi-v7a、x86_64）与 Windows（amd64 与 arm64）平台内置 sing-box `1.14.13` 内核，并在 macOS 平台通过 Swift Package Manager 集成 `libbox-apple` `1.14.13`。

## 🚀 使用此插件的项目

- [**clash-sing**](https://github.com/clash-sing/clash-sing): 一个功能齐全的基于 sing-box 和 Clash 的 GUI 客户端，提供强大直观的用户体验。

## 功能特性

- **VPN / 服务管理**: 在 Android 上通过 VpnService 启停 VPN 服务（支持通过 `CsSettingsStorage().setNotificationLabels()` + `CoreStorage().setDefaultGroup()` 开启通知栏换节点，并在后台重启服务失败时自动发送断开通知）；在 Windows 上以系统服务方式托管 sing-box，提供 `installService()` / `uninstallService()` / `startService()` / `stopService()` / `queryServiceStatus()` 服务生命周期管理接口。
- **双代理模式（Windows）**: Tun 模式（虚拟网卡整机透明代理）与系统代理模式（基于注册表，覆盖遵守系统代理的应用）。
- **高级配置支持**:
  - **原生 sing-box**: 直接支持原生 JSON 配置。旧版 DNS 服务器格式（内核 1.14.0 已移除）在导入时自动升级。
  - **YAML 转 sing-box**: 自动转换 Clash 风格的 YAML 配置——支持 YAML 合并键（`<<:`）、`include-all` / `include-all-proxies`（含 `filter` / `exclude-filter`）与 `nameserver-policy`，自动处理重名节点标签、跳过无成员分组，并在订阅缺少 `select` 分组（或未编写 `proxy-groups`）时自动补齐默认 `proxy` 选择组。
  - **Base64 转 sing-box**: 无缝解析 Base64 编码的订阅链接（兼容 `\r\n` / `\n` / `\r` 换行，自动去重冲突节点标签）。
  - **内置规则集与私有地址直连**: 打包官方 `geoip-cn.srs` / `geosite-cn.srs`，`init()` 时释放到存储根目录；生成的配置通过 `initial_path` 优先引用本地副本，首次连接不再同步下载规则集（远程副本仍按 `update_interval` 在后台更新），并在所有 Clash 模式（含全局模式）下对私有 IP 目的地址（`ip_is_private`）保持直连以正常访问局域网设备。
- **订阅获取与解析**: 下载远程订阅（或读取本地订阅文件）并解析为 sing-box 配置——支持原生 JSON、Clash YAML 与 Base64 链接列表。导入时自动预检并跳过内核会拒收的坏节点，通过 `SubscriptionFetchResult.skippedOutbounds`（及 `SingBoxConfigProvider.provideWithSkipped`）返回被跳过的节点与原因；若跳过后无可用代理节点则直接报错并列出原因。在 Android 与 Windows 上，传入 `kernelInput` 还会在独立进程中用内核对整份配置做保存前检查——自动跳过被内核拒收的节点，仍不通过时抛出 `ConfigRejectedException`；更新订阅时传入 `selected`，若分组当前选中的节点会被跳过并退回直连则抛出 `SelectedNodeRejectedException`。解析无副作用：不落盘不落库，订阅档案的持久化由宿主 App 自行负责（`ProfileService.fetchAndParse`）。
- **Clash API 支持**: 全面支持兼容 Clash 的 API——管理代理与策略组、切换出站节点、测试延迟，并提供基于 WebSocket 的实时日志流与流量流（断线自动重连）。
- **实时监控**: 在 Android、Windows 与 macOS 上通过流（Stream）实时监控日志、代理状态、分组、Clash 模式以及连接状态与流量（上传/下载）。代理生命周期以 `ProxyState` 密封类暴露，其 `ProxyStopped.errMessage` 携带异常停止（启动失败、内核崩溃等）的原因。
- **多协议支持**: 继承 sing-box 对各种协议的支持，包括 Hysteria, TUIC, WireGuard, Shadowsocks 等。

## 平台支持

| 平台 | 支持 | 状态 |
| :--- |:-------:| :--- |
| Android |    ✅    | 生产就绪（arm64-v8a / armeabi-v7a / x86_64） |
| Windows |    ✅    | 生产就绪（amd64 / arm64） |
| macOS |    ✅    | 生产就绪（SwiftPM / NetworkExtension） |
| iOS |    ☐    | 计划中 |
| Linux |    ☐    | 计划中 |

## 环境要求

- Flutter `>=3.44.0` / Dart SDK `^3.12.0`

## 快速开始

### 初始化

在您的 `main()` 函数中初始化插件：

```dart
import 'package:flutter_sing_box/flutter_sing_box.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await FlutterSingBox().init();
  runApp(MyApp());
}
```

### 基础用法

#### 启动 VPN

```dart
try {
  await FlutterSingBox().startVpn();
} catch (e) {
  print("启动 VPN 失败: $e");
}
```

> 自 2.0.0 起，Windows 上的启动失败不再从该 Future 抛出——改为通过 `proxyStateStream` 报告（见下文[监听代理状态](#监听代理状态)）。macOS 的生命周期与异常停止上报同样经由 `proxyStateStream` 下发（见 [macOS 平台说明](#macos-平台说明)）。

#### 停止 VPN

```dart
await FlutterSingBox().stopVpn();
```

#### 监听状态

```dart
FlutterSingBox().connectedStatusStream.listen((status) {
  print("上传: ${status.uplink}, 下载: ${status.downlink}");
});
```

> Android、Windows 与 macOS 均已支持。Windows 端通过 Clash API `/traffic` 推送实时速率与会话累计流量（`memory`、`goroutines` 与连接数字段固定为 `0`）。

#### 监听代理状态

代理生命周期以 `ProxyState` **密封类**形式暴露——`ProxyStopped` / `ProxyStarting` / `ProxyStarted` / `ProxyStopping`——推荐以穷尽模式匹配消费：

```dart
FlutterSingBox().proxyStateStream.listen((state) {
  switch (state) {
    case ProxyStopped(:final errMessage) when errMessage != null:
      print("异常停止: $errMessage");
    case ProxyStopped():
      print("已停止");
    case ProxyStarting():
      print("启动中...");
    case ProxyStarted():
      print("已启动");
    case ProxyStopping():
      print("停止中...");
  }
});
```

`ProxyStopped.errMessage` 非 null 表示服务异常停止（启动失败、内核崩溃等）——在 Android、Windows 与 macOS 上，它都是启动失败的唯一事实来源。

### Android 平台说明

- **通知栏换节点与本地化文案**：在连接前调用 `CsSettingsStorage().setNotificationLabels(NotificationLabels(...))` 写入文案，并通过 `CoreStorage().setDefaultGroup(groupTag)` 写入默认代理组后，常驻通知标题显示当前流量实际走的节点（直连模式显示 `NotificationLabels.direct`）、副标题显示订阅名，并多出一颗操作按钮——可直接切换时为「下一个节点」，否则为「选节点」（打开 App，启动 intent 携带 Boolean extra `ServiceNotification.EXTRA_CHOOSE_NODE`，即 `'com.clashsing.flutter_sing_box.CHOOSE_NODE'`）。未写入文案的 App 保持原有标题与单一「Stop」按钮。
- **后台重启失败断连通知**：已连接状态下重启服务（如后台更新订阅后）未能启动成功，且界面不在前台（或 5 秒内离开前台）时，自动发出独立通知提示已断开（文案可由 `NotificationLabels.lostTitle` / `lostText` / `lostChannel` 指定；点击打开 App，启动 intent 携带 Boolean extra `ServiceNotification.EXTRA_SHOW_HOME`，即 `'com.clashsing.flutter_sing_box.SHOW_HOME'`），重新连上后自动消除。
- **状态推送按需连接**：`connectedStatusStream` 仅在存在 Dart 监听者时才连接原生层每秒一次的状态推送；界面退后台或关屏时取消监听可省电。

### Windows 平台说明

在 Windows 上，sing-box 以系统服务（`clash_sing_service`）方式运行，而非 VPN 服务：

- 首次使用需调用 `installService()` 安装服务（会触发 UAC 提权确认）；可通过 `queryServiceStatus()` 查询服务状态、`uninstallService()` 卸载服务。
- `startVpn()` / `stopVpn()` 通过 helper HTTP API（`/start` / `/stop`）控制 sing-box 进程；Windows 服务本身的启停由 `startService()` / `stopService()` 负责。`startVpn()` / `serviceReload()` 在 Clash API 可连通前保持 `ProxyStarting` 状态，就绪后再发出 `ProxyStarted`，且连接过程中可调用 `stopVpn()` 中止。
- 自 2.0.0 起，`startVpn()` / `serviceReload()` 失败不再抛出异常；失败原因以 `ProxyStopped(errMessage: ...)` 形式经 `proxyStateStream` 发出。
- **内核文件释放容错**：`init()` 释放 `sing-box.exe`、`libcronet.dll` 或 `clash_sing_helper.exe` 失败（磁盘满、文件被占用、目录不可写）时不再抛异常中断启动；未写成的文件可从 `FlutterSingBox().kernelFilesError` 读取（状态流也会同步携带该原因），调用 `retryKernelFiles()` 可重试写入。`kernelFilesError` 非 null 时不要发起连接。
- 通过 `ProxyMode` 提供两种代理模式：`tun`（默认，虚拟网卡整机透明代理）与 `systemProxy`（基于注册表的系统代理：开启前备份原系统代理设置，在断开连接、连接中切回 `tun` 或启动崩溃自愈时自动写回，且不覆盖连接期间被其他软件接管的代理）。mixed 端口首选 `8890`；若被占用（或落在 Windows 系统排除段），插件会依次回退到上次实际生效端口、固定候选端口，最后由操作系统分配空闲端口，并改写 `using_config.json`；系统代理与 Clash API 客户端都跟随实际生效端口。
- **双架构二进制（amd64 / arm64）**：插件同时打包两种架构的 `sing-box.exe` / `libcronet.dll` / `clash_sing_helper.exe`；`init()` 启动时探测机器的**原生**架构（基于 `IsWow64Process2`）并只释放匹配的一套。应用侧保持 amd64 构建、零改动即可——在 arm64 设备（如骁龙笔记本）上，应用 UI 由 Windows 内置的 x64 模拟层运行，而内核与系统服务以原生 arm64 运行。注意双架构打包会相应增大发布体积。
- **Helper 自动更新**：helper >= 0.3.0 时，安装或更新服务会把 `sing-box.exe` / `libcronet.dll` / `clash_sing_helper.exe` 部署到 `%ProgramData%\ClashSing\bin`，并在 `deployment.json` 中记录各文件的 sha256。`hasPendingHelperUpdate()` 将该清单与打包资产的摘要对比（同时检查遗留的 `.old` 与服务安装状态；旧版 helper 退回 `.old` + 服务运行中的兼容判定）。`restartService()`（UAC 提权）在部署过期时改走 `install`——部署、重新注册并启动服务，然后等待新清单生效；部署已是最新时则执行普通重启。任何失败（用户拒绝 UAC、超时、重启出错）时返回 `false` 而不抛异常，调用方可继续使用旧服务。

### macOS 平台说明

macOS 端使用原生 `NETunnelProviderManager` + `Libbox.xcframework`（最低部署目标 **macOS 13.0**），通过 Swift Package Manager 从 `https://github.com/singbox-libbox/libbox-apple.git`（`exact: 1.14.13`）引入依赖；仓库与 pub.dev 包内不包含二进制 `.xcframework`。

- **宿主与扩展生命周期**：`FlutterSingBoxPlugin` 与 `SingBoxTunnelManager` 管理 VPN 配置与生命周期（`startVpn` / `stopVpn` / 经 `sendProviderMessage` 的 `serviceReload` / `NEVPNStatusDidChange`），并通过 `<AppGroup>/last_tunnel_error.json` 与 `fetchLastDisconnectError()` 双通道上报错误。
- **实时状态流**：`SingBoxConnector` 通过 `LibboxCommandClient` 连接 `<AppGroup>/command.sock`，向 5 条 EventChannel（`connected_status_event` / `group_event` / `clash_mode_event` / `log_event` / `proxy_state_event`）推送数据。`proxyStateStream` 为广播流，每个新订阅者都会收到当前状态重放。
- **App Group 共享存储**：Apple 平台上 `init()` 优先查询 `getSharedDirectory`，将 `CoreStorage` 根目录覆写为 App Group 共享容器（未签名时回退到 Documents），自动一次性迁移旧 `Documents/profiles/profile_*.json`，随后释放内置规则集，确保主 App 与 `PacketTunnel` 扩展共享同一目录。
- **实际端口同步**：在 `init()`、`serviceReload()` 或状态进入 `ProxyStarted` 时，插件会读取 `PacketTunnel` 写入的 `<AppGroup>/effective_ports.json` 并同步至 `CsSettingsStorage`。

### Android 32 位（armeabi-v7a）构建

MMKV 2.x 不再支持 32 位 Android。若你的应用需要发布 armeabi-v7a 包（如 32 位 Android TV 盒子），可将 `mmkv` 依赖降级到 1.3.x——本插件对 mmkv 的约束已放宽（`>=1.3.17 <3.0.0`），且原生侧会从 `pubspec.lock` 读取实际解析的 mmkv 版本、自动配对同版 `com.tencent:mmkv` AAR，无需在 Gradle 里手工同步版本：

```yaml
dependencies:
  mmkv: 1.3.17   # 32 位 Android 车道；64 位车道保持 ^2.4.x
```

注意：Dart 侧 mmkv 与原生 AAR 必须同版（两者 cbridge 签名跨大版本不兼容），自动配对机制保证了这一点——请勿在应用 Gradle 里另行手写 mmkv 版本覆盖它。

### 迁移到 4.0.0

- **存储层精简。** `ProfileStorage` 已移除，由 `CoreStorage` 取代：仅保留路径契约（`getStorageDirectory()` / `getProfilePath(id)`）与 Dart↔原生交接键（`using_config` / `selected_profile_name`）。profile 元数据 CRUD（档案列表、选中项、用量元数据）整体移除——订阅数据的事实源与持久化归宿主 App。
- **订阅导入拆分。** `ProfileService.importProfile` 已移除，改用 `ProfileService().fetchAndParse()`：纯「下载 + 解析」，不落盘不落库，返回 `SubscriptionFetchResult` 快照：

  ```dart
  final result = await ProfileService().fetchAndParse(
    link: Uri.parse('https://example.com/subscribe'),
  );
  // result.singBox — 解析后的配置模型；result.skippedOutbounds — 导入时跳过的无效节点；name / userInfo 等为订阅元数据
  // 档案持久化由宿主 App 自行完成。
  ```

- **模型删除。** `Profile` / `TypedProfile` 已删除（`UserInfo` 保留）。
- **Android 原生侧** 改读 `selected_profile_name` 交接键，Kotlin 侧 `Profile` 模型删除。

### 迁移到 2.0.0

- **`ProxyState` 改为密封类**——`ProxyStopped` / `ProxyStarting` / `ProxyStarted` / `ProxyStopping`，各为独立的 `final class`。对旧枚举的穷尽 `switch` 必须迁移为类型模式（`case ProxyStopped():`）；旧式 `== ProxyState.started` 比较通过保留的 `static const` 兼容常量继续可用，`name` / `fromName()` 语义不变。
- **Windows：启动失败不再抛出异常。** `startVpn()` / `serviceReload()` 将失败原因以 `ProxyStopped(errMessage: ...)` 形式经 `proxyStateStream` 发出（同时会把状态机从 `starting` 重置），状态流由此成为启动失败的唯一事实来源。

## 示例

查看 [example](https://github.com/clash-sing/flutter_sing_box/tree/main/example) 目录，了解使用 Riverpod 进行状态管理的完整演示应用程序。

## 贡献

欢迎贡献！如果您遇到任何错误或有功能请求，请随时提交 Pull Request 或开启 issue。

## 许可证

本项目采用 [GPL-3.0 许可证](LICENSE) 授权。
