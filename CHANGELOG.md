## 4.4.1

### Dependencies

* Android、macOS 和 Windows：内核升级到 sing-box **1.14.13**（此前 1.14.12；Android `libbox-android`、macOS `libbox-apple` 与 Windows `amd64` / `arm64` 的 `sing-box.exe` 同步更新），内置 schema（`assets/schemas/singbox-schema_1.14.13.json`）与 `kSingBoxVersion`、`README.md` / `README_CN.md` 同步更新，配置格式没有变化。Windows 上已经装了系统服务的，更新一次系统服务后才用上新内核；macOS 工程自己也固定了 `libbox-apple` 版本的，需同步改成 `1.14.13`，否则依赖解析失败

## 4.4.0

### Features

* Android 通知栏可以换节点：App 用 `CsSettingsStorage.setNotificationLabels` 写入按钮和提示的文字（`NotificationLabels`），用 `CoreStorage.setDefaultGroup` 写入默认组以后，通知上多一颗按钮——能直接换时是「下一个节点」，不能时是「选节点」（打开 App，启动 intent 带 `ServiceNotification.EXTRA_CHOOSE_NODE`）；标题写流量现在走的节点（用自动选择时是它选中的那一个），直连模式写 App 给的「直连」文字，副标题写订阅名；停止按钮、启动时的正文和通知类别名用 App 给的文字。没有写入文字的 App，标题和按钮不变
* Android、Windows：导入和更新订阅时，先用内核检查整份配置再保存。内核不认的节点跳过；去掉它们仍然不行的，抛 `ConfigRejectedException`，不保存。要检查的内容由 App 通过 `fetchAndParse` 的 `kernelInput` 给出，不传就不检查。检查在单独的进程里做，最多 3 秒，Android 上这个进程空闲 5 秒后退出；检查没能做完时照常导入，只去掉已经查出的坏节点。更新时把各分组现在选着的节点传给 `selected`：选着的要被跳过、分组接下来会用直连的，抛 `SelectedNodeRejectedException`，不保存。Windows 第一次运行新装的内核要几秒，初始化时先在后台运行一次，导入时它还没结束就等它，另外最多等 5 秒

### Fixes

* Android：连着时重启服务（例如后台更新订阅以后）没有启动成功、界面又不在前台时，发一条通知说明已经断开，重新连上以后自动去掉；失败那一刻界面还看得见的，5 秒内离开也发。此前常驻通知消失、流量直接走网络，没有任何提示。文字由 App 用 `NotificationLabels` 的 `lostTitle`、`lostText`、`lostChannel` 给出，不给时用英文；点它打开 App，启动 intent 带 `ServiceNotification.EXTRA_SHOW_HOME`
* Android：配置文件不存在或是空的，连接时的错误信息写明读不到配置（`read config at …`），此前只有错误类型
* Android、macOS：服务已经在运行时重新打开界面，`proxyStateStream` 的状态不再晚于一起送来的模式和分组。4.3.0 里状态要多等几轮才转发，收到状态以前不处理模式和分组的 App 会丢掉它们，直到它们下一次更新，或者重新连接
* Clash 订阅的第一行是注释或 `---` 时，不再当成 Base64 报 `Invalid base64 string`
* Android：断开时，已经在执行的状态回调不再把通知重新发出来
* Android：连接中调用 `stopVpn()`，或者点通知上的停止按钮，会停下这一次连接，回到未连接。此前服务不理会连接中的停止请求；规则集没有缓存、又一直下载不完时，会一直停在连接中，只能强行停止 App
* Android：通知里网速的箭头写在各自的数字前面（「↑ 50 kB/s   ↓ 39 kB/s」）。此前用制表符隔开，箭头离后一个数字更近，容易把下载看成上传
* Android：带链接的通知不再改动共用的启动 intent。此前链接写在这个共用的 intent 上，后面用到它的地方也会带上
* Android：屏幕关着时重启服务（例如后台更新订阅以后），网速通知不再每秒刷新，亮屏后恢复；连上以后才打开通知权限的，下一次亮屏就有网速，不用重新连接
* Windows：内核、libcronet 或服务程序写不到磁盘时（磁盘满、文件被占用、目录不可写），`init()` 不再抛异常，后面的步骤照常做；没有写成的文件从 `kernelFilesError` 读到，状态流也带着这个原因。这时不要连接，磁盘上可能是旧的内核；调用 `retryKernelFiles()` 可以再写一次。此前抛出异常，App 的窗口打不开
* Windows：内核还没有准备好时不再报已连接，等 Clash API 连得上才报，之前一直是连接中。此前系统服务最多等 2 秒就算成功；规则集没有缓存、下载又慢时，Tun 网卡还没有建，流量走的是直连，状态却已经是已连接。等的时候可以停止，也可以重启服务：helper 还没有答复上一次启动时，等它答复了再重启，否则它会把刚启动的新内核停掉；这时停止，也等它答复了再停一次，停好了才报已停止
* Windows：ARM64 设备上改用 arm64 的内核和服务。此前用 `GetNativeSystemInfo` 判断处理器，它在模拟运行的 x64 应用里返回 AMD64，实际用的一直是 x64 那套，内核也在模拟运行。升级后第一次启动会换成 arm64 的内核文件；已经装好的服务在下一次连接时提示更新，同意后换成 arm64
* Windows：安装、更新、启动、重启或移除系统服务时，时限各加 2 分钟，留给用户在管理员确认窗口上点。此前安装总共只有 60 秒：确认窗口停一分钟左右再点「是」，服务已经装好，App 却按超时报「没有装上」
* Windows：安装、更新、启动、重启或移除系统服务时，点「是」以后不再闪出黑色的命令行窗口
* Windows：用户名里有单引号时，也能安装系统服务
* Android、macOS 和 Windows：内核升级到 sing-box **1.14.12**（此前 1.14.10），内置 schema 与 `kSingBoxVersion` 同步更新，配置格式没有变化。Windows 上已经装了系统服务的，更新一次系统服务后才用上新内核。macOS 工程自己也固定了 `libbox-apple` 版本的，要一起改成 `1.14.12`，否则依赖解析失败；移除调试用的 `LIBBOX_LOCAL_PACKAGE_PATH` 环境变量
  * Windows：修正开启 Tun 后内核偶尔卡死、显示已连接却不能上网
  * 自动测速组按设定的间隔测速，此前每隔一次会跳过一次
  * WebSocket 节点没写 `Host` 时，用 TLS 的服务器名，此前用服务器地址
* sing-box 原生订阅：自带 fakeip 服务器的、节点写了空 `transport` 的、`dns` 段没写 `servers` 或 `rules` 的，处理后的配置能被内核接受
* Android：正式包里，原生代码不再把节点和访问的地址写进系统日志，通知里换节点失败时只写错误类型；Dart 侧的 `debugPrint` 仍会输出，要由 App 在正式包里关掉

### Performance

* Windows：启动时核对内核文件改用系统自带的 SHA-256（`bcrypt.dll`），核对的范围不变
* Android：通知上的「下一个节点」不再每秒重新筛一遍全部节点
* 节点很多的订阅，导入和更新时界面停顿变短：正式版不再做只写日志的 schema 校验（5,000 个节点约 0.6 秒）；分组成员和有名字的 Base64 节点，处理时间不再随节点数的平方增长

## 4.3.0

### Features

* **macOS 原生支持（NetworkExtension + SwiftPM）**：在 `pubspec.yaml` 注册 `macos` 平台并实现原生插件（`FlutterSingBoxPlugin`、`SingBoxTunnelManager`、`SingBoxConnector`、`AppGroupConfig` 与 `ClientModels`）。基于 `NETunnelProviderManager` 管理隧道生命周期（`startVpn` / `stopVpn` / `serviceReload` 及双通道错误上报），通过 SwiftPM 引入 `singbox-libbox/libbox-apple` `1.14.10`（支持 `LIBBOX_LOCAL_PACKAGE_PATH` 本地覆盖），并经 `<AppGroup>/command.sock` 驱动 5 条 EventChannel
* **Apple 共享存储与端口同步**：`MethodChannelFlutterSingBox.init()` 在 Apple 平台优先查询 `getSharedDirectory` 并通过 `CoreStorage.setStorageDirectoryOverride` 将根目录切换至 App Group 共享容器，同时通过 `CoreStorage.migrateProfilesIfNeeded` 自动迁移旧 `Documents/profiles/profile_*.json`；支持同步 `PacketTunnel` 写入的 `effective_ports.json` 至 `CsSettingsStorage`
* **代理状态流缓存与重放**：`MethodChannelFlutterSingBox.proxyStateStream` 改为带最近状态缓存的广播流，新订阅者立即收到当前状态，避免二次订阅（如桌面退出停代理）挂起
* **iOS / macOS Swift Package Manager 目录支持**：新增 `macos/flutter_sing_box/Package.swift`（及兜底 `macos/flutter_sing_box.podspec`）与 `ios/flutter_sing_box/Package.swift`，迁移 iOS 源码与 `PrivacyInfo.xcprivacy` 至 `ios/flutter_sing_box/Sources/flutter_sing_box/` 并迁移 `example/ios` 工程至 SwiftPM（注：iOS 原生端当前仍为模板骨架，尚未接入 `Libbox` 与 `NetworkExtension`）

