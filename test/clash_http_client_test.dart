import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_sing_box/flutter_sing_box.dart';
import 'package:flutter_sing_box/src/windows/clash_http_client.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_utils.dart';

/// 用本地 HttpServer + WebSocketTransformer 模拟 Clash API 的 /logs 端点，
/// 验证 ClashHttpClient.subscribeLogs 的真实行为（真实网络、无 mock）。
void main() {
  setUp(CsSettingsStorage.mockInit);

  group('ClashHttpClient.subscribeLogs', () {
    test('连接设置端口的 /logs 并将 info 消息解析为 ClientLog', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      CsSettingsStorage().setClashApiPort(server.port);

      final connected = Completer<WebSocket>();
      late Uri requestUri;
      server.listen((request) async {
        requestUri = request.uri;
        connected.complete(await WebSocketTransformer.upgrade(request));
      });

      final firstLog = Completer<List<ClientLog>>();
      final subscription = ClashHttpClient().subscribeLogs().listen(firstLog.complete);

      final serverSocket = await connected.future;
      addTearDown(serverSocket.close);
      serverSocket.add(jsonEncode({'type': 'info', 'payload': 'hello sing-box'}));

      final logs = await firstLog.future.timeout(const Duration(seconds: 5));
      expect(requestUri.path, '/logs');
      expect(logs, hasLength(1));
      expect(logs.first.level, 4);
      expect(logs.first.message, 'hello sing-box');
      await subscription.cancel();
    });

    test('将 Clash 日志 type 映射为 ClientLog.level 数字', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      CsSettingsStorage().setClashApiPort(server.port);

      final connected = Completer<WebSocket>();
      server.listen((request) async {
        connected.complete(await WebSocketTransformer.upgrade(request));
      });

      final levels = <int>[];
      final messages = <String>[];
      final subscription = ClashHttpClient().subscribeLogs().listen((logs) {
        levels.add(logs.single.level);
        messages.add(logs.single.message);
      });

      final serverSocket = await connected.future;
      addTearDown(serverSocket.close);
      serverSocket.add(jsonEncode({'type': 'debug', 'payload': 'm1'}));
      serverSocket.add(jsonEncode({'type': 'warning', 'payload': 'm2'}));
      serverSocket.add(jsonEncode({'type': 'warn', 'payload': 'm2b'}));
      serverSocket.add(jsonEncode({'type': 'error', 'payload': 'm3'}));
      serverSocket.add(jsonEncode({'type': 'whatever', 'payload': 'm4'}));

      await until(() => levels.length >= 5);
      expect(levels, [5, 3, 3, 2, 4]);
      expect(messages, ['m1', 'm2', 'm2b', 'm3', 'm4']);
      await subscription.cancel();
    });

    test('取消订阅后断开底层 WebSocket 连接', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      CsSettingsStorage().setClashApiPort(server.port);

      final connected = Completer<WebSocket>();
      server.listen((request) async {
        connected.complete(await WebSocketTransformer.upgrade(request));
      });

      final firstLog = Completer<List<ClientLog>>();
      final subscription = ClashHttpClient().subscribeLogs().listen(firstLog.complete);

      final serverSocket = await connected.future;
      // 服务端必须消费事件流，否则 dart:io 不会处理关闭帧、done 永不完成。
      serverSocket.listen((_) {});
      serverSocket.add(jsonEncode({'type': 'info', 'payload': 'bye'}));
      await firstLog.future.timeout(const Duration(seconds: 5));

      // cancel 本身必须在短时间内完成，且服务端要感知到客户端断开。
      await subscription.cancel().timeout(const Duration(seconds: 2));
      await serverSocket.done.timeout(const Duration(seconds: 5));
    });
  });

  group('ClashHttpClient.subscribeTraffic', () {
    test('连接设置端口的 /traffic 并将 up/down 帧解析为 ClientStatus 且累计总量', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      CsSettingsStorage().setClashApiPort(server.port);

      final connected = Completer<WebSocket>();
      late Uri requestUri;
      server.listen((request) async {
        requestUri = request.uri;
        connected.complete(await WebSocketTransformer.upgrade(request));
      });

      final received = <ClientStatus>[];
      final subscription = ClashHttpClient().subscribeTraffic().listen(received.add);

      final serverSocket = await connected.future;
      addTearDown(serverSocket.close);
      serverSocket.add(jsonEncode({'up': 120, 'down': 450}));
      serverSocket.add(jsonEncode({'up': 80, 'down': 550}));

      await until(() => received.length >= 2);
      expect(requestUri.path, '/traffic');
      expect(received[0].trafficAvailable, isTrue);
      expect(received[0].uplink, 120);
      expect(received[0].downlink, 450);
      expect(received[0].uplinkTotal, 120);
      expect(received[0].downlinkTotal, 450);
      expect(received[1].uplink, 80);
      expect(received[1].downlink, 550);
      expect(received[1].uplinkTotal, 200);
      expect(received[1].downlinkTotal, 1000);
      expect(identical(received[0], received[1]), isFalse);
      await subscription.cancel();
    });

    test('取消订阅后断开底层 /traffic WebSocket 连接', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      CsSettingsStorage().setClashApiPort(server.port);

      final connected = Completer<WebSocket>();
      server.listen((request) async {
        connected.complete(await WebSocketTransformer.upgrade(request));
      });

      final firstStatus = Completer<ClientStatus>();
      final subscription = ClashHttpClient().subscribeTraffic().listen(firstStatus.complete);

      final serverSocket = await connected.future;
      serverSocket.listen((_) {});
      serverSocket.add(jsonEncode({'up': 10, 'down': 20}));
      await firstStatus.future.timeout(const Duration(seconds: 5));

      await subscription.cancel().timeout(const Duration(seconds: 2));
      await serverSocket.done.timeout(const Duration(seconds: 5));
    });
  });

  group('ClashHttpClient HTTP 端口', () {
    test('首选端口不可达时 getClashMode 回退到 effective 端口', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        expect(request.uri.path, '/configs');
        request.response
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode({
              'port': 0,
              'socks-port': 0,
              'redir-port': 0,
              'tproxy-port': 0,
              'mixed-port': 8890,
              'allow-lan': false,
              'bind-address': '127.0.0.1',
              'mode': 'rule',
              'mode-list': ['rule', 'global', 'direct'],
              'log-level': 'info',
              'ipv6': false,
            }),
          );
        await request.response.close();
      });

      // 首选端口 1 不可达；effective 指向真实假服务器端口。
      CsSettingsStorage().setClashApiPort(1);
      CsSettingsStorage().effectiveClashApiPort = server.port;

      final mode = await ClashHttpClient().getClashMode();
      expect(mode.currentMode, isNotNull);
      expect(mode.currentMode, 'rule');
    });
  });
}
