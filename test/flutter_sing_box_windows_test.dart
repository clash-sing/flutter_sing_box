import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_sing_box/flutter_sing_box.dart';
import 'package:flutter_sing_box/src/constants/windows_constants.dart';
import 'package:flutter_sing_box/src/windows/deployment_manifest.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'test_utils.dart';

void main() {
  group('FlutterSingBoxWindows.clashModeStream', () {
    test('emitClashMode 后 stream 推送该模式（缓存路径）', () async {
      final platform = FlutterSingBoxWindows();
      final mode = ClientClashMode(modes: ['rule', 'global', 'direct'], currentMode: 'global');

      platform.emitClashMode(mode);

      final result = await platform.clashModeStream.first;
      expect(result.currentMode, 'global');
      expect(result.modes, ['rule', 'global', 'direct']);
    });
  });

  group('FlutterSingBoxWindows.logStream', () {
    setUp(CsSettingsStorage.mockInit);

    test('emitLogs 后 stream 推送该日志（无缓存，事件流）', () async {
      final platform = FlutterSingBoxWindows();

      // 先订阅再 emit：日志是事件流，无 _last 缓存重放
      final firstLog = platform.logStream.first;
      platform.emitLogs([const ClientLog(level: 4, message: 'hi')]);
      final logs = await firstLog.timeout(const Duration(seconds: 5));
      expect(logs.single.level, 4);
      expect(logs.single.message, 'hi');
    });

    test('started 后订阅 Clash API 日志，stopped 后断开订阅', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      CsSettingsStorage().setClashApiPort(server.port);

      final connected = Completer<WebSocket>();
      server.listen((request) async {
        if (request.uri.path == '/logs') {
          connected.complete(await WebSocketTransformer.upgrade(request));
        } else {
          // _refreshClashMode/_refreshClientGroup 会轮询 /configs、/proxies，回 404 即可
          request.response.statusCode = 404;
          await request.response.close();
        }
      });

      final platform = FlutterSingBoxWindows();
      final received = <String>[];
      final sub = platform.logStream.listen((logs) => received.add(logs.single.message));

      platform.emitProxyState(ProxyState.started);
      final serverSocket = await connected.future;
      serverSocket.listen((_) {});
      serverSocket.add(jsonEncode({'type': 'info', 'payload': 'L1'}));
      await until(() => received.contains('L1'));
      expect(received, ['L1']);

      platform.emitProxyState(ProxyState.stopped);
      // stopped 后底层 WS 被断开（服务端感知 done），此后不再有日志推送。
      await serverSocket.done.timeout(const Duration(seconds: 5));

      await sub.cancel();
      platform.dispose();
    });
  });

  group('FlutterSingBoxWindows.connectedStatusStream', () {
    setUp(CsSettingsStorage.mockInit);

    test('emitClientStatus 后 stream 推送状态（无缓存，事件流）', () async {
      final platform = FlutterSingBoxWindows();

      final firstStatus = platform.connectedStatusStream.first;
      platform.emitClientStatus(
        ClientStatus(
          memory: 0,
          goroutines: 0,
          connectionsIn: 0,
          connectionsOut: 0,
          trafficAvailable: true,
          uplink: 128,
          downlink: 512,
          uplinkTotal: 128,
          downlinkTotal: 512,
        ),
      );
      final status = await firstStatus.timeout(const Duration(seconds: 5));
      expect(status.trafficAvailable, isTrue);
      expect(status.uplink, 128);
      expect(status.downlink, 512);
      platform.dispose();
    });

    test('started 后订阅 Clash API /traffic，stopped 后断开订阅', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      CsSettingsStorage().setClashApiPort(server.port);

      final connected = Completer<WebSocket>();
      server.listen((request) async {
        if (request.uri.path == '/traffic') {
          connected.complete(await WebSocketTransformer.upgrade(request));
        } else {
          request.response.statusCode = 404;
          await request.response.close();
        }
      });

      final platform = FlutterSingBoxWindows();
      final received = <ClientStatus>[];
      final sub = platform.connectedStatusStream.listen(received.add);

      platform.emitProxyState(ProxyState.started);
      final serverSocket = await connected.future;
      serverSocket.listen((_) {});
      serverSocket.add(jsonEncode({'up': 1024, 'down': 2048}));
      await until(() => received.isNotEmpty);
      expect(received.single.trafficAvailable, isTrue);
      expect(received.single.uplink, 1024);
      expect(received.single.downlink, 2048);

      platform.emitProxyState(ProxyState.stopped);
      await serverSocket.done.timeout(const Duration(seconds: 5));

      await sub.cancel();
      platform.dispose();
    });

    test('started 时 /traffic 初次握手失败后自动重连并恢复推送', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      CsSettingsStorage().setClashApiPort(server.port);

      var attempts = 0;
      final connected = Completer<WebSocket>();
      server.listen((request) async {
        if (request.uri.path == '/traffic') {
          attempts++;
          if (attempts == 1) {
            request.response.statusCode = 503;
            await request.response.close();
            return;
          }
          if (!connected.isCompleted) {
            connected.complete(await WebSocketTransformer.upgrade(request));
          }
        } else {
          request.response.statusCode = 404;
          await request.response.close();
        }
      });

      final platform = FlutterSingBoxWindows()
        ..trafficReconnectDelay = const Duration(milliseconds: 50);
      final received = <ClientStatus>[];
      final sub = platform.connectedStatusStream.listen(received.add);

      platform.emitProxyState(ProxyState.started);
      final serverSocket = await connected.future.timeout(const Duration(seconds: 5));
      serverSocket.listen((_) {});
      serverSocket.add(jsonEncode({'up': 512, 'down': 4096}));
      await until(() => received.isNotEmpty);
      expect(attempts, greaterThanOrEqualTo(2));
      expect(received.single.uplink, 512);
      expect(received.single.downlink, 4096);

      platform.emitProxyState(ProxyState.stopped);
      await serverSocket.done.timeout(const Duration(seconds: 5));
      await sub.cancel();
      platform.dispose();
    });
  });

  group('FlutterSingBoxWindows.helper 存活轮询', () {
    setUp(CsSettingsStorage.mockInit);

    /// 起一个 404 服务器吸收 started 触发的 Clash API 副作用流（clash mode/group/log）。
    Future<void> setUpClashStub() async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      server.listen((request) async {
        request.response.statusCode = 404;
        await request.response.close();
      });
      CsSettingsStorage().setClashApiPort(server.port);
      addTearDown(() => server.close(force: true));
    }

    /// 平台实例 + 探测注入 + 状态流收集，返回收集列表。
    List<ProxyState> setUpPlatform(
      FlutterSingBoxWindows platform, {
      Future<String> Function()? probe,
      Duration interval = const Duration(milliseconds: 30),
    }) {
      platform.helperWatchInterval = interval;
      platform.helperStatusProbe = probe ?? (() async => 'running');
      final events = <ProxyState>[];
      final sub = platform.proxyStateStream.listen(events.add);
      addTearDown(() async {
        await sub.cancel();
        platform.dispose();
      });
      return events;
    }

    test('探测失败（helper 服务崩溃）→ emit 带 errMessage 的 ProxyStopped', () async {
      await setUpClashStub();
      final platform = FlutterSingBoxWindows();
      var probeCount = 0;
      final events = setUpPlatform(
        platform,
        probe: () async {
          probeCount++;
          if (probeCount <= 2) return 'running';
          throw Exception('connection refused');
        },
      );

      await Future<void>.delayed(Duration.zero); // 收初始 stopped 重放
      platform.emitProxyState(ProxyState.started);
      await until(() => events.any((e) => e is ProxyStopped && e.errMessage != null));

      expect(events[0], ProxyState.stopped); // 初始重放
      expect(events[1], ProxyState.started);
      final stopped = events.last as ProxyStopped;
      expect(stopped.errMessage, contains('Clash Service 服务意外停止运行'));
    });

    test('探测返回 stopped（sing-box 退出）→ emit 带 errMessage 的 ProxyStopped', () async {
      await setUpClashStub();
      final platform = FlutterSingBoxWindows();
      final events = setUpPlatform(platform, probe: () async => 'stopped');

      await Future<void>.delayed(Duration.zero);
      platform.emitProxyState(ProxyState.started);
      await until(() => events.any((e) => e is ProxyStopped && e.errMessage != null));

      final stopped = events.last as ProxyStopped;
      expect(stopped.errMessage, contains('代理内核已停止运行'));
    });

    // 非 Windows 的测试主机上默认实现不读写注册表，这里只验证清理被触发；
    // 写回原值由 system_proxy_service_test.dart 覆盖。
    test('连接中从系统代理切到 TUN（重载后直接 started）：触发系统代理的清理', () async {
      await setUpClashStub();
      final platform = FlutterSingBoxWindows();
      setUpPlatform(platform);
      CsSettingsStorage().proxyMode = ProxyMode.systemProxy;
      platform.emitProxyState(ProxyState.started);
      await until(() => CsSettingsStorage().systemProxyActive);

      CsSettingsStorage().proxyMode = ProxyMode.tun;
      platform.emitProxyState(ProxyState.starting);
      platform.emitProxyState(ProxyState.started);
      await until(() => !CsSettingsStorage().systemProxyActive);
      expect(CsSettingsStorage().systemProxyBackup, isNull);
      platform.emitProxyState(ProxyState.stopped);
    }, skip: Platform.isWindows ? '会改写这台机器真实的系统代理' : false);

    test('stopped 后轮询终止，不再探测', () async {
      await setUpClashStub();
      final platform = FlutterSingBoxWindows();
      var probeCount = 0;
      final events = setUpPlatform(
        platform,
        probe: () async {
          probeCount++;
          return 'running';
        },
      );

      await Future<void>.delayed(Duration.zero);
      platform.emitProxyState(ProxyState.started);
      await until(() => probeCount >= 2);
      platform.emitProxyState(ProxyState.stopped);

      final probesAtStop = probeCount;
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(probeCount, probesAtStop);
      // 状态流只有初始重放与正常 stopped 两次，均无 errMessage（无异常停止）
      expect(events.whereType<ProxyStopped>().length, 2);
      expect(events.any((e) => e is ProxyStopped && e.errMessage != null), isFalse);
    });
  });

  group('FlutterSingBoxWindows.evaluatePendingUpdate', () {
    test('.old 不存在时短路返回 false 且不查询服务状态', () async {
      var statusCalls = 0;
      final result = await FlutterSingBoxWindows.evaluatePendingUpdate(
        oldFileExists: () async => false,
        queryStatus: () async {
          statusCalls += 1;
          return WindowsServiceStatus.running;
        },
      );
      expect(result, isFalse);
      expect(statusCalls, 0);
    });

    test('.old 存在且服务 running 返回 true', () async {
      final result = await FlutterSingBoxWindows.evaluatePendingUpdate(
        oldFileExists: () async => true,
        queryStatus: () async => WindowsServiceStatus.running,
      );
      expect(result, isTrue);
    });

    test('.old 存在且服务 stopped 返回 false', () async {
      final result = await FlutterSingBoxWindows.evaluatePendingUpdate(
        oldFileExists: () async => true,
        queryStatus: () async => WindowsServiceStatus.stopped,
      );
      expect(result, isFalse);
    });

    test('.old 存在且服务 error 返回 false', () async {
      final result = await FlutterSingBoxWindows.evaluatePendingUpdate(
        oldFileExists: () async => true,
        queryStatus: () async => WindowsServiceStatus.error,
      );
      expect(result, isFalse);
    });
  });

  group('FlutterSingBoxWindows.restoreStartupProxyState', () {
    test('服务 running：经 helper HTTP 恢复一次代理状态', () async {
      var httpCalls = 0;
      await FlutterSingBoxWindows.restoreStartupProxyState(
        queryStatus: () async => WindowsServiceStatus.running,
        restoreViaHttp: () async => httpCalls += 1,
      );
      expect(httpCalls, 1);
    });

    test('服务 stopped：跳过 HTTP 恢复（stopped 时端口必无人监听，代理状态初始即 stopped）', () async {
      var httpCalls = 0;
      await FlutterSingBoxWindows.restoreStartupProxyState(
        queryStatus: () async => WindowsServiceStatus.stopped,
        restoreViaHttp: () async => httpCalls += 1,
      );
      expect(httpCalls, 0);
    });

    test('notInstalled/unknown/error 一律跳过 HTTP 恢复', () async {
      const skipped = [
        WindowsServiceStatus.notInstalled,
        WindowsServiceStatus.unknown,
        WindowsServiceStatus.error,
      ];
      for (final status in skipped) {
        var httpCalls = 0;
        await FlutterSingBoxWindows.restoreStartupProxyState(
          queryStatus: () async => status,
          restoreViaHttp: () async => httpCalls += 1,
        );
        expect(httpCalls, 0, reason: '状态 $status 不应触发 HTTP 状态恢复');
      }
    });

    test('HTTP 恢复失败（瞬态不可达）：不上抛（best-effort，不以 Unhandled Exception 打扰启动链）', () async {
      var httpCalls = 0;
      await FlutterSingBoxWindows.restoreStartupProxyState(
        queryStatus: () async => WindowsServiceStatus.running,
        restoreViaHttp: () async {
          httpCalls += 1;
          throw Exception('connection refused');
        },
      );
      expect(httpCalls, 1);
    });
  });

  group('FlutterSingBoxWindows.evaluateDeploymentUpdate', () {
    final manifest = DeploymentManifest.fromJson({
      'schema': 1,
      'helperVersion': '0.3.0',
      'files': {
        'clash_sing_helper.exe': {'sha256': 'a', 'size': 1},
        'sing-box.exe': {'sha256': 'b', 'size': 2},
        'libcronet.dll': {'sha256': 'c', 'size': 3},
      },
    });
    const digests = {'clash_sing_helper.exe': 'a', 'sing-box.exe': 'b', 'libcronet.dll': 'c'};

    test('一致且无 .old → false', () {
      expect(
        FlutterSingBoxWindows.evaluateDeploymentUpdate(
          manifest: manifest,
          bundledDigests: digests,
          oldFileExists: false,
          status: WindowsServiceStatus.running,
        ),
        isFalse,
      );
    });

    test('.old 存在 → 已安装即 true', () {
      expect(
        FlutterSingBoxWindows.evaluateDeploymentUpdate(
          manifest: manifest,
          bundledDigests: digests,
          oldFileExists: true,
          status: WindowsServiceStatus.running,
        ),
        isTrue,
      );
    });

    test('清单缺失且服务未安装 → false', () {
      expect(
        FlutterSingBoxWindows.evaluateDeploymentUpdate(
          manifest: null,
          bundledDigests: digests,
          oldFileExists: false,
          status: WindowsServiceStatus.notInstalled,
        ),
        isFalse,
      );
    });

    test('清单缺失且服务已安装 → true', () {
      expect(
        FlutterSingBoxWindows.evaluateDeploymentUpdate(
          manifest: null,
          bundledDigests: digests,
          oldFileExists: false,
          status: WindowsServiceStatus.stopped,
        ),
        isTrue,
      );
    });
  });

  test('hasPendingHelperUpdate 在清单一致且无 .old 时短路，不查服务状态', () async {
    final dir = await Directory.systemTemp.createTemp('fsb_pending_');
    addTearDown(() => dir.delete(recursive: true));
    await File(p.join(dir.path, WindowsConstants.deploymentManifestFileName)).writeAsString(
      jsonEncode({
        'schema': 1,
        'helperVersion': '0.3.0',
        'files': {
          'clash_sing_helper.exe': {'sha256': 'a', 'size': 1},
          'sing-box.exe': {'sha256': 'b', 'size': 2},
          'libcronet.dll': {'sha256': 'c', 'size': 3},
        },
      }),
    );
    final platform = FlutterSingBoxWindows()
      ..storageDirectoryOverride = dir
      ..programDataBinDirOverride = dir.path
      ..helperVersionProbe = (() async => 1000300)
      ..setBundledDigestsForTest(const {
        'clash_sing_helper.exe': 'a',
        'sing-box.exe': 'b',
        'libcronet.dll': 'c',
      });
    var statusCalls = 0;
    platform.serviceStatusProbe = () async {
      statusCalls += 1;
      return WindowsServiceStatus.running;
    };
    expect(await platform.hasPendingHelperUpdate(), isFalse);
    expect(statusCalls, 0);
  });

  test('shouldDeployBeforeRestart 仅在支持 ProgramData 且部署非当前时为 true', () {
    expect(
      FlutterSingBoxWindows.shouldDeployBeforeRestart(
        supportsProgramData: true,
        deploymentCurrent: false,
      ),
      isTrue,
    );
    expect(
      FlutterSingBoxWindows.shouldDeployBeforeRestart(
        supportsProgramData: true,
        deploymentCurrent: true,
      ),
      isFalse,
    );
    expect(
      FlutterSingBoxWindows.shouldDeployBeforeRestart(
        supportsProgramData: false,
        deploymentCurrent: false,
      ),
      isFalse,
    );
  });

  group('FlutterSingBoxWindows.urlTest', () {
    setUp(CsSettingsStorage.mockInit);

    test('和 Android 一样发出整组测速就返回，不等内核测完', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      CsSettingsStorage().setClashApiPort(server.port);
      var received = false;
      server.listen((request) async {
        // 只认整组测速请求；别的请求（例如其它测试残留的 GET /configs 重试）不算数
        if (request.method != 'GET' || request.uri.path != '/group/auto/delay') {
          request.response.statusCode = HttpStatus.notFound;
          await request.response.close();
          return;
        }
        received = true;
        // 内核测完整组才回答，可能要几分钟
        await Future<void>.delayed(const Duration(seconds: 6));
        request.response.write('{}');
        await request.response.close();
      });

      await FlutterSingBoxWindows().urlTest(groupTag: 'auto').timeout(const Duration(seconds: 2));
      await until(() => received);
    });

    test('测速请求失败（例如测速途中断开连接）不报给调用方', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      CsSettingsStorage().setClashApiPort(server.port);
      var answered = false;
      server.listen((request) async {
        // 只认整组测速请求；别的请求（例如其它测试残留的 GET /configs 重试）不算数
        if (request.method != 'GET' || request.uri.path != '/group/auto/delay') {
          request.response.statusCode = HttpStatus.notFound;
          await request.response.close();
          return;
        }
        request.response.statusCode = HttpStatus.serviceUnavailable;
        await request.response.close();
        answered = true;
      });

      await FlutterSingBoxWindows().urlTest(groupTag: 'auto');
      await until(() => answered);
      // 失败的请求在后台结束：没有接住的话，测试会以未处理的异常失败
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
  });
}
