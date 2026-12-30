import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:isolate';
import 'package:flutter_sing_box/src/constants/windows_constants.dart';
import 'package:flutter_sing_box/src/windows/helper_http_client.dart';
import 'package:flutter_sing_box/src/windows/clash_http_client.dart';
import 'package:flutter_sing_box/src/windows/config_check_process.dart';
import 'package:flutter_sing_box/src/windows/deployment_manifest.dart';
import 'package:path/path.dart' as p;
import 'package:flutter/foundation.dart';
import 'package:flutter_sing_box/flutter_sing_box.dart';
import 'package:flutter_sing_box/flutter_sing_box_platform_interface.dart';
import 'package:flutter_sing_box/src/windows/helper_cli.dart';
import 'package:flutter_sing_box/src/windows/system_proxy_service.dart';
import 'package:flutter_sing_box/src/windows/verified_file.dart';

/// Windows 平台的 [FlutterSingBoxPlatform] 纯 Dart 实现。
///
/// 经内置 helper 驱动系统服务托管 sing-box；代理生命周期状态集中在
/// [proxyStateStream]（启动失败不抛出，经该流下发）。
class FlutterSingBoxWindows extends FlutterSingBoxPlatform {
  /// 本次 init 释放的三个 bundled 资产的 sha256（文件名 → 摘要）。
  final Map<String, String> _bundledDigests = <String, String>{};

  /// 检查配置时会运行或加载的文件。内核有几十 MB，检查前不每次重读。
  final Map<String, VerifiedFile> _kernelFiles = {
    WindowsConstants.singBoxFileName: VerifiedFile(),
    WindowsConstants.libcronetFileName: VerifiedFile(),
  };

  /// 初始化时从安装包写到磁盘的程序文件（文件名 → 资产）。
  static final Map<String, String> _programFiles = {
    WindowsConstants.singBoxFileName: WindowsConstants.singBoxAsset,
    WindowsConstants.libcronetFileName: WindowsConstants.libcronetAsset,
    WindowsConstants.helperFileName: WindowsConstants.helperAsset,
  };

  /// [_programFiles] 里没有写成的。
  final Set<String> _failedFiles = {};

  /// 导入最多等 [init] 里先运行的那一次内核多久，见 [_runKernelOnce]。
  static const Duration _firstRunLimit = Duration(seconds: 5);

  /// [init] 里先运行的那一次内核。
  Future<void> _firstRun = Future.value();

  /// 第一份导入开始等 [_firstRun] 时建立，后面的导入等同一个：它一直不结束时，只有第一份等满时限。
  Future<void>? _firstRunWait;

  /// 单测注入 bundled 摘要。
  @visibleForTesting
  void setBundledDigestsForTest(Map<String, String> digests) {
    _bundledDigests
      ..clear()
      ..addAll(digests);
  }

  /// 单测覆盖用户存储根（避免 path_provider）。
  @visibleForTesting
  io.Directory? storageDirectoryOverride;

  /// 单测覆盖 ProgramData 部署目录。
  @visibleForTesting
  String? programDataBinDirOverride;

  /// 单测覆盖 helper version 探测。
  @visibleForTesting
  Future<int?> Function()? helperVersionProbe;

  /// 单测覆盖服务状态探测。
  @visibleForTesting
  Future<WindowsServiceStatus> Function()? serviceStatusProbe;

  bool? _programDataSupportedCache;

  /// 注册本实现为平台默认实例（由 Windows C-API 桩调用）。
  static void registerWith() {
    FlutterSingBoxPlatform.instance = FlutterSingBoxWindows();
  }