### Performance

* Android：没有人监听 `connectedStatusStream` 时，不再连接内核的状态推送。此前服务启动后就一直连着，内核每秒推送一次流量状态，App 在后台或关屏时也要接收和处理。取消监听就断开，重新监听就连上；一直监听的 App 行为不变

### Dependencies

* 同步扩展 `tool/src/core_version.dart` 与 `test/singbox_version_sync_test.dart`，强制校验 macOS `Package.swift` / `podspec` 与 Android / Windows / schema 版本一致

## 4.2.3

### Fixes

* Base64 订阅支持 `tuic://` 链接：此前这类节点被直接丢掉
* Base64 订阅的 `trojan://` 链接按 `type` 参数生成传输层（`ws`、`grpc`、`http`、`httpupgrade`）：此前节点能导入，但没有传输层；`type=http` 的 `vless://` 链接同时补上 `path`
* Clash 订阅里有分组没写出成员时，不再整份导入失败：`include-all`、`include-all-proxies` 补上订阅的全部节点，支持 `filter`、`exclude-filter`，顺序与 mihomo 一致；没有成员的分组（只用 `use` 引用 proxy-providers、`proxies` 为空）去掉，其余照常导入。proxy-providers 里的节点不下载，`exclude-type` 不处理
* Clash 订阅支持 YAML 合并键（`<<: *公共字段`）：此前分组或节点把 `type` 等必填字段写在公共字段里时，整份导入失败
* Windows：分组名按路径段编码后再交给 Clash API。此前整组测速把空格编码成 `+`，带空格的分组（如 `🚀 节点选择`）测速时内核找不到分组；分组名带 `#`、`?`、`/` 时选不上节点
* Windows：整组测速不再只给 5 秒。此前内核到 5 秒就停止测速，还没测到的节点（包括能用的节点）拿不到这次的结果，插件的请求也在 5 秒时超时报错；现在内核测完整组为止（给内核的总时限是 10 分钟，够 400 个节点；Android 上的整组测速没有总时限）。`urlTest` 改为和 Android 一样发出就返回，结果经 `groupStream` 送出；测速途中断开连接或重载配置时，请求的连接错误只记日志，不再抛给调用方
* Windows：首次开启系统代理前备份 `Internet Settings` 原来的 `ProxyEnable`、`ProxyServer`、`ProxyOverride`，断开连接或启动自愈时逐项写回，不再只把 `ProxyEnable` 置 0 而覆盖或关闭用户自己配的手动代理（原来没有的项写成空字符串交由 WinINet 清理，避免删键后被系统按保存的连接配置重新开启；本 App 残留的代理配置不会误存为原设置）
* Windows：连接中从系统代理切到 TUN 时马上写回系统代理的原设置。此前要等到断开才写回，期间改了端口的话，系统代理指向已经停掉的端口
* Windows：连接期间别的代理软件或用户换掉了系统代理地址、断开时代理仍开着的，不再用连接前的设置覆盖它

### Performance

* Windows：释放内置二进制（`sing-box.exe`、`libcronet.dll`、`clash_sing_helper.exe`）比对目标文件时复用资产字节已算好的 `sha256` 摘要，避免每次启动在主 isolate 上对同一份资产字节重复计算一遍

## 4.2.2

### Dependencies

* 升级 sing-box 内核至 **1.14.10**（Android `libbox` `1.14.9` → `1.14.10`，Windows `amd64` / `arm64` 的 `sing-box.exe` 同步更新；内置 JSON Schema 更新为 `assets/schemas/singbox-schema_1.14.10.json`，生成模型版本常量 `kSingBoxVersion` 与 `README.md` / `README_CN.md` 同步更新）
* 升级 Android 依赖：`kotlinx-serialization-json` `1.11.0` → `1.13.0`，测试依赖 `mockito-core` `5.23.0` → `5.25.0`

### Tooling

* 统一项目 Dart 代码格式规范（`analysis_options.yaml` 配置 `formatter: page_width: 100`）并完成全仓代码格式化；`tool/gen_models.dart`（`dart_emitter.dart`）接入 `DartFormatter`，按 `pubspec.yaml` 的 SDK 语言版本与 `analysis_options.yaml` 配置自动格式化生成模型代码（显式声明 `dart_style` 与 `pub_semver` 开发依赖）
* `build.yaml` 将 `tool/subcheck/.cache/**` 加入排除列表，避免缓存的历史提交副本（含 `example/.plugin_symlinks`）干扰 `build_runner`
* 补齐 `example/ios/Podfile` 及 iOS Flutter 构建配置

### CI

* `.github/workflows/ci.yml` 与 `.github/workflows/release.yml` 新增 `dart format --output=none --set-exit-if-changed .` 代码格式检查步骤

## 4.2.1

### Fixes

**Android：隧道 IPv4 地址按 `/32` 添加与默认网卡重复上报修复**

* `VPNService.openTun` 将隧道 IPv4 地址固定按 `/32` 添加，并在 `excludeRoute` 之后通过新增的 `ipv4Network` 显式补加隧道网段路由（避免排除了相同网段时覆盖隧道路由）：修复系统修改非 `/32` 地址子网掩码时触发内核「删除再添加」事件、`netd` 关闭该地址上 sing-tun 刚建立的 TCP 监听，从而偶发导致已连接状态下经隧道的 IPv4 TCP 全部被拒绝（`connection refused`）的竞态问题
* `DefaultNetworkMonitor.checkDefaultInterfaceUpdate` 在成功读取链路属性与网卡索引并调用 `updateDefaultInterface` 后立即返回，修复每次默认网络变化时重试循环跑满 10 次、向内核重复上报同一张网卡的问题

**订阅导入：无 `select` 分组自动补齐默认分组与坏节点全跳过报错明确化**

* Clash 与 Base64 订阅走回退路径时，若 `route.final` 指向的出站不存在且配置中无 `selector` 分组（如 Clash 订阅仅含 `url-test` 分组、仅含未转换的 `load-balance` 分组，或未声明 `proxy-groups`），自动在首位补入名为 `proxy` 的默认 `selector`（成员按原有顺序包含剩余 `url-test` 分组与代理节点）并将 `route.final` 指向该分组；若存在重名或空标签、无可用成员，或 `url-test` 分组成员不合法等内核会拒收的情形，则不补分组、维持原有报错
* `Clash.proxyGroups` 缺省按空列表反序列化，兼容仅包含 `proxies` 节点列表而未编写 `proxy-groups` 的 Clash 订阅文件
* Clash 与 Base64 订阅存在被跳过的无效节点且未留下任何可用代理节点（含仅剩空分组的情形）时，统一抛出 `Invalid nodes cannot be skipped: no usable proxy outbound left (skipped: …)`，与原生 sing-box 配置路径一致地写明被跳过的节点、类型与原因，替代原先模糊的 `Bad state: No element`

**内置配置模板：全局模式下私有地址保持直连**

* `assets/configs/singbox_config_template.json` 将 `ip_is_private: true → direct` 路由规则移至 `clash_mode`（`direct` / `global`）规则之前（仍位于 `sniff` 与 `hijack-dns` 之后），修复切换至全局模式后按私有 IP 访问局域网设备（路由器管理页、NAS、投屏等）也被发往代理导致无法连接的问题（仅对重新导入或更新订阅后新生成的配置生效；原生 sing-box 配置保留自带路由不受影响）

## 4.2.0

### Features

**订阅导入：跳过内核不认的坏节点并上报原因**

