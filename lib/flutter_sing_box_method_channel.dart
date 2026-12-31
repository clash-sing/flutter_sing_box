import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'flutter_sing_box.dart';
import 'flutter_sing_box_platform_interface.dart';

/// 基于 MethodChannel / EventChannel 的 [FlutterSingBoxPlatform] 实现（Android / macOS / iOS）。
class MethodChannelFlutterSingBox extends FlutterSingBoxPlatform {
  /// 构造基于 MethodChannel 的平台实现；可选参数仅供单元测试注入。
  MethodChannelFlutterSingBox({
    bool? isApple,
    Future<bool> Function()? ruleSetExtractor,
    Future<io.Directory> Function()? legacyDocumentsResolver,
    @visibleForTesting String? appleSharedDirectoryOverride,
  }) : _isApple = isApple ?? (io.Platform.isMacOS || io.Platform.isIOS),
       _ruleSetExtractor = ruleSetExtractor ?? (() => RuleSetAssets.ensureExtracted()),
       _legacyDocumentsResolver = legacyDocumentsResolver ?? getApplicationDocumentsDirectory,
       _appleSharedDir = appleSharedDirectoryOverride;

  /// 注册本实现为平台默认实例（由 dart_plugin_registrant 调用）。
  static void registerWith() {
    FlutterSingBoxPlatform.instance = MethodChannelFlutterSingBox();
  }

  final bool _isApple;
  final Future<bool> Function() _ruleSetExtractor;
  final Future<io.Directory> Function() _legacyDocumentsResolver;
  String? _appleSharedDir;

  /// 与原生平台通信的 method channel。
  @visibleForTesting
  final methodChannel = const MethodChannel('flutter_sing_box_method');

  /// 初始化插件：
  /// 1. Apple 平台优先向原生查询 App Group 共享容器路径并写入 [CoreStorage]，
  ///    确保规则集与生效配置均落盘于主 App 与 PacketTunnel 扩展共同可读的目录；
  /// 2. 释放内置规则集，供配置里的 `initial_path` 使用（失败不阻断初始化）；
  /// 3. 转发原生 `init`。
  @override
  Future<void> init() async {
    if (_isApple) {
      try {
        final String? sharedDir = await methodChannel.invokeMethod<String>('getSharedDirectory');
        if (sharedDir != null && sharedDir.trim().isNotEmpty) {
          final targetPath = sharedDir.trim();
          _appleSharedDir = targetPath;
          io.Directory? legacyDir;
          try {
            legacyDir = await _legacyDocumentsResolver();
          } catch (e) {
            debugPrint('读取旧文档目录失败(忽略): $e');
          }
          CoreStorage().setStorageDirectoryOverride(targetPath);
          if (legacyDir != null) {
            await CoreStorage().migrateProfilesIfNeeded(
              fromDir: legacyDir,
              toDir: io.Directory(targetPath),
            );
          }
        }
      } catch (e) {
        debugPrint('获取 Apple App Group 共享目录失败，回退默认存储目录: $e');
      }
    }
    try {
      await _ruleSetExtractor();
    } catch (e) {
      debugPrint('释放内置规则集失败(忽略): $e');
    }
    await methodChannel.invokeMethod('init');
    _syncAppleEffectivePorts();
  }

  /// 启动 VPN 服务（转发原生）。
  @override
  Future<void> startVpn() async {
    return await methodChannel.invokeMethod('startVpn');
  }

  /// 苹果平台没有单独的检查进程：在 App 进程里检查时，内核崩溃会带走 App。
  @override
  bool get canCheckConfig => !_isApple;

  /// 在单独的进程里检查配置（转发原生）。
  @override
  Future<ConfigCheckResult> checkConfig(Uint8List config, {required Duration timeout}) async {
    final reply = await methodChannel.invokeMapMethod<String, String?>('checkConfig', {
      'config': config,
      'timeoutMillis': timeout.inMilliseconds,
    });
    final message = reply?['message'] ?? '';
    return switch (reply?['result']) {
      'passed' => const ConfigCheckPassed(),
      'refused' => ConfigCheckRefused(message),
      _ => ConfigCheckIncomplete(message),
    };
  }