  /// 初始化：释放 sing-box.exe / libcronet.dll / clash_sing_helper.exe 到应用目录，
  /// 并把上次异常退出时留下的系统代理写回开启前的设置（崩溃自愈）。
  @override
  Future<void> init() async {
    debugPrint('flutter_sing_box 插件初始化 Windows 平台 startTime = ${DateTime.now()}');
    final io.Directory dir = await CoreStorage().getStorageDirectory();
    // 写不进去（磁盘满、文件被占用、目录不可写）时不中断：界面照样打开，原因见 [kernelFilesError]
    await _release(dir, const [
      WindowsConstants.singBoxFileName,
      WindowsConstants.libcronetFileName,
    ]);
    if (_failedFiles.isEmpty) {
      _firstRun = _runKernelOnce(p.join(dir.absolute.path, WindowsConstants.singBoxFileName));
    }
    // 释放独立服务程序 clash_sing_helper.exe，供 HelperCli 调用。
    await _release(dir, const [WindowsConstants.helperFileName]);
    // 释放内置分流规则集（clash_sing_app#27）：best-effort，失败只记日志；
    // 配置侧会按文件是否存在决定是否注入 initial_path
    await RuleSetAssets.ensureExtracted();
    // 清理上次更新遗留的 .old（三个二进制走同一重命名降级路径，都会产生）。
    // 被运行中进程锁定时删除失败是预期，忽略；服务重启路径另有 Go 侧
    // Program.Start 兜底清理（服务启动时 sing-box 必已退出，删除必成功）
    for (final String baseName in <String>[
      WindowsConstants.helperFileName,
      WindowsConstants.singBoxFileName,
      WindowsConstants.libcronetFileName,
    ]) {
      try {
        final io.File stale = _oldFileIn(dir, baseName);
        if (await stale.exists()) await stale.delete();
      } catch (_) {
        // 进程仍锁定该 .old（如服务正挂旧 helper / sing-box 未退出），留给清理
      }
    }
    // 启动期代理状态恢复：仅服务 running 时经 helper HTTP 恢复 UI 状态；
    // stopped 等其余状态跳过（stopped 时端口必无人监听，探测只会得到
    // 连接拒绝的 Unhandled Exception，而代理状态初始即 stopped 已正确）
    await restoreStartupProxyState(
      queryStatus: queryServiceStatus,
      restoreViaHttp: () => HelperHttpClient().status(),
    );
    // 崩溃自愈: 若上次异常退出遗留了系统代理,且 sing-box 当前未运行,则写回开启前的设置
    if (CsSettingsStorage().systemProxyActive) {
      final status = await queryServiceStatus();
      if (status != WindowsServiceStatus.running) {
        await SystemProxyService().disable();
      }
    }
    // 内核还在运行时不报：现在能用，下次连接前再看
    if (kernelFilesError case final String error when _lastProxyState is ProxyStopped) {
      emitProxyState(ProxyStopped(errMessage: error));
    }
    debugPrint('flutter_sing_box 插件初始化 Windows 平台 endTime = ${DateTime.now()}');
  }

  @override
  String? get kernelFilesError =>
      _failedFiles.isEmpty ? null : 'kernel files not written: ${_failedFiles.join(', ')}';

  @override
  Future<void> retryKernelFiles() async {
    if (_failedFiles.isEmpty) return;
    await _release(await CoreStorage().getStorageDirectory(), _failedFiles.toList());
    // 服务程序没有写成时问不到版本，那次的结果不能留着用
    _programDataSupportedCache = null;
  }

  /// 把 [names] 从安装包写到 [dir]，没有写成的记进 [_failedFiles]。
  Future<void> _release(io.Directory dir, List<String> names) async {
    for (final String name in names) {
      final AssetCopyResult result = await AssetUtil.copyAssetToDirectoryWithDigest(
        _programFiles[name]!,
        dir.path,
      );
      if (!result.ok) {
        _failedFiles.add(name);
        continue;
      }
      _failedFiles.remove(name);
      _bundledDigests[name] = result.sha256!;
      // 释放后马上记下，[checkConfig] 靠它发现文件后来被换过
      await _kernelFiles[name]?.remember(io.File(p.join(dir.path, name)), result.sha256!);
    }
  }

  /// 基于 exe 同目录构造 HelperCli（每次调用重建，无状态，轻量）。
  HelperCli _buildCli(io.Directory dir) {
    return HelperCli(helperExePath: p.join(dir.path, WindowsConstants.helperFileName));
  }

  /// 目录 [dir] 下 [baseName] 的 `.old` 副本（App 更新时重命名降级的产物）。
  /// init 清理与待生效更新检测共用同一拼装，避免多处漂移。
  static io.File _oldFileIn(io.Directory dir, String baseName) {
    return io.File(p.join(dir.path, baseName + WindowsConstants.helperOldSuffix));
  }

  @override
  bool get canCheckConfig => true;

  /// 等 [init] 里先运行的那一次内核结束，成功或失败都算。
  @override
  Future<void> prepareCheck() =>
      _firstRunWait ??= _firstRun.timeout(_firstRunLimit, onTimeout: () {});

  /// 运行 [init] 释放的 sing-box.exe 检查配置，不经过系统服务。运行前核对它和 libcronet.dll 都在、
  /// 没有被换过：内核加载不了这个库时，报错写的是用它的节点有错。
  @override
  Future<ConfigCheckResult> checkConfig(Uint8List config, {required Duration timeout}) async {
    final watch = Stopwatch()..start();
    final String dir = (await _storageDir()).absolute.path;
    for (final MapEntry(key: name, value: file) in _kernelFiles.entries) {
      final digest = _bundledDigests[name];
      if (digest == null || !await file.matches(io.File(p.join(dir, name)), digest)) {
        return const ConfigCheckIncomplete('kernel file missing or changed');
      }
    }
    return _runCheck(
      p.join(dir, WindowsConstants.singBoxFileName),
      config,
      timeout - watch.elapsed,
    );
  }

