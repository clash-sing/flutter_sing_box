# AGENTS.md

This file provides guidance to AI coding agents (e.g. Claude Code) when working with code in this repository.

## Project Overview

Flutter plugin wrapping [sing-box](https://github.com/SagerNet/sing-box) for VPN proxy functionality. Android, Windows, and macOS are production-ready. macOS uses native `NETunnelProviderManager` + `Libbox.xcframework` (distributed via SwiftPM from `https://github.com/singbox-libbox/libbox-apple.git`) over App Group shared storage and `command.sock`. iOS is planned — `pubspec.yaml` already declares the `ios` platform (sharing the MethodChannel `dartPluginClass`), but the native side (`ios/Classes/FlutterSingBoxPlugin.swift`) is only the Flutter plugin scaffold stub (Linux not started).

- **Plugin package**: `com.clashsing.flutter_sing_box`
- **Dart SDK**: ^3.12.0, **Flutter**: >=3.44.0
- **License**: GPL-3.0
- Android/macOS/iOS use the native method-channel implementation (`MethodChannelFlutterSingBox`); Windows is implemented **entirely in Dart** on top of bundled external binaries (see Windows Side below).

## Build & Development Commands

```bash
# 依赖安装
flutter pub get

# 代码生成（修改 @JsonSerializable 模型后必须运行）
# 注：新版 build_runner 默认删除冲突输出，旧参数 --delete-conflicting-outputs 已被移除，传入会警告并忽略
dart run build_runner build

# 持续监听并生成
dart run build_runner watch

# 静态分析
flutter analyze --fatal-infos

# 测试（全部）
flutter test

# 单个测试文件 / 单个用例
flutter test test/proxy_mode_test.dart
flutter test --plain-name "用例名称"
```

- `build.yaml` excludes `example/**` on purpose: desktop builds create `example/windows/flutter/ephemeral/.plugin_symlinks` symlinks that make build_runner pick up third-party plugin sources as this package's, breaking the build — don't remove that exclusion.
- Android native (Kotlin) unit tests run through the example app: `cd example/android && ./gradlew testDebugUnitTest` (see `android/AGENTS.md`, including the known-failing template test documented there).
- CI / 发版拆分为两个 workflow：PR 合入 `main` 触发 `.github/workflows/ci.yml`，并行跑 `build`（`flutter analyze --fatal-infos` + `flutter test`）与 `subcheck`（对比当前 `main` 与合入后结果）；推 `v*` tag 触发 `.github/workflows/release.yml`（与 PR 检查 job 不同名，避免误推 tag 污染 PR 必选检查），先经 `verify-tag` 校验 tag 指向的提交位于 `main` 主线（`--first-parent`）且与 `pubspec.yaml` 版本一致，再并行跑 `release-build` 与 `release-subcheck`（对比上一个 `v*` tag），通过后执行 `publish`（pub.dev，走官方 dart-lang workflow）→ `release`（从 `CHANGELOG.md` 提取本版本 `## x.y.z` 段落创建 GitHub Release，缺段落则回退自动生成）。发版动作即：更新 `pubspec.yaml` 版本号 + `CHANGELOG.md` 新段落 → 本机跑 subcheck 对比 → PR 合入 `main` → 切到最新 `main` 推 `v*` tag。

### macOS 本地测试环境（Swiftly + Xcode 27）

- 现象：本机 `flutter test` 的 `test/tool/gen_models_e2e_test.dart` 报 `KernelKit requires -fdefine_target_os_macros`。
- 原因：该测试子进程执行 `dart run tool/gen_models.dart`，Dart 的 native build hook 会编译 `path_provider_foundation → objective_c` 的 Objective-C 源码；hook 不读 `CC`，回退到 PATH 上的 `clang`。若 Swiftly 全局默认是 Swift 5.7.3，其自带的 clang 13 太旧，无法编译 Xcode 27 SDK。
- 修复：`swiftly use xcode --global-default`（一次性；Xcode 版本以 `xcode-select -p` 为准）。只想影响单条命令时用 `swiftly run <cmd> +xcode`。
- 需要固定 Swift 5.7.3 的仓库（如 `sing-box-for-apple`）用仓库内 `.swift-version` 隔离，不受全局默认影响。
- 回退：`swiftly use 5.7.3 --global-default`。切换后已打开的终端可能需要 `hash -r` 或重开。
- 注意：在插件仓库根放 `.swift-version = xcode` **不能**替代上述修复——build hook 在 pub-cache 的包目录下执行，读不到仓库根的 `.swift-version`。

### 订阅样本回归门（`tool/subcheck/`）

- 一组**全构造**的订阅样本（Clash YAML / Base64 链接表 / 原生 sing-box JSON，覆盖 ss（含 2022/obfs/v2ray-plugin）/trojan/vmess/vless（含 REALITY）/hysteria1/hysteria2/tuic/anytls 与 tcp/ws/grpc/h2 传输），每个样本走 `SingBoxConfigProvider.provide()`——App 导入订阅的真实转换路径——产物用对应内核版本的 `sing-box check` 校验，并静态检查分组、`route.final`、路由规则与 DNS detour 有没有引用不存在的出站。
- 推 `v*` tag 前**本机先跑一遍** `tool/subcheck/ci-compare.sh`（默认对比上一个 `v*` tag 与 HEAD；脚本按各提交的 libbox 版本自动下载官方 sing-box 内核，无需 Go 工具链）。「变坏」一栏非空则 CI 中 `publish` / `release` 不运行；「有增有减」不挡发布但需人工看一眼。
- 某个「变坏」是有意的（如决定不再支持某种写法）：改 `tool/subcheck/verify/subs/samples.toml` 中该样本的期望，与代码改动同一提交。细节见 `tool/subcheck/README.md`。

## Architecture

### Plugin Layer Pattern
```
FlutterSingBox (lib/flutter_sing_box.dart)    ← public API facade
  → FlutterSingBoxPlatform (platform interface)
      → MethodChannelFlutterSingBox            ← Android/macOS/iOS: MethodChannel → Kotlin/Swift
      → FlutterSingBoxWindows                  ← Windows: pure-Dart implementation,
         (lib/flutter_sing_box_windows.dart)     registered via registerWith()
```

- `FlutterSingBox` delegates everything to the platform interface; on Windows it additionally exposes service management: `installService` / `uninstallService` / `queryServiceStatus` / `startService` / `stopService`.
- Streams (`connectedStatusStream`, `groupStream`, `clashModeStream`, `logStream`, `proxyStateStream`) provide real-time updates from the platform side.

### Source Layout (`lib/src/`)

| Directory | Purpose |
|-----------|---------|
| `constants/` | Enums: `ProfileType`, `OutboundType`, `ProxyMode` (tun/systemProxy), `WindowsServiceStatus`, etc.; non-enum constants: `ClashMode` (string-constants class) and `ProxyState` (sealed class, see Key Design Patterns); plus `FlutterSingBoxConstants` (default mixed port 8890 / Clash API port 9090, template asset path) |
| `core/provider/` | Config format converters: `SingBoxConfigProvider` (native JSON), `ClashProvider` (YAML→sing-box), `Base64Provider` (Base64 subscription→sing-box), plus `OutboundValidator` (static pre-check) and `KernelCheck` (isolated-process whole-config kernel check on Android/Windows) |
| `core/services/` | `ProfileService`（订阅下载+解析 `fetchAndParse`，不落盘不落库）, `NetworkService` (HTTP for remote subscriptions) |
| `storage/` | `KeyValueStorage` abstraction with two impls — `MmkvStorage` (production) and `MemoryStorage` (unit tests, no native dependency); `CoreStorage`（路径契约+交接通道，见下）/ `CsSettingsStorage` sit on top |
| `data/models/singbox/` | sing-box config models: `gen/` — schema-generated sealed models (see below) + `schema_validator.dart` (`SingBoxSchemaValidator`, offline validation against the official JSON schema) |
| `data/models/clash/` | Clash-compatible models (`Clash`, `ClashGroup`, `ClashProxy`) |
| `data/models/client/` | UI-facing models (`ClientStatus`, `ClientGroup`, `ClientClashMode`, `NotificationLabels`) — streamed to or configured from the app side |
| `data/models/database/` | `UserInfo`（订阅用量，`Profile` / `TypedProfile` 已随 profile CRUD 移除） |
| `data/models/windows/` | `HelperConfig` — parameters handed to `clash_sing_helper.exe install` |
| `data/network/` | `DioClient` (HTTP), `ApiResult` (response wrapper) |
| `windows/` | Windows-only service layer: `HelperCli` (spawns `clash_sing_helper.exe` CLI subcommands), `HelperHttpClient` (service HTTP API), `ClashHttpClient` (Clash API), `SystemProxyService` (registry-based system proxy), `ConfigCheckProcess` (isolated `sing-box.exe check`), `WindowsArch` (`IsWow64Process2` native arch detection), `CngSha256` (`bcrypt.dll` SHA-256) |
| `utils/` | `yaml_ext.dart`（`YamlMap`/`YamlList` → 普通 Dart Map/List 递归转换扩展）、`asset_util.dart`（打包资产释放与校验，SHA256 比对 + 独占锁兜底改名 `.old`） |

**profile CRUD 已移除**：订阅数据（档案列表、选中项、用量元数据）的事实源在 app 侧；插件侧 `CoreStorage` 只保留路径契约（存储根目录 + `profiles/profile_<id>.json` 派生，Dart 与原生两侧共用）与交接通道（`using_config` / `selected_profile_name` / `default_group` 三键，`default_group` 供 Android 通知栏换节点）。`ProfileService.importProfile` 已由纯「下载+解析」的 `fetchAndParse` 取代（返回 `SubscriptionFetchResult` 快照，持久化由调用方负责）。

**sing-box 生成模型**（`data/models/singbox/gen/`）：由 `tool/gen_models.dart` 按 `android/build.gradle.kts` 的 `libbox` 版本自动定位 `assets/schemas/singbox-schema_<ver>.json` 生成——Outbound / Inbound / DnsServer 三个 sealed 判别族（按 `type` 判别，未知类型落到 `Unknown*` 透传变体）、`gen/shared/` 的 mixin 共享字段块（`DialerFields` / `ListenFields` 等）、`SingBox` 把未建模顶层段收进 `unknownSections` 原样保真（读入收存、输出合并），并同步生成 `singbox_version.dart`（`kSingBoxVersion` / `kSingBoxSchemaAsset`，供 `SingBoxSchemaValidator` 与 Windows `getSingBoxVersion()` 直接引用，旧别名 `FlutterSingBoxConstants.schemaConfig` 已标 `@Deprecated` 过渡，代码零手写版本号）。生成物勿手改。`assets/schemas/` 仅保留当前版本单个 schema 文件（删旧留新，防 App 资产膨胀）。内核/schema 升级流程：更新 `android/build.gradle.kts` 的 `libbox`、macOS `Package.swift` 的 `Libbox`（`podspec` 自动从 `Package.swift` 读取，先确认 `libbox-apple` 已有这个版本的 tag，测试只核对版本号），以及 Windows 双架构 `sing-box.exe` 与 `libcronet.dll` → 放入 `assets/schemas/singbox-schema_<ver>.json` 并删除旧文件 → `dart run tool/gen_models.dart` → `dart run build_runner build` → `flutter test`（`test/singbox_version_sync_test.dart` 强制校验 Android `libbox` / macOS `Libbox` / Windows `sing-box.exe` / 单文件 schema / `gen/` 模型同步）。`tool/` 其余工具：`src/`（gen_models 的 emitter / IR / 版本解析支撑代码）、`diagnose_schema.dart`（schema 差异诊断）、`doc_coverage.dart`（doc 注释覆盖率统计）、`check_helper_asset.sh`（发版前校验随包 helper 的 restart 特征串与版本哨兵）、`subcheck/`（CI 订阅样本回归门，见上）。

### Key Design Patterns

- **Index barrels**: Each subdirectory has an `index.dart` that re-exports public API
- **JSON serialization**: Models use `json_serializable` + `build_runner` (some UI-facing client models like `ClientGroup` also use freezed `@unfreezed`); `build.yaml` sets `include_if_null: false` (null fields are omitted from output)
- **`ProxyState` is a sealed class, not an enum** (breaking change in 2.0.0): four subclasses `ProxyStopped` / `ProxyStarting` / `ProxyStarted` / `ProxyStopping`, handled by exhaustive pattern matching; only `ProxyStopped` carries data — `errMessage` non-null means an abnormal stop (start failure, core crash). `ProxyState.stopped` / `.started` etc. remain as const shortcuts for legacy equality checks.
- **MMKV**: multi-process mode — on Android the Dart side writes the config path and the `:remote` VPN service process reads it (the only config hand-off between processes; details in `android/AGENTS.md`)
- **Config providers**: Strategy pattern for converting subscription formats (native/YAML/Base64) into sing-box JSON

### Bundled Assets

- `assets/configs/singbox_config_template.json` — 内置 sing-box 配置模板（全平台打包）。`SingBoxConfigProvider` 加载它作为基准，补全/修复用户原生 JSON 配置中缺失的字段（见 `_fixSingBoxConfig`），路径常量是 `FlutterSingBoxConstants.templateConfig`。
- `assets/rulesets/` — 内置官方 `geoip-cn.srs` / `geosite-cn.srs`（合计约 89 KB，全平台打包）。`init()` 时由 `RuleSetAssets`（`src/utils/rule_set_assets.dart`）释放到存储根下的 `rule-sets/`；`SingBoxConfigProvider` 给模板里可识别的 SagerNet 官方 remote 规则集写入 `initial_path`，无缓存首启优先读本地文件，之后仍按 `update_interval` 后台更新。宿主 App 可用 `RuleSetAssets.applyInitialPaths()` 为缺少 `initial_path` 的存量档案补齐路径。
- `assets/windows/` — 双架构二进制目录：`amd64/` 与 `arm64/` 各含 `sing-box.exe` / `libcronet.dll` / `clash_sing_helper.exe`，父目录仅 `LICENSE`（见 Windows Side）；pubspec 中父目录与两个架构子目录均需显式声明（目录资产非递归）并通过 `platforms: [windows]` 过滤，仅 Windows 构建时打包。运行时由 `WindowsArch`（`src/windows/windows_arch.dart`，基于 IsWow64Process2 取真机架构；GetNativeSystemInfo 在模拟运行的 x64 进程里返回 AMD64，不能用）选择其一释放——x64 App 在 ARM64 机器上模拟运行时也正确选出 arm64。

### Native Side (Android)

- Kotlin, min SDK 26, sing-box libbox **1.14.12** (jitpack `com.github.singbox-libbox:libbox-android`) — keep this version in sync when upgrading sing-box（`test/singbox_version_sync_test.dart` 强制校验 Android `build.gradle.kts` / macOS `Package.swift` / Windows `sing-box.exe` / 单文件 schema / `gen/` 模型多方同步；1.14.4 起 `PlatformInterface` 移除了 `useProcFS()`，legacy Android 的连接属主查找改为 `findConnectionOwner` 内按 `SDK_INT >= Q` 分支、`< Q` 走 `Libbox.findConnectionOwner` procfs 搜索）
- **Read `android/AGENTS.md` before touching `android/`** — it documents the two-package layout (plugin layer + vendored sing-box-for-android service layer), the `:remote` process model, AIDL vs libbox CommandClient channels, and known gotchas.

### Native Side (macOS)

- Swift 5.9, macOS deployment target **13.0**, SwiftPM package at `macos/flutter_sing_box/Package.swift` depending on `https://github.com/singbox-libbox/libbox-apple.git` (`exact: libboxVersion`); zero binary `.xcframework` files are checked into git or published to pub.dev.
- **Host-side responsibilities**: `FlutterSingBoxPlugin` + `SingBoxTunnelManager` manage `NETunnelProviderManager` lifecycle (`startVpn` / `stopVpn` / `serviceReload` via `sendProviderMessage` / `NEVPNStatusDidChange` + dual-channel error reporting via `<AppGroup>/last_tunnel_error.json` and `fetchLastDisconnectError()`); `SingBoxConnector` dials `<AppGroup>/command.sock` via `LibboxCommandClient` to feed the 5 Flutter EventChannels (`connected_status_event` / `group_event` / `clash_mode_event` / `log_event` / `proxy_state_event`).
- **App Group storage**: On Apple platforms, `MethodChannelFlutterSingBox.init()` queries `getSharedDirectory` first, overrides `CoreStorage` root to the App Group container (falling back to Documents if unsigned), migrates legacy `Documents/profiles/profile_*.json` once, and then extracts built-in rule-sets so both host App and `PacketTunnel` extension share the same directory.

### Windows Side

- The `windows/` native dir is only a CMake + C-API registration stub (`FlutterSingBoxPluginCApi`); all Windows logic lives in Dart.
- `init()` copies three bundled assets (`assets/windows/<amd64|arm64>/`: `sing-box.exe`, `libcronet.dll`, `clash_sing_helper.exe`, selected by native machine architecture — see `WindowsArch`) into the per-user storage root from `CoreStorage.getStorageDirectory()` — on Windows `getApplicationCacheDirectory()` resolves to `%LOCALAPPDATA%\<CompanyName>\<ProductName>` (from the host exe's VERSIONINFO; `%LOCALAPPDATA%\com.clashsing\clash_sing_app` for the app), **not** next to the app executable, because the app is installed under Program Files, which is read-only for the non-elevated runtime. Extraction failures (disk full, locked file, unwritable directory) do **not** throw — missing files are exposed via `kernelFilesError` (and emitted as `ProxyStopped(errMessage: ...)` when stopped) and can be retried with `retryKernelFiles()`. When extraction succeeds, `init()` kicks off a background `_runKernelOnce` warmup so the first `checkConfig` (`ConfigCheckProcess`) during subscription import is not penalized by Windows cold-start scan overhead. It then restores the system proxy settings saved before a previous crash left the proxy on.
- When the Windows service is installed or updated, the elevated helper deploys the three binaries to `%ProgramData%\ClashSing\bin` (SYSTEM/Administrators writable, Users RX) and registers the service with that helper plus `service -dir <user storage root>`; `helper.json`, logs and rule-sets stay in the per-user storage root. The service derives and verifies `sing-box.exe` from its own directory instead of trusting the user-writable `helper.json` `execute`.
- `hasPendingHelperUpdate()` compares the bundled sha256 against `%ProgramData%\ClashSing\bin\deployment.json` (plus `*.old`) and `restartService()` routes to an elevated `install` when the deployment is stale; helpers below `minHelperVersionForProgramData` fall back to the staged `.old` signal.
- Runtime flow: `HelperCli` drives the `clash_sing_service` Windows system service (installed via a UAC-elevated helper), which runs sing-box as LocalSystem and exposes an HTTP API. Two proxy modes via `ProxyMode`: `tun` (default, system-wide) and `systemProxy` (registry-based, default mixed port 8890).
- **端口自动回退**：Windows 端 start/restart 前由 `PortResolver` 选可用端口（首选设置 → 上次实际 → 候选 → OS 随机），`ConfigPortPatcher` 改写 `using_config.json` 的 mixed `listen_port` 与 `clash_api.external_controller`；实际端口存 `CsSettingsStorage().effectiveMixedPort/effectiveClashApiPort`，系统代理注册表与 `ClashHttpClient` 读 effective。断开连接时有意保留上次 effective 端口（不清除），每次 start/restart 都会重新解析并更新。实际绑定仍失败（TOCTOU）时最多重试 2 次。不需要改 Go helper、不需要重新构建 helper 二进制。
- Since 2.0.0, Windows `start()` / `restart()` **no longer throw on failure** — the failure reason is emitted on `proxyStateStream` as `ProxyStopped(errMessage: ...)` (also resetting the state machine from `starting`), making the state stream the single source of truth for startup failures; callers awaiting these futures cannot catch failures from the returned future. Aligned with the Android native alert path. `HelperHttpClient` also waits for the Clash API port to accept connections before reporting ready (`ProxyStarted`), serializing overlapping `start` / `restart` / `stop` calls so an in-progress connection can be stopped cleanly.
- Helper HTTP API 监听**随机端口**，每次服务重启都会变化并写回 `helper.json`——`HelperHttpClient` 因此不缓存端口，每次请求前重读配置，连接被拒/超时时重读（可能已更新的）端口并重试一次。
- `started` 状态下每 3 秒（`WindowsConstants.helperWatchInterval`）探测 helper `/status` 做崩溃检测：`stopped` 回复或 helper 不可达都以 `ProxyStopped(errMessage: ...)` 上报（区分「内核已停止」与「服务崩溃」）；每次代理状态切换（start/restart/stop/dispose）递增代数计数器并取消在途探测，避免把用户主动操作误报为崩溃。
- The bundled `sing-box.exe` / `libcronet.dll` are core version **1.14.12**, both `amd64` and `arm64` taken from the official release zips — keep them in sync with the Android libbox version when upgrading sing-box.
- `clash_sing_helper.exe` is built by the sibling Go repo `clash_sing_service` — after changing it, rebuild and overwrite `assets/windows/clash_sing_helper.exe` here, or apps keep using the old version (full cross-repo chain described in the workspace-level `../CLAUDE.md`).

## Conventions

- Code comments in simplified Chinese
- Git commit messages in simplified Chinese
- `*.g.dart` files are auto-generated — never edit them directly; regenerate with `build_runner`
- When adding/modifying model classes with `@JsonSerializable`, always run build_runner afterward
- Default branch is `main`; daily development happens on `develop`.
- `doc/superpowers/` (plans / specs) is working documentation, not build input — don't treat it as code.