* 新增 `OutboundValidator` 与 `SkippedOutbound`，`SingBoxConfigProvider` 新增 `provideWithSkipped()`，`SubscriptionFetchResult` 新增 `skippedOutbounds`（默认空列表），支持在导入后向调用方上报被跳过的节点与原因
* 导入前按 sing-box 1.14.9 的拒收规则预检常见无效节点：Shadowsocks 未知加密方式 / 缺失密码 / 2022 密钥 Base64 与长度校验（按内核规则忽略 `\r` / `\n`）及 ChaCha20 禁止 EIH、VLESS 未知 `flow`、VMess 未知 `security`、TUIC 非法 UUID 与拥塞控制算法、uTLS 未知指纹，以及 REALITY 未开启 uTLS / 非法 `public_key`（忽略 `\r` / `\n`）或非法 `short_id`（避免超长十六进制触发内核解码越界崩溃）
* Clash 与 Base64 订阅在回退路径中自动跳过坏节点；原生 sing-box JSON 订阅走主路径时保留原有分组、路由与 DNS，级联清理经坏节点 `detour` 的节点 / endpoint 及失去可用代理成员的分组；若坏节点被分组成员以外的位置引用（`route.final`、路由规则、各处 `detour` / `external_ui_download_detour` 等），或移除后导致默认出站 / `selector` 默认项不再走代理、或无可用代理出站时，导入直接报错并写明节点、原因与引用位置；模型无法解析的原生配置仍沿用回退路径且不跳过节点，交由内核判定

**内核版本与 Schema 资产统一管理**

* `tool/gen_models.dart` 自动解析 `android/build.gradle.kts` 中的 `libbox` 版本号，生成顶层常量 `kSingBoxVersion` 与 `kSingBoxSchemaAsset`（`singbox_version.dart`），并在生成后自动清理已废弃的 `.dart` / `.g.dart` 文件；Windows 端 `getSingBoxVersion()` 改用 `kSingBoxVersion`，`FlutterSingBoxConstants.schemaConfig` 标记 `@Deprecated`（转发至 `kSingBoxSchemaAsset`）
* 内置 JSON Schema 改为按版本号命名（`assets/schemas/singbox_schema.json` → `assets/schemas/singbox-schema_1.14.9.json`），新增四方同步测试门禁 `test/singbox_version_sync_test.dart`，在 `flutter test` 与 CI 阶段校验 Android `libbox`、Windows 双架构 `sing-box.exe`、版本化 schema 文件与生成模型严格一致

### Fixes

**订阅导入：支持单节点订阅与重名节点自动去重**

* 放宽单节点订阅的删组规则：当原有「成员数 ≤ 1 即删组」逻辑会导致既无 `selector` 又无 `route.final` 指向的出站（如单节点订阅，此前抛 `Bad state: No element`）时，仅删除空分组、唯一成员为直连的分组或名为 `direct` 的分组，保留单成员代理组以正常导入；删组后同步清空 `SelectorOutbound` 中指向已删除成员的 `default`，避免内核启动时报 `default outbound not found`
* 新增 `NodeTags` 去重逻辑：Base64 与 Clash 订阅出现重名节点，或节点名与保留标签（Base64 的默认分组 / `Auto` / `direct`，Clash 的 `direct`）冲突时，自动追加序号重命名（避开已有节点名、保留标签与分组名），并同步改写 Clash 分组中的成员引用，避免内核因 `duplicate outbound/endpoint tag` 拒收整份配置

**Clash 订阅：`nameserver-policy` 兼容与 `url-test` 行为修正**

* `ClashDns.nameserverPolicy` 同时兼容单字符串与列表写法；支持逗号分隔的多域名键、末尾根域点（`example.com.`）、无协议前缀的纯 IP / `IP:port`（按 UDP 处理），并跳过无法转换的分类前缀键（如 `geosite:` / `rule-set:`）、无效通配键（如 `.` / `+.`）及未支持的服务器 scheme；策略全部被跳过时不生成空 DNS 段；节点 `domain_resolver` 改为严格按域名后缀匹配（此前使用子串 `contains` 易误匹配）
* `ClashGroup` 新增 `tolerance` 字段（校验 `0..65535` 范围，兼容数字与字符串写法），`interval` 同样兼容数字 / 字符串并按整分钟或秒输出（修复小于 60 秒被截断为 `0m` 的问题）；`interval > 1800s` 时自动同步调大 `idle_timeout` 以满足内核校验；`url-test` 不再设置 `interrupt_exist_connections: true`，避免自动测速切换节点时中断已有下载、通话与长连接

**订阅协议转换细节修复**

* Base64 `vless://` REALITY 链接缺少 `fp=` 参数时默认补齐 uTLS `chrome` 指纹，避免内核拒收未开启 uTLS 的 REALITY 节点
* Clash `client-fingerprint: none` 视作不启用 uTLS，不再向 sing-box 输出其不识别的 `none` 指纹

### Dependencies

* 升级 sing-box 内核至 **1.14.9**（Android `libbox` `1.14.4` → `1.14.9`，Windows `amd64` / `arm64` 的 `sing-box.exe`、`libcronet.dll` 与 `LICENSE` 同步更新；`README.md` / `README_CN.md` 同步更新版本号）
* 适配 `libbox` 1.14.9 新增的 `PlatformInterface.underAppStore()` 方法（Android 端 `PlatformInterfaceWrapper` 默认返回 `false`）
* 基于 sing-box 1.14.9 JSON Schema 重新生成配置模型，同步字段增删与类型调整（如 `TunInbound` 新增 `stack`、移除 `autoRedirectTproxyMark` / `multiQueue`，`CacheFileOptions` 新增 `rdrcTimeout`、移除 `bufferSize` / `flushInterval`，`Rule` / `DNSRule` / `NestedRule` / `NestedDNSRule` 移除 `dnsServerAddress` / `dnsSearchDomain`，`HttpOutbound` 移除已下线的连接调优字段，以及部分字段在 `String?` / `Object?` 间按 schema 对齐）

### CI

* 为合入 `main` 的 Pull Request 启用 `build`（`flutter test`）与 `subcheck`（对比 `HEAD^1` → `HEAD`）检查
* 为 `.github/workflows/ci.yml` 顶层声明最小只读权限 `permissions: contents: read`

## 4.1.1

### Features

**Windows：实时流量状态流（`connectedStatusStream`）**

* `ClashHttpClient` 新增 `subscribeTraffic()`，连接 Clash API WebSocket `/traffic` 端点（使用当前生效的 `effectiveClashApiPort`），将每秒推送的 `{"up": ..., "down": ...}` 解析为 `ClientStatus`（`trafficAvailable: true`，含实时上下行速率与会话累计总量）；复用 `StreamController` 桥接并在 `onCancel` 显式关闭底层 WebSocket，避免取消订阅挂起
* `FlutterSingBoxWindows` 覆写 `connectedStatusStream` 并新增 `emitClientStatus()`，补齐此前 Windows 端调用该流抛出 `UnimplementedError` 的缺口；代理进入 `ProxyStarted` 时自动订阅并支持断线后延迟重连，`ProxyStopped` 与 `dispose()` 时取消订阅并释放资源

## 4.1.0

### Features

**Windows：端口被占用时自动回退**

* 启动 / 重启前由 `PortResolver` 解析可用端口：用户首选 → 上次实际生效 → 固定候选（mixed：7890 / 7897 / 8890 / 8891 / 8892 / 8899 / 10800；Clash API：9090 / 9091 / 9092 / 9097 / 9099）→ 操作系统随机分配。成对解析保证 mixed 与 Clash API 不相等，并跳过 1024 以下的端口；探测使用 loopback 绑定，与 sing-box 对「占用 / 系统排除段」的判断一致
* `ConfigPortPatcher` 把选中的端口写回 `using_config.json`：改写所有 `type == "mixed"` inbound 的 `listen_port`，以及 `experimental.clash_api.external_controller` 的端口部分（保留 host，兼容 `[::1]:9090` 写法）。配置不可读 / 不可写时跳过改写，只按原配置启动一次
* 启动 / 重启返回端口绑定错误（WSAEADDRINUSE / WSAEACCES / `address already in use` / `permission denied`）时换端口重试，最多 3 次；TOCTOU 抢占与 Windows 系统排除段都能自动恢复，最终失败的错误文本保留已尝试端口列表
* 实际生效端口写入 `CsSettingsStorage.effectiveMixedPort` / `effectiveClashApiPort`，系统代理注册表、Clash HTTP / WebSocket 客户端、启动期状态恢复都优先读取 effective；断开连接时保留上次 effective，每次 start / restart 重新解析
* 重启（配置重载）时旧 sing-box 仍占用当前实际端口，不能预检它：仅在「用户首选 ≠ 上次实际」时探测首选，其余情况沿用实际 / 配置端口