  /// 在后台运行一次内核，结果不用。一个新的程序文件，Windows 第一次启动它要几秒，之后不到 0.1 秒：
  /// 不先运行的话，安装后第一次导入会用完检查的时限，等于没有检查。导入等它结束再开始检查
  /// （[prepareCheck]）。
  ///
  /// 配置里带一个 naive 节点，让内核把 libcronet.dll 也加载一次。
  static Future<void> _runKernelOnce(String exe) async {
    const config =
        '{"outbounds":[{"type":"naive","server":"127.0.0.1","server_port":443,'
        '"tls":{"enabled":true,"server_name":"localhost"}}]}';
    final watch = Stopwatch()..start();
    try {
      final result = await _runCheck(exe, utf8.encode(config), const Duration(seconds: 30));
      debugPrint('先运行一次内核: ${result.runtimeType}, ${watch.elapsedMilliseconds} 毫秒');
    } catch (e) {
      debugPrint('先运行一次内核没有成功: $e');
    }
  }

  /// 启动进程这一步是同步的，杀毒软件扫描时会变长，不放在界面线程上。
  static Future<ConfigCheckResult> _runCheck(String exe, Uint8List config, Duration timeout) =>
      Isolate.run(() => runConfigCheck(exe, config, timeout: timeout));

  /// 查询 Windows 端 `clash_sing_service` 的安装/运行状态。
  ///
  /// 流程：定位 helper.exe → 不存在直接返回 error → 委托 HelperCli.status。
  /// 任何异常（超时、进程失败）由 HelperCli 归一为 [WindowsServiceStatus.error]。
  /// 进程非零退出（含 helper.json 缺失等导致的 Go panic）同样由 HelperCli
  /// 归一为 [WindowsServiceStatus.error]，调用方无需区分具体失败原因。
  @override
  Future<WindowsServiceStatus> queryServiceStatus() async {
    try {
      final io.Directory dir = await CoreStorage().getStorageDirectory();
      final io.File helperExe = io.File(p.join(dir.path, WindowsConstants.helperFileName));
      if (!await helperExe.exists()) {
        return WindowsServiceStatus.notInstalled;
      }
      final io.File configFile = io.File(p.join(dir.path, WindowsConstants.helperConfigFileName));
      if (!await configFile.exists()) {
        return WindowsServiceStatus.notInstalled;
      }
      final cli = _buildCli(dir);
      return await cli.status();
    } catch (_) {
      return WindowsServiceStatus.error;
    }
  }

  /// 待生效 helper 更新的判定逻辑：`<helper>.old` 存在（App 更新时重命名降级
  /// 的产物，运行中服务仍挂在旧文件上）且服务当前 running。
  ///
  /// 组合逻辑拆为静态纯函数（[oldFileExists] / [queryStatus] 为注入的异步输入），
  /// 公共入口 [hasPendingHelperUpdate] 组装真实依赖——CoreStorage 目录与
  /// status CLI 子进程在单测环境均不可用。
  @visibleForTesting
  static Future<bool> evaluatePendingUpdate({
    required Future<bool> Function() oldFileExists,
    required Future<WindowsServiceStatus> Function() queryStatus,
  }) async {
    // 短路：绝大多数场景无待生效更新，不启动 status CLI 子进程
    if (!await oldFileExists()) return false;
    return await queryStatus() == WindowsServiceStatus.running;
  }

  Future<io.Directory> _storageDir() async =>
      storageDirectoryOverride ?? await CoreStorage().getStorageDirectory();

  String get _programDataBinDir => programDataBinDirOverride ?? WindowsConstants.programDataBinDir;

  String get _deploymentManifestPath =>
      p.join(_programDataBinDir, WindowsConstants.deploymentManifestFileName);

  Future<bool> _supportsProgramDataDeployment(io.Directory dir) async {
    if (_programDataSupportedCache != null) return _programDataSupportedCache!;
    final Future<int?> Function()? probe = helperVersionProbe;
    final int? version = probe != null ? await probe() : await _buildCli(dir).version();
    final bool supported =
        version != null && version >= WindowsConstants.minHelperVersionForProgramData;
    _programDataSupportedCache = supported;
    return supported;
  }

  Future<bool> _programDataHasOldFiles() async {
    try {
      final io.Directory dir = io.Directory(_programDataBinDir);
      if (!await dir.exists()) return false;
      await for (final io.FileSystemEntity entity in dir.list(followLinks: false)) {
        if (p.basename(entity.path).endsWith(WindowsConstants.helperOldSuffix)) {
          return true;
        }
      }
    } catch (_) {
      // 目录不可读按无 .old 处理；清单读取失败会走待更新分支
    }
    return false;
  }