  /// 停止 VPN 服务（转发原生）。
  @override
  Future<void> stopVpn() async {
    return await methodChannel.invokeMethod('stopVpn');
  }

  /// 重载服务配置（转发原生）。
  @override
  Future<void> serviceReload() async {
    await methodChannel.invokeMethod('serviceReload');
    _syncAppleEffectivePorts();
  }

  /// 同步 Apple `PacketTunnel` 扩展写入的 `<AppGroup>/effective_ports.json` 到 [CsSettingsStorage]，
  /// 供桌面设置页展示「实际生效端口」及节点测速读取 Clash API 实际端口。
  void _syncAppleEffectivePorts() {
    if (!_isApple) return;
    final dirPath = _appleSharedDir;
    if (dirPath == null || dirPath.isEmpty) return;
    try {
      final file = io.File('$dirPath${io.Platform.pathSeparator}effective_ports.json');
      if (!file.existsSync()) return;
      final Object? decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map<String, dynamic>) return;
      final Object? mixed = decoded['mixed'];
      final Object? clashApi = decoded['clashApi'];
      final storage = CsSettingsStorage();
      storage.effectiveMixedPort = mixed is int ? mixed : null;
      storage.effectiveClashApiPort = clashApi is int ? clashApi : null;
    } catch (e) {
      debugPrint('同步 Apple effective_ports.json 失败(忽略): $e');
    }
  }

  /// 设置 Clash 模式（转发原生）。
  @override
  Future<void> setClashMode(String mode) async {
    return await methodChannel.invokeMethod('setClashMode', mode);
  }

  /// 在分组中选中出站（转发原生）。
  @override
  Future<void> selectOutbound({required String groupTag, required String outboundTag}) async {
    return await methodChannel.invokeMethod('selectOutbound', {
      "groupTag": groupTag,
      "outboundTag": outboundTag,
    });
  }

  /// 设置分组展开状态（转发原生）。
  @override
  Future<void> setGroupExpand({required String groupTag, required bool isExpand}) async {
    return await methodChannel.invokeMethod('setGroupExpand', {
      "groupTag": groupTag,
      "isExpand": isExpand,
    });
  }

  /// 对分组执行 URL 测速（转发原生）。
  @override
  Future<void> urlTest({required String groupTag}) async {
    return await methodChannel.invokeMethod('urlTest', groupTag);
  }

  /// 获取 sing-box 内核版本号（转发原生）。
  @override
  Future<String> getSingBoxVersion() async {
    return await methodChannel.invokeMethod('getSingBoxVersion');
  }

  /// 非 Windows 平台默认实现：无系统服务概念，返回 [WindowsServiceStatus.unsupported]。
  @override
  Future<WindowsServiceStatus> queryServiceStatus() async {
    // Android / iOS 等非 Windows 桌面平台走此默认实现，无该服务概念。
    return WindowsServiceStatus.unsupported;
  }

  /// 非 Windows 平台默认实现：无系统服务概念，恒返回 `true`。
  @override
  Future<bool> installService({
    required String serviceName,
    required String displayName,
    required String description,
  }) async => true;

  /// 非 Windows 平台默认实现：恒返回 `false`。
  @override
  Future<bool> uninstallService() async => false;

  /// 非 Windows 平台默认实现：恒返回 `false`。
  @override
  Future<bool> startService() async => false;

  /// 非 Windows 平台默认实现：恒返回 `false`。
  @override
  Future<bool> stopService() async => false;

  /// 非 Windows 平台无 helper 更新概念，恒返回 `false`。
  @override
  Future<bool> hasPendingHelperUpdate() async => false;

  /// 非 Windows 平台无 helper 服务概念，恒返回 `false`。
  @override
  Future<bool> restartService() async => false;

  final _eventChannelConnectedStatus = const EventChannel('connected_status_event');
  Stream<ClientStatus>? _connectedStatusStream;

  /// 客户端连接状态流（EventChannel `connected_status_event`）。
  @override
  Stream<ClientStatus> get connectedStatusStream {
    _connectedStatusStream ??= _eventChannelConnectedStatus.receiveBroadcastStream().map((data) {
      return ClientStatus.fromJson(jsonDecode(data));
    });
    return _connectedStatusStream!;
  }

  final _eventChannelGroup = const EventChannel('group_event');
  Stream<List<ClientGroup>>? _groupStream;

  /// 分组列表流（EventChannel `group_event`）。
  @override
  Stream<List<ClientGroup>> get groupStream {
    _groupStream ??= _eventChannelGroup.receiveBroadcastStream().map((data) {
      final List<dynamic> list = jsonDecode(data);
      final groups = list.map((item) {
        return ClientGroup.fromJson(item);
      }).toList();
      return groups;
    });
    return _groupStream!;
  }

  final _eventChannelClashMode = const EventChannel('clash_mode_event');
  Stream<ClientClashMode>? _clashModeStream;

  /// Clash 模式流（EventChannel `clash_mode_event`）。
  @override
  Stream<ClientClashMode> get clashModeStream {
    _clashModeStream ??= _eventChannelClashMode.receiveBroadcastStream().map(
      (data) => ClientClashMode.fromJson(jsonDecode(data)),
    );
    return _clashModeStream!;
  }

  final _eventChannelLog = const EventChannel('log_event');
  Stream<List<ClientLog>>? _logStream;

  /// 内核日志流（EventChannel `log_event`，按批推送）。
  @override
  Stream<List<ClientLog>> get logStream {
    _logStream ??= _eventChannelLog.receiveBroadcastStream().map(
      (data) => (jsonDecode(data) as List<dynamic>)
          .map((item) => ClientLog.fromJson(item as Map<String, dynamic>))
          .toList(),
    );
    return _logStream!;
  }

  final _eventChannelProxyState = const EventChannel('proxy_state_event');
  ProxyState _lastProxyState = ProxyState.stopped;
  StreamController<ProxyState>? _proxyStateBroadcast;
  StreamSubscription<dynamic>? _proxyStateNativeSub;
  int _proxyStateListeners = 0;
  Stream<ProxyState>? _proxyStateStream;

  void _ensureProxyStateNativeSubscription() {
    if (_proxyStateNativeSub != null) return;
    _proxyStateNativeSub = _eventChannelProxyState.receiveBroadcastStream().listen(
      (data) {
        debugPrint('proxyStateStream handleData: $data');
        final state = ProxyState.fromName(data.toString());
        if (state is ProxyStarted) {
          _syncAppleEffectivePorts();
        }
        _lastProxyState = state;
        _proxyStateBroadcast?.add(state);
      },
      onError: (Object error, StackTrace stackTrace) {
        debugPrint('proxyStateStream handleError: $error');
        // 原生侧异常停止经 EventSink.error(code: "Stopped", message: 错误信息) 下发，
        // PlatformException.message 即错误原因；其他错误兜底用 toString。
        final message = error is PlatformException ? error.message : null;
        final state = ProxyStopped(errMessage: message ?? error.toString());
        _lastProxyState = state;
        _proxyStateBroadcast?.add(state);
      },
    );
  }

  /// 代理状态流（EventChannel `proxy_state_event`）；原生 error 转为带 errMessage 的 [ProxyStopped]。
  ///
  /// 广播流且缓存最近状态：每个新订阅者立即同步收到当前状态（初始为 [ProxyState.stopped]），
  /// 避免二次订阅调用 `proxyStateStream.first`（如桌面退出停代理）时永久挂起。
  @override
  Stream<ProxyState> get proxyStateStream {
    return _proxyStateStream ??= Stream<ProxyState>.multi((controller) {
      final broadcast = _proxyStateBroadcast ??= StreamController<ProxyState>.broadcast(sync: true);
      _proxyStateListeners++;
      _ensureProxyStateNativeSubscription();
      controller.add(_lastProxyState);
      // 收到原生事件后当场转发：多等一轮的话，和状态一起送来的模式、分组会排到它前面
      final sub = broadcast.stream.listen(controller.addSync, onError: controller.addErrorSync);
      controller.onCancel = () async {
        await sub.cancel();
        _proxyStateListeners--;
        if (_proxyStateListeners <= 0) {
          _proxyStateListeners = 0;
          final nativeSub = _proxyStateNativeSub;
          _proxyStateNativeSub = null;
          await nativeSub?.cancel();
        }
      };
    }, isBroadcast: true);
  }
}
