import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_sing_box/flutter_sing_box.dart';
import 'package:flutter_sing_box/src/data/models/clash/clash_api_proxy.dart';
import 'package:flutter_sing_box/src/data/models/clash/clash_configs.dart';

/// ws://127.0.0.1:9090/logs
/// ws://127.0.0.1:9090/connections?token=
/// ws://127.0.0.1:9090/memory?token=
/// ws://127.0.0.1:9090/traffic?token=

/// Clash API HTTP/WS 客户端（端口与设置存储同源，变更即生效）。
class ClashHttpClient {
  ClashHttpClient._();
  static final ClashHttpClient _instance = ClashHttpClient._();

  /// 单例工厂构造器。
  factory ClashHttpClient() => _instance;

  /// 实际使用的 Clash API 端口：优先上次实际生效端口，无记录时回退设置端口。
  int get _effectiveClashApiPort =>
      CsSettingsStorage().effectiveClashApiPort ?? CsSettingsStorage().getClashApiPort();

  /// Clash API WebSocket 基地址，端口与 [dio] 同源（effective 端口），端口变更即生效。
  String get _wsBaseUrl => 'ws://127.0.0.1:$_effectiveClashApiPort';

  Dio? _dio;
  int? _dioPort;

  /// Dio 实例；Clash API 端口变更时整体重建。
  Dio get dio {
    final port = _effectiveClashApiPort;
    if (_dio == null || _dioPort != port) {
      _dio = _buildDio(port); //     端口变了 → 整个 dio 重建,新 baseUrl 含新端口
      _dioPort = port;
    }
    return _dio!;
  }

  Dio _buildDio(int port) {
    final options = BaseOptions(
      baseUrl: 'http://127.0.0.1:$port',
      connectTimeout: Duration(seconds: 5),
      receiveTimeout: Duration(seconds: 5),
      headers: {'Content-Type': 'application/json', 'Accept': 'application/json'},
    );
    final Dio dio = Dio(options);
    dio.interceptors.add(LogInterceptor());
    return dio;
  }

  /// 切换代理模式（PATCH /configs）。
  Future<void> setClashMode(String mode) async {
    final response = await dio.patch('/configs', data: {'mode': mode});
    debugPrint('Set clash mode response date: ${response.data}');
  }

  /// 拉取 /configs 并映射为代理模式,供连接成功后刷新 clashModeStream。
  /// 将 [ClashConfigs] 映射为 UI 层使用的 [ClientClashMode]。
  Future<ClientClashMode> getClashMode() async {
    final response = await dio.get('/configs');
    final Map<String, dynamic> map = response.data is Map
        ? response.data
        : jsonDecode(response.data);
    final configs = ClashConfigs.fromJson(map);
    return ClientClashMode(modes: configs.modeList, currentMode: configs.mode);
  }

  /// 在分组中选中出站（`PUT /proxies/<groupTag>`）。
  Future<void> setOutbound({required String groupTag, required String outboundTag}) async {
    final response = await dio.put(
      '/proxies/${Uri.encodeComponent(groupTag)}',
      data: {'name': outboundTag},
    );
    debugPrint('setOutbound response date: ${response.data}');
  }

  /// 拉取分组列表（GET /proxies），映射为 [ClientGroup] 形态。
  Future<List<ClientGroup>> getGroups() async {
    final response = await dio.get('/proxies');
    final Map<String, dynamic> map = response.data is Map
        ? response.data
        : jsonDecode(response.data);

    final Map<String, dynamic> proxiesMap = map['proxies'];
    final List<ClashApiProxy> proxies = proxiesMap.entries.map((entry) {
      return ClashApiProxy.fromJson(entry.value as Map<String, dynamic>);
    }).toList();
    final groupProxies = proxies
        .where((proxy) => proxy.type == _ProxyType.urlTest || proxy.type == _ProxyType.selector)
        .toList();
    final List<ClientGroup> groups = groupProxies.map((proxy) {
      return ClientGroup(
        tag: proxy.name,
        type: _convert2OutboundType(proxy.type),
        selectable: proxy.type != _ProxyType.urlTest,
        selected: proxy.now ?? '',
        isExpand: false,
        items: proxy.all?.map((item) {
          ClashApiProxy proxyItem = proxies.firstWhere((p) => p.name == item);
          return ClientGroupItem(
            tag: proxyItem.name,
            type: _convert2OutboundType(proxyItem.type),
            urlTestTime: proxyItem.histories.isNotEmpty
                ? proxyItem.histories.first.localTime.millisecondsSinceEpoch
                : 0,
            urlTestDelay: proxyItem.histories.isNotEmpty ? proxyItem.histories.first.delay : 0,
          );
        }).toList(),
      );
    }).toList();
    return groups;
  }

  /// 整组测速给内核的总时限。内核每批同时测 10 个节点、每个最多 15 秒，到总时限还没测到的
  /// 节点拿不到这次的结果；Android 上的整组测速没有总时限，测完为止。10 分钟够 400 个节点。
  static const Duration _groupTestTimeout = Duration(minutes: 10);