  /// 待部署判定（纯函数，便于单测）。
  @visibleForTesting
  static bool evaluateDeploymentUpdate({
    required DeploymentManifest? manifest,
    required Map<String, String> bundledDigests,
    required bool oldFileExists,
    required WindowsServiceStatus status,
  }) {
    if (manifest != null && !oldFileExists && manifest.matches(bundledDigests)) {
      return false;
    }
    return status != WindowsServiceStatus.notInstalled;
  }

  /// 检测 Windows 端是否存在待生效的 helper 更新。
  ///
  /// ProgramData 部署模式（helper >= minHelperVersionForProgramData）以
  /// deployment.json 摘要 + `.old` + 服务状态判定；旧 helper 退回暂存目录
  /// `.old` + running 的既有逻辑。异常一律返回 false（按无更新处理）。
  @override
  Future<bool> hasPendingHelperUpdate() async {
    try {
      final io.Directory dir = await _storageDir();
      final bool supported = await _supportsProgramDataDeployment(dir);
      if (!supported) {
        final io.File oldFile = _oldFileIn(dir, WindowsConstants.helperFileName);
        // await 使 evaluatePendingUpdate 内的异常落入本地 catch（否则随 Future 逃逸）
        return await evaluatePendingUpdate(
          oldFileExists: () => oldFile.exists(),
          queryStatus: () => queryServiceStatus(),
        );
      }
      final DeploymentManifest? manifest = await DeploymentManifest.read(_deploymentManifestPath);
      final bool oldExists = await _programDataHasOldFiles();
      // 快路径：清单一致且无 .old，不启动 status CLI 子进程
      if (manifest != null && !oldExists && manifest.matches(_bundledDigests)) {
        return false;
      }
      final WindowsServiceStatus status =
          await (serviceStatusProbe?.call() ?? queryServiceStatus());
      return evaluateDeploymentUpdate(
        manifest: manifest,
        bundledDigests: _bundledDigests,
        oldFileExists: oldExists,
        status: status,
      );
    } catch (e) {
      debugPrint('检测待生效 helper 更新失败: $e');
      return false;
    }
  }

  /// 启动期代理状态恢复的决策与执行（[init] 用）。
  ///
  /// 仅当服务 SCM 状态为 running 才经 helper HTTP `/status` 恢复 UI 代理状态
  /// （覆盖「上次退出时代理还在跑」的场景）；stopped 时 helper 进程不存在、
  /// HTTP 必然连接拒绝，且代理状态初始即 [ProxyState.stopped]，无需探测。
  /// notInstalled/unknown/error 同样跳过——恢复是 best-effort，探测不可信时
  /// 交由后续真实操作反馈。
  ///
  /// HTTP 恢复失败（如 SCM running 但端口瞬态不可达）只记日志不上抛：
  /// 连接拒绝为立即失败（不占超时窗口），不值得以 Unhandled Exception
  /// 打扰启动链。
  ///
  /// 拆为静态注入式函数（[queryStatus]/[restoreViaHttp] 为注入的异步输入），
  /// 公共调用点 [init] 组装真实依赖——CoreStorage 目录与 HTTP 客户端在
  /// 单测环境均不可用。
  @visibleForTesting
  static Future<void> restoreStartupProxyState({
    required Future<WindowsServiceStatus> Function() queryStatus,
    required Future<void> Function() restoreViaHttp,
  }) async {
    if (await queryStatus() != WindowsServiceStatus.running) return;
    try {
      await restoreViaHttp();
    } catch (e) {
      debugPrint('启动期代理状态恢复失败(忽略): $e');
    }
  }

  Future<bool> _isDeploymentCurrent() async {
    final DeploymentManifest? manifest = await DeploymentManifest.read(_deploymentManifestPath);
    return manifest != null && manifest.matches(_bundledDigests);
  }

  /// 是否需要先部署再重启（支持 ProgramData 且部署未当前）。
  @visibleForTesting
  static bool shouldDeployBeforeRestart({
    required bool supportsProgramData,
    required bool deploymentCurrent,
  }) => supportsProgramData && !deploymentCurrent;

  /// 重启 Windows 系统服务（UAC 提权 + 两段式状态迁移轮询确认完成）。
  ///
  /// 支持 ProgramData 部署时，若部署清单未与 bundled 摘要一致，则改走提权
  /// `install`（部署 + 重新注册 + 启动）；否则沿用两段式 `restart`。
  /// 供 helper 更新落盘后使新版服务无感生效。
  @override
  Future<bool> restartService() async {
    try {
      final io.Directory dir = await _storageDir();
      final io.File helperExe = io.File(p.join(dir.path, WindowsConstants.helperFileName));
      if (!await helperExe.exists()) {
        return false;
      }
      final cli = _buildCli(dir);
      final bool supported = await _supportsProgramDataDeployment(dir);
      if (supported) {
        final bool current = await _isDeploymentCurrent();
        if (shouldDeployBeforeRestart(supportsProgramData: supported, deploymentCurrent: current)) {
          return await cli.deploy(isCurrent: _isDeploymentCurrent, queryStatus: queryServiceStatus);
        }
      }
      return await cli.restart();
    } catch (e) {
      debugPrint('flutter_sing_box 插件重启服务失败, $e');
      return false;
    }
  }