**Windows：ProgramData 部署与 helper 更新门**

* 新增 `DeploymentManifest` 模型读取 `%ProgramData%\ClashSing\bin\deployment.json`（schema / helperVersion / 各文件 sha256 + size），与 bundled 三个二进制的摘要比对判断部署是否最新
* 新增 `AssetUtil.copyAssetToDirectoryWithDigest()`，释放资产时返回 bundled 字节的 sha256；原 `copyAssetToDirectory()` 保留为薄封装。`init()` 缓存三个资产的摘要供更新判定
* `hasPendingHelperUpdate()` 升级为双轨判定：helper >= 0.3.0（`WindowsConstants.minHelperVersionForProgramData`）时以部署清单摘要 + `.old` + 服务状态判定；旧 helper 继续使用暂存目录 `.old` + running 的既有逻辑
* `restartService()` 在支持 ProgramData 部署且清单与 bundled 摘要不一致时改走提权 `install`（部署 + 重新注册 + 启动），并轮询到清单生效且服务 running / stopped；否则沿用两段式 `restart`

**Windows：提权 helper 退出码透传**

* PowerShell 提权命令改用 `Start-Process -Verb RunAs -Wait -PassThru`，并通过 `exit $p.ExitCode` 把提权 helper 的真实退出码透传给调用方：安装 / 更新服务时不再在 UAC 同意后立即返回，避免状态轮询把「旧服务刚停」误判为完成
* 提权进程未能启动（用户拒绝 UAC、可执行文件不存在）时确保非 0 退出：`$ErrorActionPreference = 'Stop'` 防止 Windows PowerShell 5.1 把 `Start-Process` 的 ShellExecute 失败当成非终止错误继续执行 `exit $null`（退出码 0），从而把「用户拒绝提权」误报为成功
* 提权子命令超时相应放宽（install / uninstall 15s → 60s，start 15s → 30s，restart 30s → 90s），覆盖「UAC 等待用户点击 + 提权 helper 完整执行」

### Fixes

* 加固 Windows 端口回退失败路径：Clash API 端口后缀不是整数时不再改写 `external_controller`（避免 `[::1]` 这类 IPv6 写法被拼坏）；错误文本解析不出失败端口时把本次已 patch 的端口计入排除集（避免重复选回同一端口、最终提示退化为「已尝试 无」）；effective 端口写入失败不再让 `start()` / `restart()` 抛出，保持「失败只走状态流」的契约

### Dependencies

* 打包的 `clash_sing_helper.exe`（amd64 / arm64）升级到 **v0.3.0**（version `1000300`）：新增 `version` / `cleanup` 子命令、ProgramData 部署（资产落盘 + `deployment.json` 清单 + 目录 ACL 校验）、服务从自身目录派生并校验 `sing-box.exe` 路径、控制接口只监听回环地址、启动内核前先 `check` 配置并经标准输入交给内核

## 4.0.0

### ⚠️ Breaking change

**存储层精简：`ProfileStorage` 移除，由 `CoreStorage` 取代**

* `ProfileStorage` 已移除，由 `CoreStorage` 取代：后者只保留**路径契约**（存储根目录与 `profiles/profile_<id>.json` 派生路径，Dart 与原生两侧共用）与 **Dart↔原生交接通道**（`using_config` / `selected_profile_name` 两键）
* profile 元数据 CRUD（档案列表、选中项、用量元数据的读写）整体移除——订阅数据的事实源移入宿主 App，由其自行持久化，插件不再代管

**订阅导入拆分：`ProfileService.importProfile` 移除，由 `fetchAndParse` 取代**

* `ProfileService.importProfile` 已移除，由 `fetchAndParse` 取代：纯「下载 + 解析」，**不落盘不落库**，返回 `SubscriptionFetchResult` 快照，持久化由调用方负责

**模型删除**

* `Profile` / `TypedProfile` 模型删除（订阅用量模型 `UserInfo` 保留）

**Android 原生交接收缩**

* Android 原生 `ProfileManager` 改读 `selected_profile_name` 交接键，Kotlin 侧 `Profile` 模型删除
* example 示例 App 移除订阅管理演示页

### Fixes

**Base64 订阅兼容多种换行符（clash_sing_app#29）**

* `Base64Provider` 解析分享链接列表改用 `LineSplitter`，兼容 `\r\n`（Xboard / V2Board 通用订阅常见）、`\n` 与老式 `\r` 三种换行；此前只按 `\n` 切分，行尾残留的 `\r` 混进 vmess 的 base64 JSON 导致解码抛异常、整行节点被丢，其它协议的节点名也会带上不可见的 `\r`。拆行后逐行 `trim` 并滤掉空行

**首次连接不再同步下载内置规则集（clash_sing_app#27）**

* 打包官方 `geoip-cn.srs` / `geosite-cn.srs`（`assets/rulesets/`，合计约 89 KB）。`init()` 时释放到存储根下的 `rule-sets/`；`SingBoxConfigProvider` 给模板里可识别的官方 remote 规则集写入 `initial_path`，无缓存首启优先读本地文件，成功下载后仍按 `update_interval` 后台更新
* 新增 `RuleSetAssets.applyInitialPaths()`，宿主 App 可在合并配置时调用，覆盖升级前生成、缺少 `initial_path` 的存量档案；不同文件名或非 SagerNet 官方来源的规则集不会被替换

**回退合并时处理 DNS 服务器标签重名（clash_sing_app#16）**

* `_fixSingBoxConfig` 把订阅的 DNS 服务器合并进模板时按 `tag` 去重，订阅同名项顶替模板项（与 sing-box 1.14.2 的“后加覆盖”行为一致）。此前直接追加：订阅复用模板的 `system` / `alidoh` / `udp-bytedance` / `remote` 任一标签时生成重复服务器标签，1.14.3 起内核以 `duplicate DNS server tag` 拒绝整份配置（宿主观感为连接时内核无法启动）

**Android：被取消的 DNS 查询不再卡住线程（clash_sing_app#44）**

* `LocalResolver` 对齐上游 SFA `124a7c1`：查询被内核取消时，除取消系统查询外同时恢复等待中的协程。此前只调 `signal.cancel()`，而 `DnsResolver` 取消后不保证回调，`runBlocking` 会永久占住线程。国内域名会并发走 `system` 与 `udp-bytedance` 竞速，输掉的 `system` 查询每次泄漏一个线程，VPN 进程的线程和内存只增不减，断开重连也不释放（真机常开 VPN 约 20 小时实测累积 93 个）
* 回调里的 `resume` 改为 `tryResume`：取消后系统查询的应答仍可能晚到，二次 resume 会抛 `Already resumed` 导致进程崩溃

**原生订阅的旧版写法先升级再解析（clash_sing_app#30）**