  /// 对分组整体测速（`GET /group/<groupTag>/delay`）。内核测完整组才回答，所以这个请求
  /// 的等待时间要比总时限长。
  Future<void> testGroup(String groupTag) async {
    final params =
        'timeout=${_groupTestTimeout.inMilliseconds}&url=${Uri.encodeQueryComponent(CsSettingsStorage().getTestUrl())}';
    final response = await dio.get(
      '/group/${Uri.encodeComponent(groupTag)}/delay?$params',
      options: Options(receiveTimeout: _groupTestTimeout + const Duration(seconds: 5)),
    );
    debugPrint('testGroup response date: ${response.data}');
  }

  /// 订阅 sing-box 日志流（Clash API GET /logs WebSocket）。
  ///
  /// 每条消息 {"type":"info","payload":"..."} 解析为 [ClientLog] 并单条包 List，
  /// 与 Android 端批量接口的形状对齐；连接失败以流错误抛出，重试策略由调用方决定。
  ///
  /// 注意：dart:io WebSocket 的订阅取消既不关闭连接也不完成（会挂住
  /// `await for` 的取消传播），因此不能用 async* 直接转发 socket，
  /// 需用 controller 桥接并在 onCancel 中显式关闭 socket。
  Stream<List<ClientLog>> subscribeLogs() {
    final controller = StreamController<List<ClientLog>>();
    io.WebSocket? socket;
    var cancelled = false;
    controller.onListen = () async {
      try {
        final s = await io.WebSocket.connect('$_wsBaseUrl/logs');
        // 连接建立期间已被取消：直接关闭新连接，避免泄漏。
        if (cancelled) {
          await s.close();
          return;
        }
        socket = s;
        s.listen(
          (message) {
            final map = jsonDecode(message as String) as Map<String, dynamic>;
            // debugPrint('Clash log: $map');
            controller.add([
              ClientLog(
                level: _mapLogLevel(map['type'] as String?),
                message: map['payload'] as String? ?? '',
              ),
            ]);
          },
          onError: (Object error) {
            controller.addError(error);
            unawaited(controller.close());
          },
          onDone: () => unawaited(controller.close()),
        );
      } catch (error) {
        controller.addError(error);
        await controller.close();
      }
    };
    controller.onCancel = () async {
      cancelled = true;
      await socket?.close();
    };
    return controller.stream;
  }

  /// 订阅 sing-box 实时流量流（Clash API GET /traffic WebSocket）。
  ///
  /// 每秒收到 `{"up": <bytes>, "down": <bytes>}`，转为 [ClientStatus] 并累计总量。
  /// 复用 [subscribeLogs] 的 controller 桥接模式，在 onCancel 中显式关闭 socket。
  Stream<ClientStatus> subscribeTraffic() {
    final controller = StreamController<ClientStatus>();
    io.WebSocket? socket;
    var cancelled = false;
    var uplinkTotal = 0;
    var downlinkTotal = 0;
    controller.onListen = () async {
      try {
        final s = await io.WebSocket.connect('$_wsBaseUrl/traffic');
        if (cancelled) {
          await s.close();
          return;
        }
        socket = s;
        s.listen(
          (message) {
            if (controller.isClosed) return;
            final map = jsonDecode(message as String) as Map<String, dynamic>;
            final uplink = (map['up'] as num?)?.toInt() ?? 0;
            final downlink = (map['down'] as num?)?.toInt() ?? 0;
            uplinkTotal += uplink;
            downlinkTotal += downlink;
            controller.add(
              ClientStatus(
                memory: 0,
                goroutines: 0,
                connectionsIn: 0,
                connectionsOut: 0,
                trafficAvailable: true,
                uplink: uplink,
                downlink: downlink,
                uplinkTotal: uplinkTotal,
                downlinkTotal: downlinkTotal,
              ),
            );
          },
          onError: (Object error) {
            if (controller.isClosed) return;
            controller.addError(error);
            unawaited(controller.close());
          },
          onDone: () {
            if (!controller.isClosed) unawaited(controller.close());
          },
        );
      } catch (error) {
        if (!controller.isClosed) {
          controller.addError(error);
          await controller.close();
        }
      }
    };
    controller.onCancel = () async {
      cancelled = true;
      await socket?.close();
    };
    return controller.stream;
  }

  /// Clash 日志 type 字符串 → ClientLog.level 数字（0=Panic..6=Trace），未知按 info 处理。
  ///
  /// warn 同时匹配 'warn'（sing-box 实际发送）与 'warning'（Clash 生态惯例）。
  static int _mapLogLevel(String? type) {
    switch (type) {
      case 'debug':
        return 5;
      case 'info':
        return 4;
      case 'warn':
      case 'warning':
        return 3;
      case 'error':
        return 2;
      default:
        return 4;
    }
  }

  static String _convert2OutboundType(String type) {
    switch (type) {
      case _ProxyType.selector:
        return OutboundType.selector;
      case _ProxyType.urlTest:
        return OutboundType.urltest;
      case _ProxyType.direct:
        return OutboundType.direct;
      default:
        return type.toLowerCase();
    }
  }
}

abstract class _ProxyType {
  // ignore: unused_field
  static const String fallback = 'Fallback';
  static const String selector = 'Selector';
  static const String direct = 'Direct';
  static const String urlTest = 'URLTest';
}