  /// 安装 Windows 系统服务（UAC 提权经 helper CLI）。
  ///
  /// 服务可执行文件与 sing-box 配置路径由 [CoreStorage] 当前使用项决定。
  @override
  Future<bool> installService({
    required String serviceName,
    required String displayName,
    required String description,
  }) async {
    try {
      final io.Directory dir = await CoreStorage().getStorageDirectory();
      final String usingConfig = (await CoreStorage().getUsingConfig()).path;
      HelperConfig config = HelperConfig(
        helperServiceName: serviceName,
        helperServiceDisplayName: displayName,
        helperServiceDescription: description,
        singBoxExecute: p.join(dir.path, WindowsConstants.singBoxFileName),
        singBoxConfig: usingConfig,
      );
      final io.File helperExe = io.File(p.join(dir.path, WindowsConstants.helperFileName));
      if (!await helperExe.exists()) {
        return false;
      }
      final cli = _buildCli(dir);
      return await cli.install(config);
    } catch (e) {
      debugPrint('flutter_sing_box 插件安装服务失败, $e');
      return false;
    }
  }

  /// 卸载 Windows 系统服务；helper.exe 缺失或异常时返回 `false`。
  @override
  Future<bool> uninstallService() async {
    try {
      final io.Directory dir = await CoreStorage().getStorageDirectory();
      final io.File helperExe = io.File(p.join(dir.path, WindowsConstants.helperFileName));
      if (!await helperExe.exists()) {
        return false;
      }
      final cli = _buildCli(dir);
      return await cli.uninstall();
    } catch (e) {
      debugPrint('flutter_sing_box 插件卸载服务失败, $e');
      return false;
    }
  }

  /// 启动已安装的 Windows 系统服务；helper.exe 缺失或异常时返回 `false`。
  @override
  Future<bool> startService() async {
    try {
      final io.Directory dir = await CoreStorage().getStorageDirectory();
      final io.File helperExe = io.File(p.join(dir.path, WindowsConstants.helperFileName));
      if (!await helperExe.exists()) {
        return false;
      }
      final cli = _buildCli(dir);
      return await cli.start();
    } catch (e) {
      debugPrint('flutter_sing_box 插件启动服务失败, $e');
      return false;
    }
  }

  /// 停止 Windows 系统服务；helper.exe 缺失或异常时返回 `false`。
  @override
  Future<bool> stopService() async {
    try {
      final io.Directory dir = await CoreStorage().getStorageDirectory();
      final io.File helperExe = io.File(p.join(dir.path, WindowsConstants.helperFileName));
      if (!await helperExe.exists()) {
        return false;
      }
      final cli = _buildCli(dir);
      return await cli.stop();
    } catch (e) {
      debugPrint('flutter_sing_box 插件停止服务失败, $e');
      return false;
    }
  }

  /// 返回内置 sing-box 内核版本号（由 `tool/gen_models.dart` 随 `libbox` 同步生成）；服务没更新时，正在运行的可能是旧版本。
  @override
  Future<String> getSingBoxVersion() async {
    return kSingBoxVersion;
  }

  /// 经 helper HTTP API 启动代理（失败不抛出，原因经 [proxyStateStream] 下发）。
  @override
  Future<void> startVpn() async {
    await HelperHttpClient().start();
  }

  /// 经 helper HTTP API 停止代理。
  @override
  Future<void> stopVpn() async {
    await HelperHttpClient().stop();
  }

  /// 经 helper HTTP API 重启代理（等价于配置重载）。
  @override
  Future<void> serviceReload() async {
    await HelperHttpClient().restart();
  }

  /// 经 Clash API 设置代理模式，并在后台异步刷新模式流。
  @override
  Future<void> setClashMode(String mode) async {
    await ClashHttpClient().setClashMode(mode);
    unawaited(_refreshClashMode());
  }

  /// 经 Clash API 在 [groupTag] 分组中选中 [outboundTag] 出站。
  @override
  Future<void> selectOutbound({required String groupTag, required String outboundTag}) async {
    await ClashHttpClient().setOutbound(groupTag: groupTag, outboundTag: outboundTag);
  }

  /// Windows 端无持久化展开状态，空实现。
  @override
  Future<void> setGroupExpand({required String groupTag, required bool isExpand}) async {}