* 新增 `SingBoxLegacyUpgrader`：`SingBoxConfigProvider.provide` 解析原生 JSON 之前，按迁移项列表把旧版写法升级成当前内核认的写法，主路径与 `_fixSingBoxConfig` 回退路径都用升级后的配置。每个迁移项对应官方迁移文档的一节，兼容更多旧写法时往列表里加一项；认不出的写法原样保留，升级出错时按原配置继续
* 迁移项：DNS 服务器旧写法（`address`，1.14.0 已删除；`type` 为空字符串或 `legacy` 的也算）→ `type` + `server`，地址与类型的转换参照 sing-box 1.12–1.13 内部的升级逻辑，`rcode://` 服务器（协议头不分大小写，含没有 `tag` 的）去掉，指向它的规则改写成 `predefined` 动作并去掉 route 动作专用的字段。此前旧写法原样透传，Xboard 默认模板、wyx2685/v2board 旧模板这类订阅导入后被内核整份拒收（`legacy DNS server formats ... removed in sing-box 1.14.0`）
  * `detour` 按 1.13 的实际拨号改写：1.13 对旧写法服务器有拨号豁免，新写法没有。没写 `detour` 的服务器在 1.13 走默认出站（`route.final` 指定的出站或 endpoint，没有时是第一个出站），升级后写上该出站；指向空 `direct` 出站时去掉 `detour`（不写就是直连），否则 1.14 启动 DNS 服务器时报错。空 `direct` 按内核的判法：除 `type`、`tag` 外的字段都等于未设置，即 `null`、拨号字段的空列表、标量拨号字段（如 `bind_interface`、`domain_strategy`）的零值、解析为 0 的 `routing_mark`（数字 0 或 `"0x0"` 这类字符串）、等于 0 的时长（只认 `"0"` 或每段都是「零 + 单位」的常见写法，如 `connect_timeout: "0s"`、`"0h0m0s"`；带正负号、`d` 单位等罕见写法按已设置处理），以及 `domain_strategy: "as_is"`；判断的是生成模型读入再序列化后的出站，模型不保留的字段（如 `direct` 的 `domain_strategy`）不算
  * 去掉 `detour` 的服务器主机是域名、又没写 `address_resolver` 时补上 `domain_resolver`：1.14 对这种服务器报 `missing domain resolver for domain server address`，1.13 则由 `direct` 出站解析它的域名。取值按 1.13 的来源顺序：订阅原文的 `route.default_domain_resolver` → `outbound` 规则给这个 `direct` 或 `any` 的解析器 → `dns.servers` 里唯一的另一台服务器；都没有时不写
  * 没有 `tag` 的服务器按它在 `dns.servers` 里的下标补上 `tag`（与 1.14 的命名一致，重名时加后缀）。此前生成的模型要求 `tag` 是字符串，导入直接报错
  * 服务器级的 `strategy`、`client_subnet` 不迁移：新写法把它们放在 `dns` 全局或规则上，按服务器无法等价表达
* 迁移项：DNS 规则的 `outbound` 条件 → 出站的 `domain_resolver` 或 `route.default_domain_resolver`，规则本身去掉。此前生成的 `DNSRule` 没有 `outbound` 字段，`{"outbound": "any", "server": "local"}` 读进来只剩 `{"server": "local"}`，排在最前面，所有 DNS 查询都走这台服务器
  * 按旧规则的首条命中处理：`any` 规则之后的具体出站规则不再生效；规则带的 `strategy` / `disable_cache` / `rewrite_ttl` / `client_subnet` 随 `domain_resolver` 的对象形式保留
  * 还带别的匹配条件的规则、子规则里有 `outbound` 条件的逻辑规则，新写法无法等价表达，整条去掉，不写解析器；`outbound` 为空列表或 `null` 的规则只去掉这个键
  * `_fixSingBoxConfig` 回退路径用模板的 `route`，订阅迁移出的 `route.default_domain_resolver` 指向的服务器在合并后存在时，用它顶替模板的值；订阅没有 `route` 段时不写解析器，回退仍用模板的值
* `_fixSingBoxConfig` 回退合并订阅的 DNS 规则时，跳过引用了模板里没有的规则集的规则（含逻辑规则的子规则）。回退路径用模板的 `route`，订阅自己定义的规则集不会带过来，规则还引用它时内核以 `rule-set not found` 拒绝整份配置（wyx2685/v2board 旧模板的 `category-ads-all` 广告规则就是这样）
* `_fixSingBoxConfig` 回退删掉代理组之后，DNS 服务器的 `detour`（订阅原文写的或升级时补写的）指向已不存在的出站时，改为修正后的 `route.final`，`route.final` 是空 `direct` 时去掉 `detour`，与路由规则的处理一致；`detour` 指向的出站存在但是空 `direct`（例如订阅没有 `direct`、回退时补进来的那个）时同样去掉。此前内核启动时报 `outbound detour not found`

## 3.1.0

### Features

**Windows: helper updates take effect without a manual service restart**

* New `hasPendingHelperUpdate()` API — detects a pending helper update: the renamed-away `clash_sing_helper.exe.old` (produced when the running service locks the binary during an app update) exists **and** the service is running. Short-circuits on the file check alone, so no CLI subprocess is spawned when nothing is pending
* New `restartService()` API — elevates via UAC (`helper.exe restart`) and confirms completion with a two-phase state-transition poll: it must observe the service *leave* running (or the `.old` file disappear — fast restarts can slip entirely between the 500 ms samples, and the new service deletes `.old` before entering running) and then *return* to running. Transient `error`/`unknown` status reads do not count as a transition. Any failure (UAC declined, timeout, restart error) returns `false` so callers can fall back to the old service instead of blocking the user
* `init()` now best-effort deletes leftover `.old` copies of helper / sing-box / libcronet; locked files are ignored — the service-start path on the Go side is the reliable cleanup point
* Bundled `clash_sing_helper.exe` upgraded to **v0.2.0**: adds the `restart` subcommand (synchronous SCM stop→start), service-start cleanup of helper / sing-box / libcronet `.old` copies, an unknown-subcommand guard (only a bare invocation may run as the service body), and a stop-timeout wrapper working around an upstream kardianos/service hang

**Windows: startup proxy-state restoration**

* `init()` now restores the UI proxy state on startup when the service is already `running` from a previous session — the helper `/status` probe re-emits the correct `ProxyState`, so the UI no longer comes up as stopped while the proxy is actually active
* The probe is skipped for every other service state: probing a `stopped` service always hit a connection-refused exception (nobody listens on the helper port) while the initial `stopped` state was already correct; `notInstalled` / `unknown` / `error` are likewise skipped — restoration is best-effort and defers to real-operation feedback when the status read is untrustworthy
* A failed probe during restoration (SCM running but the port transiently unreachable) is logged and ignored instead of surfacing an unhandled exception in the startup chain
* Corrected the exception message thrown by `HelperHttpClient.status()` (`Error starting helper` → `Error querying helper status`)

**Subscription import: fallback naming for unnamed nodes**

* Base64 link-list subscriptions whose share links carry no `#name` fragment produced outbounds with an **empty tag**: sing-box 1.14.4 rejects duplicate empty tags at config initialization (`check` refuses to pass), and earlier kernels failed at startup anyway because groups referenced the empty tag. Unnamed nodes are now auto-named `节点 N`, skipping names already taken by explicit nodes in the same subscription (fixes the scenario tracked as `clash_sing_app#8`)

### Tooling

* `tool/check_helper_asset.sh` — pre-tag release gate for the bundled helper: asserts the restart marker string exists in both architecture binaries and that the native-architecture binary reports a version number above the `0.0.0` local-build sentinel

## 3.0.3

### CI

**Subscription sample regression gate (`tool/subcheck/`)**

* New fully synthetic subscription sample library (no real-provider data): Clash YAML / Base64 link-list / native sing-box JSON samples covering ss (incl. 2022 / obfs / v2ray-plugin), trojan, vmess, vless (incl. REALITY), hysteria1 / hysteria2, tuic and anytls across tcp / ws / grpc / h2 transports
* Each sample is imported through `SingBoxConfigProvider.provide()` — the same conversion path the app uses — and the generated configs are validated with `sing-box check` (matching core version) plus static checks for references to missing outbounds in groups, `route.final`, routing rules and DNS detours
* Findings are classified into seven categories (import errors, dropped nodes, renamed nodes, field mismatches, kernel rejections, start-up failures, provider routing/DNS replaced); per-sample expected results live in `verify/subs/samples.toml`
* Release gate: pushing a `v*` tag now runs the library against both the previous release tag and the new commit, and any regression blocks `publish` and `release`; the comparison report lands in the workflow run summary
* Runs locally too via `tool/subcheck/ci-compare.sh`, which fetches the official sing-box binaries matching each commit's libbox version (no Go toolchain required)

No runtime behavior changes — this release only adds CI verification and tooling.

## 3.0.2

### Features

**Windows: helper / sing-box crash detection**

* While the proxy is `started`, the Windows implementation now probes the helper's `/status` endpoint every 3 seconds (`WindowsConstants.helperWatchInterval`): a `stopped` reply emits `ProxyStopped(errMessage: "代理内核已停止运行。")`, and an unreachable helper (crashed system service) emits `ProxyStopped(errMessage: "Clash Service 服务意外停止运行。")` — previously a helper crash left the UI showing "connected" forever
* A generation counter cancels all in-flight probes on every proxy-state change (start / restart / stop / dispose), so user-initiated transitions are never misreported as crashes

