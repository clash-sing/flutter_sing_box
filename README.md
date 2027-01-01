# flutter_sing_box

[![pub package](https://img.shields.io/pub/v/flutter_sing_box.svg)](https://pub.dev/packages/flutter_sing_box)
[![license](https://img.shields.io/github/license/clash-sing/flutter_sing_box.svg)](https://github.com/clash-sing/flutter_sing_box/blob/main/LICENSE)

English | [中文简体](https://github.com/clash-sing/flutter_sing_box/blob/main/README_CN.md)

A powerful Flutter plugin for [sing-box](https://github.com/SagerNet/sing-box), the universal proxy platform, bundling the sing-box `1.14.13` core on Android (arm64-v8a, armeabi-v7a & x86_64) and Windows (amd64 & arm64), and integrating `libbox-apple` `1.14.13` via Swift Package Manager on macOS.

## 🚀 Projects Using This Plugin

- [**clash-sing**](https://github.com/clash-sing/clash-sing): A full-featured GUI client based on sing-box and Clash, providing a powerful and intuitive user experience.

## Features

- **VPN / Service Management**: Start and stop VPN services on Android (VpnService, with optional notification node switching via `CsSettingsStorage().setNotificationLabels()` + `CoreStorage().setDefaultGroup()` and automatic connection-lost notifications when a background restart fails); on Windows, sing-box is hosted as a system service, with `installService()` / `uninstallService()` / `startService()` / `stopService()` / `queryServiceStatus()` for service lifecycle management.
- **Dual Proxy Modes (Windows)**: Tun mode (system-wide transparent proxying via a virtual network adapter) and System Proxy mode (registry-based, covering apps that respect the system proxy).
- **Advanced Configuration Support**:
    - **Native sing-box**: Direct support for native JSON configurations. Legacy DNS server formats (removed from the core in 1.14.0) are upgraded automatically on import.
    - **YAML to sing-box**: Automatic conversion of Clash-style YAML configurations — supports YAML merge keys (`<<:`), `include-all` / `include-all-proxies` (with `filter` / `exclude-filter`), and `nameserver-policy`, deduplicates colliding node tags, skips empty groups, and synthesizes a default `proxy` selector when a subscription has no `select` group (or omits `proxy-groups`).
    - **Base64 to sing-box**: Seamless parsing of Base64 encoded subscription links (`\r\n` / `\n` / `\r` line endings, with automatic duplicate/reserved tag deduplication).
    - **Bundled Rule Sets & Private-IP Direct Routing**: Official `geoip-cn.srs` / `geosite-cn.srs` are bundled and extracted on `init()`; generated configurations reference the local copies via `initial_path` so the first connection no longer downloads rule sets synchronously (remote copies still update in the background), and route private IP destinations (`ip_is_private`) directly across all Clash modes (including Global mode) so LAN devices remain reachable.
- **Subscription Fetching & Parsing**: Download remote subscriptions (or read local subscription files) and parse them into sing-box configurations — native JSON, Clash YAML and Base64 link lists. Nodes that sing-box would reject are pre-validated and skipped on import, with skipped items and reasons reported via `SubscriptionFetchResult.skippedOutbounds` (`SingBoxConfigProvider.provideWithSkipped`); if no usable proxy outbound remains after skipping, import fails with an explicit summary of the skipped nodes. On Android and Windows, passing `kernelInput` runs an isolated-process whole-config kernel check before saving — skipping nodes rejected by the core, throwing `ConfigRejectedException` if the config still fails, and (when `selected` is provided on update) throwing `SelectedNodeRejectedException` if a group's currently selected node would be dropped and fall back to direct. Parsing is side-effect free: nothing is persisted, and profile storage belongs to the host app (`ProfileService.fetchAndParse`).
- **Clash API Support**: Full support for the Clash-compatible API — manage proxies and groups, select outbounds, test latency, and stream real-time logs and traffic over WebSocket (with automatic reconnection).
- **Real-time Monitoring**: Monitor logs, proxy state, groups, Clash mode, and connection status / traffic (uplink/downlink) via streams on Android, Windows, and macOS. The proxy lifecycle is exposed as a `ProxyState` sealed class, whose `ProxyStopped.errMessage` carries the reason of an abnormal stop (start failure, core crash, etc.).
- **Multi-Protocol Support**: Inherits support for various protocols from sing-box, including Hysteria, TUIC, WireGuard, Shadowsocks, and more.

## Platform Support

| Platform | Support | Status |
| :--- |:-------:| :--- |
| Android |    ✅    | Production Ready (arm64-v8a / armeabi-v7a / x86_64) |
| Windows |    ✅    | Production Ready (amd64 / arm64) |
| macOS |    ✅    | Production Ready (SwiftPM / NetworkExtension) |
| iOS |    ☐    | Planned |
| Linux |    ☐    | Planned |

## Requirements

- Flutter `>=3.44.0` / Dart SDK `^3.12.0`

## Getting Started

### Initialization

Initialize the plugin in your `main()` function:

```dart
import 'package:flutter_sing_box/flutter_sing_box.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await FlutterSingBox().init();
  runApp(MyApp());
}
```

### Basic Usage

#### Start VPN

```dart
try {
  await FlutterSingBox().startVpn();
} catch (e) {
  print("Failed to start VPN: $e");
}
```

> Since 2.0.0, startup failures on Windows are no longer thrown from this future — they are reported via `proxyStateStream` instead (see [Listen to Proxy State](#listen-to-proxy-state) below). macOS follows the same lifecycle/error-reporting pattern via `proxyStateStream` (see [macOS Notes](#macos-notes)).

#### Stop VPN

```dart
await FlutterSingBox().stopVpn();
```

#### Listen to Status

```dart
FlutterSingBox().connectedStatusStream.listen((status) {
  print("Uplink: ${status.uplink}, Downlink: ${status.downlink}");
});
```

> Supported on Android, Windows, and macOS. On Windows, real-time rates and session totals are streamed via Clash API `/traffic` (`memory`, `goroutines` and connection counts remain `0`).

#### Listen to Proxy State

The proxy lifecycle is exposed as a `ProxyState` **sealed class** — `ProxyStopped` / `ProxyStarting` / `ProxyStarted` / `ProxyStopping` — best consumed with exhaustive pattern matching:

```dart
FlutterSingBox().proxyStateStream.listen((state) {
  switch (state) {
    case ProxyStopped(:final errMessage) when errMessage != null:
      print("Abnormally stopped: $errMessage");
    case ProxyStopped():
      print("Stopped");
    case ProxyStarting():
      print("Starting...");
    case ProxyStarted():
      print("Started");
    case ProxyStopping():
      print("Stopping...");
  }
});
```

`ProxyStopped.errMessage` is non-null when the service stopped abnormally (start failure, core crash) — on Android, Windows and macOS, this is the single source of truth for startup failures.

### Android Notes

- **Notification node switching & localized labels**: Call `CsSettingsStorage().setNotificationLabels(NotificationLabels(...))` before connecting and write the default proxy group tag via `CoreStorage().setDefaultGroup(groupTag)`. The foreground notification then shows the active outbound node as its title (`NotificationLabels.direct` in Direct mode) and the profile name as subtext, and adds a second action button — "Next node" when directly switchable, or "Choose node" (opening the app with boolean intent extra `ServiceNotification.EXTRA_CHOOSE_NODE`, `'com.clashsing.flutter_sing_box.CHOOSE_NODE'`) otherwise. Apps that do not write labels keep the default title and single "Stop" button.
- **Background restart-failure alert**: If a service restart while connected (e.g. after a background subscription update) fails while the UI is not in the foreground (or leaves the foreground within 5 seconds), the plugin posts a separate disconnect notification (texts customizable via `NotificationLabels.lostTitle` / `lostText` / `lostChannel`; tapping opens the app with boolean intent extra `ServiceNotification.EXTRA_SHOW_HOME`, `'com.clashsing.flutter_sing_box.SHOW_HOME'`), cleared automatically on the next successful connection.
- **On-demand traffic stream**: `connectedStatusStream` only subscribes to the core's 1 Hz status push while there is at least one Dart listener; cancel the subscription when the UI is hidden or the screen is off to save power.

### Windows Notes

On Windows, sing-box runs as a system service (`clash_sing_service`) instead of a VPN service:

- Call `installService()` once to install the service (this triggers a UAC elevation prompt). Use `queryServiceStatus()` to check its state and `uninstallService()` to remove it.
- `startVpn()` / `stopVpn()` control the sing-box process through the helper HTTP API (`/start` / `/stop`); the Windows service itself is started and stopped with `startService()` / `stopService()`. `startVpn()` / `serviceReload()` remain in `ProxyStarting` until the Clash API becomes reachable before emitting `ProxyStarted`, and `stopVpn()` can stop an in-progress connection.
- Since 2.0.0, `startVpn()` / `serviceReload()` failures no longer throw; the reason is emitted as `ProxyStopped(errMessage: ...)` on `proxyStateStream`.
- **Non-throwing binary extraction**: If `sing-box.exe`, `libcronet.dll`, or `clash_sing_helper.exe` cannot be written to disk during `init()` (disk full, file locked, unwritable directory), `init()` completes normally instead of throwing; `FlutterSingBox().kernelFilesError` lists the missing files (also reported via `proxyStateStream`), and `retryKernelFiles()` retries writing them. Do not connect while `kernelFilesError` is non-null.
- Two proxy modes are available via `ProxyMode`: `tun` (default, system-wide transparent proxying) and `systemProxy` (registry-based system proxy; backs up existing proxy settings before enabling and restores them on disconnect, when switching to `tun`, or during startup crash recovery, without overwriting a proxy taken over by another app while connected). The preferred mixed port is `8890`; if it is occupied (or falls in a Windows excluded port range), the plugin falls back to the last effective port, a fixed candidate list, and finally an OS-assigned free port, rewriting `using_config.json`. The system proxy and Clash API clients follow the actual effective port.
- **Dual-architecture binaries (amd64 / arm64)**: the plugin bundles `sing-box.exe` / `libcronet.dll` / `clash_sing_helper.exe` for both architectures; at startup `init()` detects the machine's **native** architecture (via `IsWow64Process2`) and extracts only the matching set. Your app keeps building as amd64 with zero changes — on arm64 devices (e.g. Snapdragon laptops) the app UI runs under Windows' built-in x64 emulation while the core and the system service run natively as arm64. Note that bundling both architectures increases the packaged size accordingly.
- **Helper self-update**: with helper >= 0.3.0, installing or updating the service deploys `sing-box.exe` / `libcronet.dll` / `clash_sing_helper.exe` to `%ProgramData%\ClashSing\bin` and records their sha256 in `deployment.json`. `hasPendingHelperUpdate()` compares that manifest with the bundled asset digests (plus leftover `.old` files and the service's installed state; older helpers fall back to the legacy `.old` + running check). `restartService()` (UAC-elevated) routes to an `install` when the deployment is stale — deploying, re-registering and starting the service, then waiting for the new manifest to take effect — and otherwise performs a normal restart. It returns `false` on any failure (UAC declined, timeout, restart error) instead of throwing, so callers can keep using the old service.

### macOS Notes

macOS uses native `NETunnelProviderManager` + `Libbox.xcframework` (macOS deployment target **13.0**), distributed via Swift Package Manager from `https://github.com/singbox-libbox/libbox-apple.git` (`exact: 1.14.13`). No binary `.xcframework` files are checked into git or published to pub.dev.

- **Host & extension lifecycle**: `FlutterSingBoxPlugin` and `SingBoxTunnelManager` manage VPN configuration and lifecycle (`startVpn` / `stopVpn` / `serviceReload` via `sendProviderMessage` / `NEVPNStatusDidChange`) with dual-channel error reporting (`<AppGroup>/last_tunnel_error.json` and `fetchLastDisconnectError()`).
- **Real-time streams**: `SingBoxConnector` connects to `<AppGroup>/command.sock` via `LibboxCommandClient` to feed all 5 EventChannels (`connected_status_event` / `group_event` / `clash_mode_event` / `log_event` / `proxy_state_event`). `proxyStateStream` is a broadcast stream that replays the latest state to every new subscriber.
- **App Group shared storage**: On Apple platforms, `init()` queries `getSharedDirectory` first, overrides `CoreStorage` root to the App Group container (falling back to Documents if unsigned), migrates legacy `Documents/profiles/profile_*.json` once, and extracts built-in rule sets so both the host app and the `PacketTunnel` extension share the same directory.
- **Effective ports sync**: After `init()`, `serviceReload()`, or entering `ProxyStarted`, the plugin syncs `<AppGroup>/effective_ports.json` (written by `PacketTunnel`) into `CsSettingsStorage`.

### Android 32-bit (armeabi-v7a) Builds

MMKV 2.x no longer supports 32-bit Android. If your app needs to ship an armeabi-v7a package (e.g. for 32-bit Android TV boxes), you can downgrade the `mmkv` dependency to 1.3.x — this plugin's constraint is relaxed (`>=1.3.17 <3.0.0`), and the native side reads the actually-resolved mmkv version from `pubspec.lock` and automatically pairs the same-version `com.tencent:mmkv` AAR, so you don't need to sync versions manually in Gradle:

```yaml
dependencies:
  mmkv: 1.3.17   # 32-bit Android lane; keep ^2.4.x for the 64-bit lane
```

Note: the Dart-side mmkv and the native AAR must be the same version (their cbridge signatures are incompatible across major versions); the automatic pairing mechanism guarantees this — do not override it by hand-writing an mmkv version in your app's Gradle.

### Migrating to 4.0.0

- **Profile storage trimmed.** `ProfileStorage` is removed; `CoreStorage` replaces it with just the path contract (`getStorageDirectory()` / `getProfilePath(id)`) and the Dart↔native hand-off keys (`using_config` / `selected_profile_name`). Profile metadata CRUD (profile list, selected profile, usage metadata) is gone — the host app now owns profile persistence.
- **Subscription import split.** `ProfileService.importProfile` is removed; use `ProfileService().fetchAndParse()` instead — pure download + parse, nothing is written to disk or key-value storage, returning a `SubscriptionFetchResult` snapshot:

  ```dart
  final result = await ProfileService().fetchAndParse(
    link: Uri.parse('https://example.com/subscribe'),
  );
  // result.singBox — parsed config model; result.skippedOutbounds — invalid nodes skipped on import; name / userInfo / ... — metadata
  // Persisting the profile is up to the host app.
  ```

- **Models removed.** `Profile` / `TypedProfile` are deleted (`UserInfo` remains).
- **Android native side** reads the `selected_profile_name` hand-off key; the Kotlin `Profile` model is deleted.

### Migrating to 2.0.0

- **`ProxyState` is now a sealed class** — `ProxyStopped` / `ProxyStarting` / `ProxyStarted` / `ProxyStopping`, each its own `final class`. Exhaustive `switch`es over the old enum must migrate to type patterns (`case ProxyStopped():`). Legacy `== ProxyState.started`-style comparisons keep working via preserved `static const` compatibility constants, and `name` / `fromName()` keep their original semantics.
- **Windows: startup failures no longer throw.** `startVpn()` / `serviceReload()` emit the failure reason as `ProxyStopped(errMessage: ...)` on `proxyStateStream` (also resetting the state machine from `starting`), making the state stream the single source of truth for startup failures.

## Example

Check out the [example](https://github.com/clash-sing/flutter_sing_box/tree/main/example) directory for a complete demo application using Riverpod for state management.

## Contributing

Contributions are welcome! Please feel free to submit a Pull Request or open an issue if you encounter any bugs or have feature requests.

## License

This project is licensed under the [GPL-3.0 License](LICENSE).