  /// 经 Clash API 对 [groupTag] 分组执行 URL 测速。
  ///
  /// 和 Android 一样发出就返回，结果经 [groupStream] 送出。内核测完整组才回答请求，可能要
  /// 几分钟；这期间断开连接或重载配置，请求会以连接错误结束，这不是测速结果，只记日志。
  @override
  Future<void> urlTest({required String groupTag}) async {
    unawaited(
      ClashHttpClient().testGroup(groupTag).catchError((Object error) {
        debugPrint('urlTest($groupTag) failed: $error');
      }),
    );
  }

  ProxyState _lastProxyState = ProxyState.stopped;
  StreamController<ProxyState>? _proxyStateStreamController;

  StreamController<ProxyState> get _controller {
    _proxyStateStreamController ??= StreamController<ProxyState>.broadcast();
    return _proxyStateStreamController!;
  }

  /// 供 HelperHttpClient 调用,取代直接访问 controller。
  ///
  /// 连接成功(started)时顺带后台刷新代理模式——clash mode 的数据来源与推送
  /// 都内聚在本类,HelperHttpClient 只管 helper service 控制与状态转发。
  void emitProxyState(ProxyState state) {
    _lastProxyState = state;
    _controller.add(state);
    if (state == ProxyState.started) {
      unawaited(_refreshClashMode());
      _startGroupRefresh();
      _startLogSubscribe();
      _startTrafficSubscribe();
      _startHelperWatch();
      // 系统代理模式：sing-box 已起，设系统代理
      if (CsSettingsStorage().proxyMode == ProxyMode.systemProxy) {
        unawaited(SystemProxyService().enable());
      } else if (CsSettingsStorage().systemProxyActive) {
        // 连接中切到 TUN：重载只经过 starting → started，不会走到下面 stopped 的清理
        unawaited(SystemProxyService().disable());
      }
    } else {
      // 任何离开 started 的状态（启动中/停止中/已停止）都终止存活轮询
      _cancelHelperWatch();
      // is ProxyStopped 覆盖带 errMessage 的异常停止（启动失败、内核崩溃、
      // 存活轮询发现的 helper 崩溃）——这些场景同样需要停副作用流、清系统代理
      if (state is ProxyStopped) {
        _cancelGroupRefresh();
        _cancelLogSubscribe();
        _cancelTrafficSubscribe();
        // 只要标志位说系统代理还开着就清(覆盖断开/切换重启/崩溃后停止)
        if (CsSettingsStorage().systemProxyActive) {
          unawaited(SystemProxyService().disable());
        }
      }
    }
  }

  /// 连接成功后拉取代理模式并回推到 clashModeStream。
  ///
  /// fire-and-forget: 失败仅 debugPrint,不影响 proxyState 流、不阻塞连接流程。
  /// 9090 在 sing-box 进程刚拉起时未必就绪,故重试 3 次、间隔 800ms。
  Future<void> _refreshClashMode() async {
    const int maxAttempts = 3;
    const Duration interval = Duration(milliseconds: 800);
    for (int i = 0; i < maxAttempts; i++) {
      try {
        final mode = await ClashHttpClient().getClashMode();
        emitClashMode(mode);
        return;
      } catch (e) {
        debugPrint('拉取 clash mode 失败 (第 ${i + 1}/$maxAttempts 次): $e');
        if (i < maxAttempts - 1) {
          await Future.delayed(interval);
        }
      }
    }
    debugPrint('拉取 clash mode 最终失败,放弃本轮刷新');
  }

  /// group 轮询的「代」：每次启动新一轮自增,使上一轮自动退出;
  /// stopped / dispose 也自增以取消所有在飞轮询。
  int _groupRefreshGeneration = 0;

  /// 启动一轮新的 group 轮询;自增 generation 使上一轮自动退出,
  /// 天然处理 start/restart/status 多处重复触发 started 的并发防护。
  void _startGroupRefresh() {
    final int gen = ++_groupRefreshGeneration;
    unawaited(_refreshClientGroup(gen));
  }

  /// 取消所有在飞的 group 轮询(stopped / dispose 调用)。
  void _cancelGroupRefresh() {
    _groupRefreshGeneration++;
  }

  /// helper 存活轮询的「代」：每次启动新一轮自增使上一轮自动退出;
  /// 离开 started（停止中/已停止/重启过渡）与 dispose 也自增以取消所有在飞轮询。
  int _helperWatchGeneration = 0;

  /// 存活轮询间隔；默认 [WindowsConstants.helperWatchInterval]，测试可缩短。
  @visibleForTesting
  Duration helperWatchInterval = WindowsConstants.helperWatchInterval;

  /// 存活轮询的探测点：默认查 helper /status；测试可覆写。
  @visibleForTesting
  Future<String> Function() helperStatusProbe = () => HelperHttpClient().probeStatus();