**Windows: helper API port re-read on every request**

* The helper API listens on a random port that changes on every service restart (including the ~1s crash-recovery window) and is written back to `helper.json`; `HelperHttpClient` no longer caches the port across calls — the config is re-read before each request, and on connection refused / timeout the (possibly updated) port is re-read and the request retried once, fixing the state where every helper request failed with connection-refused until the app was restarted
* `HelperHttpClient.forTest(loadConfig)` allows tests to inject the config reader

### Fixes

* Windows `stop()` no longer throws on failure — errors are emitted as `ProxyStopped(errMessage: ...)` on `proxyStateStream`, aligned with `start()` / `restart()`
* Helper HTTP client connect/receive timeouts raised `5s → 15s`: the helper's `/start` includes a readiness probe and `/stop` a graceful-stop + force-kill confirmation (each up to ~10s server-side), so the previous client timeout could fire before the helper reported the real outcome
* `ProxyStopped.errMessage` from helper calls now prefers the helper's HTTP response body (carrying the core's exit reason / sing-box output) over a raw `DioException.toString()`

### Documentation

* Dartdoc coverage pass over the whole public API surface (facade, platform interface, constants, Clash models, storage, generated sing-box models) — comments are now written in Simplified Chinese
* New `tool/doc_coverage.dart`: counts documented public declarations with a pana-like scope (`*.g.dart` / `*.freezed.dart` excluded), `--verbose` lists the missing ones per file; `analyzer` added as an explicit dev dependency for the script

### Dependencies

* Bundled Windows `clash_sing_helper.exe` (both `amd64` / `arm64`) rebuilt from the current clash_sing_service source, bringing the matching server-side fixes:
  * sing-box child processes are assigned to a per-helper Job Object with `JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE` — if the helper dies for any reason (crash, `taskkill /F`), the kernel terminates all sing-box children instead of leaving them orphaned in the background holding the TUN device and ports
  * On startup the helper force-kills leftover sing-box processes matching its own executable path (orphan cleanup covering crashes produced by older helpers or a failed job assignment)
  * Stop-path hardening across Windows / darwin / linux: a failed stop keeps the reported state "running" and surfaces the error; graceful stop with timeout + force-kill confirmation

## 3.0.1

### Fixes

* Clash h2 transport: the `h2-opts.path` field is now parsed as a scalar string (was a list) — mihomo's spec defines `Path` as a plain string and rejects the array form, so unlike `http-opts`' rotating multi-path list, h2 takes a single path; the Clash → sing-box conversion passes it through directly instead of picking the first non-empty entry

### Dependencies

* Upgrade sing-box core to `1.14.3` (Android `libbox` and the Windows `amd64` / `arm64` binaries updated in sync)
* The `example/` directory is no longer excluded by `.pubignore`, so the example source ships with the package again and pub.dev's Example tab renders it

## 3.0.0

### ⚠️ Breaking change

**Model layer regenerated from the official sing-box JSON Schema**