  /// 启动一轮新的 helper 存活轮询;自增 generation 使上一轮自动退出,
  /// 天然处理 start/restart/status 多处重复触发 started 的并发防护。
  void _startHelperWatch() {
    final gen = ++_helperWatchGeneration;
    unawaited(_watchHelperAlive(gen));
  }

  /// 取消所有在飞的存活轮询(离开 started / dispose 调用)。
  void _cancelHelperWatch() {
    _helperWatchGeneration++;
  }

  /// 连接期间周期探测 helper /status,感知 helper 服务/sing-box 异常退出——
  /// 此前 helper 崩溃后 App 无从得知,UI 一直显示已连接(issue #19 验收反馈)。
  ///
  /// 探测返回 running 无动作;返回 stopped(sing-box 已退出)或连接失败
  /// (helper 服务崩溃,[_get] 重读配置重试后仍失败)时 emit 带 errMessage 的
  /// ProxyStopped 归位 UI,本轮监视结束。fire-and-forget,不影响连接流程。
  /// 用 [gen] 配合 [_helperWatchGeneration] 做取消与重复 started 的并发防护,
  /// emit 前复查 gen 与当前状态,避免用户主动 stop/restart 途中误报。
  Future<void> _watchHelperAlive(int gen) async {
    while (gen == _helperWatchGeneration && _lastProxyState == ProxyState.started) {
      await Future.delayed(helperWatchInterval);
      if (gen != _helperWatchGeneration || _lastProxyState != ProxyState.started) return;
      try {
        final status = await helperStatusProbe();
        if (gen != _helperWatchGeneration || _lastProxyState != ProxyState.started) return;
        if (status == 'running') continue;
        emitProxyState(const ProxyStopped(errMessage: '代理内核已停止运行。'));
        return;
      } catch (_) {
        if (gen != _helperWatchGeneration || _lastProxyState != ProxyState.started) return;
        emitProxyState(const ProxyStopped(errMessage: 'Clash Service 服务意外停止运行。'));
        return;
      }
    }
  }

  /// 连接成功后每秒持续拉取 proxies 回推 groupStream,直到 stopped / dispose 取消。
  ///
  /// fire-and-forget: 失败仅 debugPrint、不中断循环、不影响 proxyState 流。
  /// 串行循环(上一次完成才发下一次)避免请求重叠;用 [gen] 配合
  /// [_groupRefreshGeneration] 做取消与重复 started 的并发防护。
  Future<void> _refreshClientGroup(int gen) async {
    while (gen == _groupRefreshGeneration) {
      try {
        final groups = await ClashHttpClient().getGroups();
        // 拉取期间若已被取消(generation 变了),丢弃这次结果,避免把过期数据推给 UI。
        if (gen == _groupRefreshGeneration) {
          emitClientGroups(groups);
        }
      } catch (e) {
        debugPrint('拉取 proxies 失败: $e');
      }
      await Future.delayed(const Duration(seconds: 1));
    }
  }

  /// 注：`async*` 在首帧与订阅广播流之间存在极窄的事件丢失窗口；当前窗口
  /// 可接受，暂不改为 `Stream.multi`。
  /// 代理状态流；新订阅者立即获得当前状态。
  @override
  Stream<ProxyState> get proxyStateStream async* {
    yield _lastProxyState; // 新订阅者立即拿到当前状态
    yield* _controller.stream;
  }

  StreamController<ClientClashMode>? _clashModeStreamController;
  ClientClashMode? _lastClashMode;

  StreamController<ClientClashMode> get _clashModeController {
    _clashModeStreamController ??= StreamController<ClientClashMode>.broadcast();
    return _clashModeStreamController!;
  }

  /// 供 HelperHttpClient 在连接成功后回调,取代直接访问 controller。
  void emitClashMode(ClientClashMode mode) {
    _lastClashMode = mode;
    _clashModeController.add(mode);
  }

  /// 注：`async*` 在首帧与订阅广播流之间存在极窄的事件丢失窗口，与
  /// `proxyStateStream` 一致；暂不改为 `Stream.multi`。
  /// Clash 模式流；新订阅者立即获得最近一次模式。
  @override
  Stream<ClientClashMode> get clashModeStream async* {
    if (_lastClashMode != null) yield _lastClashMode!; // 新订阅者立即拿到当前模式
    yield* _clashModeController.stream;
  }

  StreamController<List<ClientGroup>>? _clientGroupStreamController;
  List<ClientGroup>? _clientGroups;

  StreamController<List<ClientGroup>> get _clientGroupController {
    _clientGroupStreamController ??= StreamController<List<ClientGroup>>.broadcast();
    return _clientGroupStreamController!;
  }

  /// 供 HelperHttpClient 在连接成功后回调,取代直接访问 controller。
  void emitClientGroups(List<ClientGroup> groups) {
    _clientGroups = groups;
    _clientGroupController.add(groups);
  }

  /// 分组列表流；新订阅者立即获得最近一次分组数据。
  @override
  Stream<List<ClientGroup>> get groupStream async* {
    if (_clientGroups != null) yield _clientGroups!; // 新订阅者立即拿到当前模式
    yield* _clientGroupController.stream;
  }

  StreamController<List<ClientLog>>? _logStreamController;

  StreamController<List<ClientLog>> get _logController {
    _logStreamController ??= StreamController<List<ClientLog>>.broadcast();
    return _logStreamController!;
  }

  /// 推送日志到 logStream。日志是事件流而非状态，不做 _last 缓存重放
  /// （切页面的订阅者不应看到重复的最后一条），与 Android 端行为一致。
  void emitLogs(List<ClientLog> logs) {
    _logController.add(logs);
  }

  /// 内核日志流（事件型，不做缓存重放）。
  @override
  Stream<List<ClientLog>> get logStream => _logController.stream;

  StreamSubscription<List<ClientLog>>? _logSubscription;
  Timer? _logReconnectTimer;

  /// 启动 Clash API 日志 WS 订阅（started 时调用）。
  ///
  /// 重复 started（restart/status 多处触发）时先取消旧订阅再重连，天然幂等。
  void _startLogSubscribe() {
    _cancelLogSubscribe();
    _logSubscription = ClashHttpClient().subscribeLogs().listen(
      emitLogs,
      onError: (Object e) => debugPrint('日志流订阅出错: $e'),
      onDone: _scheduleLogReconnect,
    );
  }

  /// 取消日志订阅与在途重连（stopped / dispose 调用）。
  void _cancelLogSubscribe() {
    _logReconnectTimer?.cancel();
    _logReconnectTimer = null;
    unawaited(_logSubscription?.cancel());
    _logSubscription = null;
  }

  /// 断线/出错后延迟 2 秒重连：仅当仍处于 started 且未被显式取消。
  ///
  /// 重试间隔同时覆盖「started 时 sing-box 刚拉起、Clash API 尚未就绪」的场景，
  /// 与 [_refreshClashMode] 的重试理由一致。
  void _scheduleLogReconnect() {
    if (_lastProxyState != ProxyState.started) return;
    _logReconnectTimer?.cancel();
    _logReconnectTimer = Timer(const Duration(seconds: 2), () {
      if (_lastProxyState == ProxyState.started) {
        _startLogSubscribe();
      }
    });
  }

  StreamController<ClientStatus>? _clientStatusStreamController;

  StreamController<ClientStatus> get _clientStatusController {
    _clientStatusStreamController ??= StreamController<ClientStatus>.broadcast();
    return _clientStatusStreamController!;
  }

  /// 推送实时流量状态到 [connectedStatusStream]（事件流，不做旧值缓存重放）。
  void emitClientStatus(ClientStatus status) {
    _clientStatusController.add(status);
  }

  /// 连接实时流量状态流（事件型，不做缓存重放）。
  @override
  Stream<ClientStatus> get connectedStatusStream => _clientStatusController.stream;

  StreamSubscription<ClientStatus>? _trafficSubscription;
  Timer? _trafficReconnectTimer;

  /// 流量流断线重连延迟；默认 2 秒，测试可缩短。
  @visibleForTesting
  Duration trafficReconnectDelay = const Duration(seconds: 2);

  void _startTrafficSubscribe() {
    _cancelTrafficSubscribe();
    _trafficSubscription = ClashHttpClient().subscribeTraffic().listen(
      emitClientStatus,
      onError: (Object e) => debugPrint('流量流订阅出错: $e'),
      onDone: _scheduleTrafficReconnect,
    );
  }

  void _cancelTrafficSubscribe() {
    _trafficReconnectTimer?.cancel();
    _trafficReconnectTimer = null;
    unawaited(_trafficSubscription?.cancel());
    _trafficSubscription = null;
  }

  void _scheduleTrafficReconnect() {
    if (_lastProxyState != ProxyState.started) return;
    _trafficReconnectTimer?.cancel();
    _trafficReconnectTimer = Timer(trafficReconnectDelay, () {
      if (_lastProxyState == ProxyState.started) {
        _startTrafficSubscribe();
      }
    });
  }

  /// 释放全部轮询任务与广播流控制器。
  void dispose() {
    _cancelGroupRefresh();
    _cancelHelperWatch();
    _cancelLogSubscribe();
    _cancelTrafficSubscribe();
    _proxyStateStreamController?.close();
    _proxyStateStreamController = null;
    _clashModeStreamController?.close();
    _clashModeStreamController = null;
    _clientGroupStreamController?.close();
    _clientGroupStreamController = null;
    _logStreamController?.close();
    _logStreamController = null;
    _clientStatusStreamController?.close();
    _clientStatusStreamController = null;
  }
}