* The hand-written flat sing-box models (`outbound.dart` / `inbound.dart` / `dns.dart` / `route.dart` / `tls.dart` / `log.dart` / `experimental.dart` / `sing_box.dart` under `lib/src/data/models/singbox/`) have been **removed**. The public API now comes exclusively from the schema-generated model layer (`gen/`), re-exported through the package barrel — class names `Outbound` / `Inbound` / `SingBox` / `DNS` / `RouteOptions` / `Rule` etc. stay the same, so existing `import 'package:flutter_sing_box/flutter_sing_box.dart'` keeps working
* `Outbound` and `Inbound` are now **sealed class hierarchies** discriminated by `type` (`SelectorOutbound`, `VlessOutbound`, `Hysteria2Inbound`, …). Code that accessed flat fields on the base class (e.g. a group's `outbounds` list) must switch on the concrete subtype instead; `fromJson` picks the subtype by its `type` discriminator
* Unknown-type tolerance: unrecognized `outbound` / `inbound` types deserialize into `UnknownOutbound` / `UnknownInbound` which pass their raw JSON through untouched (round-trip safe); unmodeled **top-level sections** of `SingBox` (e.g. `ntp`) are likewise preserved on read and merged back on write
* Renames aligned with the schema: `Dns` → `DNS`, `Route` → `RouteOptions`, `Log` → `LogOptions`, `Experimental` → `ExperimentalOptions`; `Tls` / `Utls` / `Reality` / `Transport` / `Multiplex` are replaced by the granular generated options classes (`OutboundTLSOptions`, `OutboundUTLSOptions`, `V2RayTransport`, …)

**Transport-type constant renames**

* `OutboundTransportType`: `webSocket` → `ws`, `gRPC` → `grpc`, `httpUpgrade` → `httpupgrade` — the constant **values** are unchanged, only the Dart identifiers

### Features

**Clash subscription transport options**

* `ClashProxy` now parses `ws-opts` / `grpc-opts` / `http-opts` / `h2-opts`, and the Clash → sing-box conversion maps them to transport settings: ws path / headers / early data (`max-early-data` + `early-data-header-name`) / `v2ray-http-upgrade` (httpupgrade form), gRPC service name, HTTP method / path / headers (mihomo rotates the path list per connection — the first entry is used), and h2 host / path lists

**Clash snell proxies**

* `ClashProxy` now parses `psk` / `version` / `reuse` / `obfs-opts` (snell fields), and the Clash → sing-box conversion emits `SnellOutbound` — mapping `obfs-opts.mode` / `obfs-opts.host` to `obfs_mode` / `obfs_host`, `udp` to `network`, and passing `reuse` through
* Snell version 5 downgrades to version 4 (same as mihomo: v5 servers are backward-compatible with v4 clients, the downgrade happens before the reuse/UDP checks); a missing `version` (mihomo defaults to the legacy v1 protocol) and versions 1-3 have no schema counterpart and are skipped (same policy as socks5-over-TLS); `version` accepts both int and string YAML spellings; the Clash `ports` hop syntax has no sing-box equivalent (`server_ports` is not in the snell schema branch) and is ignored

**Clash socks5 & http proxies**

* `ClashProxy` → `Outbound` conversion now covers `socks5` (`username` / `password` pass-through, `udp` → `network`) and `http` (plain HTTP proxy, or an HTTPS proxy via `tls: true` with `sni` / `skip-cert-verify` / `alpn`)
* A socks5 node with `tls: true` is skipped: the sing-box socks outbound has no TLS capability, so such a node could never connect (same policy as unmapped protocol versions)

**Default subscription User-Agent**

* `SubscribeUserAgent` — the default User-Agent builder for subscription requests — is now exported as part of the package's public API
* The built string is simplified to the core identifiers `sing-box/<version> mihomo/1.19.32 v2ray/5.22.0`; the previously spoofed third-party client identifiers (clash-verge / ClashMetaForAndroid / ClashForWindows) are dropped

**Model layer fidelity & subscription parsing**

* Open-map types from the schema (e.g. `HTTPHeader`) are modeled as key-passthrough classes — every entry survives `fromJson` / `toJson` round-trips, so WebSocket `Host` headers on vless / vmess CDN nodes are preserved
* Outbound acceptance when parsing subscriptions now derives from the generated model registry instead of a hand-maintained 11-type allow-list: every modeled type passes (block stays excluded — deprecated by sing-box), unmodeled types are still silently dropped
* `OutboundType` gains `socks` / `http` / `shadowTLS` / `snell` / `block` constants

### Dependencies

* Remove the unused `equatable` dependency
* The upstream core LICENSE files bundled under `assets/windows/` are dropped from the package (the package's own top-level LICENSE stays)

## 2.1.1

### Features

**Base64 subscription (share-link) parsing**

* New share-link protocols: `ss://` (including the SIP003 `plugin` parameter), `vless://` and `vmess://` (base64-JSON body) — joining the existing hysteria / hysteria2 / anytls / trojan links
* Link parameters now honored: `sni` / `peer` (`peer` is hysteria v1's official name, `sni` accepted as an alias), `servername`, and comma-separated `alpn`; the hysteria / hysteria2 `mport` multi-port syntax maps to sing-box `server_ports`

**Clash config conversion**

* `ClashProxy` → `Outbound` conversion now covers vmess, vless (incl. Reality / `flow`), Shadowsocks (with plugin options), hysteria2 and Realm (`realm` / `realm_opts` port mappings)
* New fields on `ClashProxy` / `Outbound`: `flow`, `obfs`, idle-session options, `servername`; transport handling extended to `ws` / `grpc` / `httpupgrade` / `http` and raw TCP

**Clash DNS conversion**

* Clash `dns.nameserver-policy` is now converted into sing-box DNS servers plus matching `evaluate` → `respond` → `route` rule chains; outbounds whose server matches a policy domain get `domain_resolver` assigned accordingly
* DNS rules carried by the subscription are inserted at the **front** of the generated rule list (was appended), so they take priority over the template defaults

**JSON Schema validation**

* The plugin now bundles the sing-box JSON Schema (draft 2020-12) and validates every generated config on subscription import — all three source formats (JSON / YAML / Base64) converge at this checkpoint
* Validation is diagnostic-only by design: failures are logged with path-annotated error details but never block the import, since the schema's strict `additionalProperties` would otherwise reject newer-core or provider-specific fields that the core itself tolerates

### Dependencies

* Upgrade sing-box core to `1.14.2` (Windows `amd64` / `arm64` binaries updated in sync, upstream LICENSE files added alongside)

## 2.1.0

### Features

* Windows arm64 support: the bundled binaries are now dual-architecture — `assets/windows/` is restructured into `amd64/` and `arm64/` subdirectories, each containing `sing-box.exe` / `libcronet.dll` / `clash_sing_helper.exe` (core version stays `1.14.1`; both architectures are taken from the official sing-box release zips)
* `init()` now detects the machine's **native** architecture (via `GetNativeSystemInfo`) and extracts only the matching set: on arm64 devices (e.g. Snapdragon laptops) the app UI keeps running under Windows' built-in x64 emulation while the core and the helper service run natively as arm64 — no app-side or CI changes required; on amd64 machines behavior is unchanged (extracted file names stay the same, upgrades go through the existing sha256 + rename-fallback path)

## 2.0.5

* Relax the mmkv version constraint to `>=1.3.17 <3.0.0`: apps can now downgrade mmkv to 1.3.x for 32-bit Android (armeabi-v7a).
* The Android native dependency now reads the actually-resolved mmkv version from `pubspec.lock` and automatically pairs the same-version `com.tencent:mmkv` AAR, eliminating the version-mismatch risk of manual syncing.

## 2.0.4

### ⚠️ Breaking change

* `ProfileService.isLocaleFile` renamed to `isLocalFile` (typo fix); it now recognizes only canonical `file:` URIs — raw Windows paths must be normalized via `parseSubscribeLink` first

### Features

* Add `ProfileService.parseSubscribeLink(String)`: normalizes Windows drive-letter paths (`C:\...` / `C:/...`) and UNC paths (`\\server\share\...`) into canonical `file:` URIs, with special characters (`#` / spaces / non-ASCII) percent-encoded instead of being truncated as a fragment separator; all other inputs are parsed as regular URIs
* `FlutterSingBoxConstants.localFilePrefix` is now the constant `'file://'` on all platforms (was an empty string on Windows, which made every string match the prefix)

### Fixes

* Windows: local-file subscriptions were never recognized — a drive-letter path parses with a single-letter scheme (`c:`), so it was misclassified as a remote URL and the import always failed; importing local files now works on Windows

## 2.0.3

### Fixes and improvements

* Bug fixes

## 2.0.2

### Dependencies

* Upgrade sing-box core to `1.14.1`

### Fixes and improvements

* Minor bug fixes and performance improvements

## 2.0.1

### Documentation

* Update the showcase project name (`clash_sing` → `clash-sing`) in README / README_CN to match the renamed repository

## 2.0.0

### ⚠️ Breaking change

* `ProxyState` is now a `sealed class` (was an enum); each state is its own `final class`: `ProxyStopped` / `ProxyStarting` / `ProxyStarted` / `ProxyStopping`
  * `ProxyStopped` carries a nullable `errMessage` (non-null = abnormal stop, e.g. start failure or core crash) with value-based `==` / `hashCode`; the other three states are const singletons
  * Existing `== ProxyState.started`-style comparisons keep working via preserved `static const` compatibility constants (`ProxyState.stopped` / `.starting` / `.started` / `.stopping`); exhaustive switches over the old enum must migrate to type patterns (`case ProxyStopped():`)
  * The `name` getter and `fromName()` keep their original semantics
* Windows: `start()` / `restart()` no longer throw on failure; the failure reason is emitted as `ProxyStopped(errMessage: ...)` on `proxyStateStream` (also resetting the state machine from `starting`), making the state stream the single source of truth for startup failures — aligned with the Android native alert path; callers awaiting these futures can no longer catch failures from the returned future

### Features

* Android `proxyStateStream`: abnormal-stop events from the native side (`EventSink.error(code: "Stopped", message)`) now surface their error message as `ProxyStopped.errMessage` instead of being swallowed

## 1.3.0

### Dependencies

* Upgrade sing-box core to `1.14.0`: Android (`libbox`, jitpack) `1.13.21` → `1.14.0`; Windows `sing-box.exe` / `libcronet.dll` binaries upgraded in sync

### Compatibility (adapting to libbox 1.14.0 breaking API changes, aligned with upstream sing-box-for-android 1.14.0)

* `PlatformInterface`: remove the deleted `systemCertificates()`; add default implementations for 13 new interface methods (shell / bridge / neighbor-table monitoring, etc., treated as "unsupported"); `getInterfaces()` now includes `gateway` info
* `TunOptions`: `dnsServerAddress` changed from a single value to an iterator; `openTun` migrated to `dnsMode` + multiple DNS server writes
* `CommandServerHandler`: implement `triggerNativeCrash()` / `connectSSHAgent()`
* `CommandClientHandler`: implement `writeOutbounds()` (this plugin does not subscribe to that command; empty implementation)
* Notification API: `identifier` semantics changed to a notification tag; the `sendNotification` channel is now derived from `typeID`; add `cancelNotification`
* Remove the `Libbox.redirectStderr()` call deleted by libbox (`Setup()` now redirects stderr to `CrashReport-<source>.log` automatically)

### Features

* Configuration model extensions, adding sing-box 1.14.0 fields:
  * `DnsRule`: add `race` / `rcode` / `tag` fields; `action` made nullable with the `RuleAction.route` default removed; `rules` narrowed to `List<DnsRule>`; `matchResponse` relaxed to `dynamic`
  * `RouteRule`: `action` made nullable with the `RuleAction.route` default removed
  * `RuleSet`: add local `rules` (inline rule-set); remove the deprecated `downloadDetour`
  * `Outbound`: add `hopInterval` / `hopIntervalMax` / `bbrProfile` / `disableChromeParrot` / `realm` (Hysteria2-related) fields
  * `Route` / `SingBox`: add `defaultHttpClient` / `httpClients` fields
  * `ClientGroupItem`: `tag` / `type` changed to mutable fields

### ⚠️ Runtime behavior notes

* sing-box 1.14.0 hard-removes the legacy DNS server format (legacy `dns.servers`) deprecated since 1.12: old-format configs fail immediately at startup; user configs must use the new DNS format (the new format generated by the Clash/Base64 config converters in this plugin is unaffected)

## 1.2.0

### 🎉 Milestone: official Windows platform support

Promoted from the "in development" state of 1.1.5 to officially usable: the desktop hosts the sing-box process as a system service, with system proxy settings and real-time Clash API logs.

### ⚠️ Breaking Changes

* Minimum environment requirements raised: Dart SDK `^3.11.0` → `^3.12.0`, Flutter `>=3.41.0` → `>=3.44.0`

### Features

* **Official Windows platform support**:
  * Add `SystemProxyService`: set/clear the Windows system proxy via FFI
  * Add the `ProxyMode` enum and the `defaultMixedPort` constant; `CsSettingsStorage` adds `proxyMode` / `mixedPort` / `systemProxyActive` settings
  * `emitProxyState` linked with system proxy on/off; `init` adds crash self-recovery logic
  * Add Clash API real-time log subscription (`logStream`): WebSocket-based connection to the `/logs` endpoint with automatic reconnection and a custom API port
* **Resource extraction enhancements**: compare the SHA256 of resources and target files in memory to avoid temp-file writes and cleanup; for running exes exclusively locked on Windows (errno 32), fall back to renaming the old file to `.old` before writing the new one
* Network layer `DioClient` adds an `allowBadCertificates` switch to control certificate validation at runtime, fixing request failures on the Windows desktop caused by incomplete certificate chains of subscription sites

### Fixes

* Fix the Windows Clash log level mapping error (`warning` → `warn`)
* Fix missing `await` on asynchronous calls in Windows service operations (status check, install, uninstall, start, stop) and resource copy methods

### Improvements

* Migrate the Android build script from Groovy (`build.gradle`) to Kotlin DSL (`build.gradle.kts`), requiring AGP 9.0.1 / Kotlin 2.3.20 / Java 17
* Remove unnecessary Android permissions
* Simplify the Windows platform asset configuration in pubspec.yaml
* Example: upgrade the Android build toolchain (Gradle / AGP / Kotlin / SDK); migrate the UI layer from `flutter/material` to material_ui

### Dependencies

* Upgrade the sing-box core (Android `libbox` / Windows `sing-box.exe`): `1.13.15` → `1.13.21`
* Upgrade MMKV: `2.4.1` → `2.4.2` (2.4.1 has an MSVC cbridge crash on Windows)
* Upgrade `dio`: → `^5.11.1`
* Remove the `path_provider` dependency

## 1.1.5

### Features

* **Add Windows platform support** (in development; the desktop hosts the sing-box process as a system service, compensating for the lack of a VPN Service on desktop platforms):
  * Add service management APIs: `installService` / `uninstallService` / `queryServiceStatus`, installed via PowerShell runas elevation with status polling to determine the result
  * Implement Windows VPN control and proxy state listening (`proxyStateStream`)
  * Add `HelperCli`, wrapping all CLI subcommands of `clash_sing_helper.exe` (status / stop / install / uninstall / start)
* **Windows Clash API support**:
  * Add Clash configuration models and an HTTP client
  * Implement Clash mode reading and switching (`clashModeStream`, `setClashMode`)
  * Implement proxy group fetching, outbound switching and URL latency testing
* The storage layer adds Clash API port and test URL settings

### Improvements

* Upgrade Android `libbox` (sing-box core): `1.13.14` → `1.13.15`
* Upgrade Windows `sing-box.exe` to `1.13.15`
* The Clash API port adapts to changes dynamically
* Remove the unused location permission on Android

### Fixes

* Fix the Windows Clash HTTP client proxy type mapping error
* Fix Windows Clash proxy group parsing and type conversion logic

### Refactoring

* Refactor the service install API: parameters collapsed into a `HelperConfig` object; hardcoded paths extracted into constants
* Promote service management capabilities (uninstall / start / stop) to the platform abstraction layer and facade
* Optimize proxy state stream controller initialization and state dispatch logic
* `FlutterSingBoxWindows` delegates to `HelperCli`, removing the migrated helper methods

### Dependencies

* Upgrade `dio`: → `^5.10.0`

## 1.1.4

### Dependencies

* Upgrade Android `libbox` (sing-box core): `1.13.12` → `1.13.14`

## 1.1.3

### Features

* Add naive protocol outbound type support
* Add a standalone TLS configuration model (`tls.dart`)
* Add a `domainResolver` field to the Outbound model
* Add `domain_resolver` and `tls` fields to the DNS Server model

### Fixes

* Fix the DNS Server model `path` field type: `List<String>` → `String`

### Improvements

* Remove the `sniff_override_destination` option from the sing-box template config

## 1.1.2

### Documentation

* Fully document public APIs with English dartdoc comments, covering constants, providers, services, network, storage, etc., improving the pub.dev documentation coverage score

### Dependencies

* Upgrade `device_info_plus`: `^12.2.0` → `^13.1.0`
* Upgrade `package_info_plus`: `^9.0.0` → `^10.1.0`

## 1.1.0

### ⚠️ Breaking Changes

* Minimum environment requirements raised: Dart SDK `^3.9.0` → `^3.11.0`, Flutter `>=3.3.0` → `>=3.41.0`
* Fix the Android plugin package name typo: `com.clashsiing.flutter_sing_box` → `com.clashsing.flutter_sing_box` (update native references or consumer-rules configurations accordingly, if any)
* Introduce the freezed code generation framework, adding `freezed` and `freezed_annotation` dependencies

### Features

* Add Rule Set configuration support and optimize the sing-box config template structure
* Support a custom User-Agent for subscription requests, with a built-in default User-Agent generator
* Greatly extend the sing-box configuration model fields: Outbound adds `username`, `quic`, etc.; DNS / Route models gain many additional fields
* Add a standalone storage module with the `KeyValueStorage` abstract interface (MMKV / Memory implementations)
* Add `CsSettingsStorage` for per-app proxy settings
* Add the `ClientLog` data model
* Profile adds the `outboundsCount` field and supports fetching all Profile IDs
* Add the `defaultTestUrl` constant

### Improvements

* Cache the sing-box version string to avoid repeated fetches (performance optimization)
* Add `explicitToJson` to models, fixing JSON serialization of nested models
* Refactor the VPN service startup logic, caching event stream state
* Upgrade JSON serialization dependencies: `json_annotation` → 4.12.0, `json_serializable` → 6.14.0
* Remove the `android:process=":remote"` attribute from VpnService

### Fixes

* Fix VPN service restart
* Fix Clash mode setting and connection management issues
* Fix the Android service shutdown logic
* Add a null guard for `logSink` in `appendLogs` to avoid a null pointer exception

### Refactoring

* Refactor the storage layer: `ProfileManager` renamed to `ProfileStorage`, replacing direct MMKV calls with the `KeyValueStorage` abstract interface
* Migrate `ClientGroupItem` / `ClientGroup` to freezed data classes
* Make some Route and RuleSet fields optional for flexibility
* Refactor the Android service implementation and update dependencies
* Clean up the deprecated custom module and debug code

## 1.0.12

### Features

* Add app-level proxy mode (disable / exclude / include)
* Support per-app proxy rules via the app list

### Improvements

* Update the MMKV dependency to 2.4.0
* Optimize app list storage (JSON array format)
* Update the Android build environment (Kotlin 2.3.20, Gradle 8.14.4)

### Refactoring

* Remove the `sniff` field from the Inbound model
* Refactor the app list data structure (List/Set conversion optimization)

## 1.0.11

* Update `sing-box` dependency to `1.12.25` for Android.

## 1.0.10

- **Route Rule**: Added IP CIDR and port filtering support
  - New fields: `ip_cidr`, `source_ip_cidr`, `port`, `port_range`, `source_port`, `source_port_range`
  - Enhanced traffic matching with IP and port-based routing
  - Full JSON serialization support with backward compatibility

## 1.0.9

### Features

* Add DNS rule action configuration and new domain matching fields
* Add `RuleAction` constants for routing rules

### Improvements

* Optimize proxy configuration template and simplify DNS/route rules
* Adjust default log level from `trace` to `info`
* Update User-Agent string for better compatibility

### Refactoring

* Remove remote rule set configuration (geoip-cn, geosite-cn)
* Simplify configuration structure and improve performance
* Make Route fields optional for flexibility

## 1.0.8

* Update `sing-box` dependency to `1.12.24` for Android.

## 1.0.7

* Update `sing-box` dependency to `1.12.23` for Android.

## 1.0.6

* Update `sing-box` dependency to `1.12.22` for Android.

## 1.0.5

* Update `sing-box` dependency to `1.12.20` for Android.

## 1.0.4

* Update `libbox` dependency to `1.12.19` for Android.
* Update documentation and project links in README.
* Bump version to 1.0.4.

## 1.0.3

* Add `getSingBoxVersion()` API to retrieve the underlying sing-box core version.
* Optimize memory usage and stability for long-running VPN services.
* Improve error handling during remote profile synchronization.
* Update dependencies to latest versions (dio, mmkv, package_info_plus, etc.).
* Minor bug fixes and performance improvements.

## 1.0.2

* Improve package description and API documentation coverage to increase pub score.
* Add comprehensive README with features, platform support, and basic usage.
* Add Chinese documentation (`README_CN.md`).
* Showcase projects using this plugin (clash_sing_app).

## 1.0.0

* Initial release of the `flutter_sing_box` plugin.
* Support for sing-box as a VPN service.
* Ability to import remote profiles.
* Clash API support for managing proxies and groups.
* UI for managing profiles and viewing connection status.
* Support for various protocols like Hysteria, TUIC, etc.
* Core functionalities like network service, profile management, and custom logging.
* Many bug fixes and performance improvements.
