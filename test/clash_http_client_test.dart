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

  // 内核（Clash API）按路径段取分组名，用 url.PathUnescape 解码：不把 + 还原成空格；
  // 路径里没编码的 #、?、/ 会截断地址或多出一段。分组名不含 % 时，Dart 的 Uri.pathSegments
  // 解码结果与内核相同。
  group('ClashHttpClient 分组接口', () {
    Future<HttpServer> startServer(
      void Function(HttpRequest request) onRequest, {
      Duration delay = Duration.zero,
    }) async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      CsSettingsStorage().setClashApiPort(server.port);
      server.listen((request) async {
        onRequest(request);
        await request.drain<void>();
        await Future<void>.delayed(delay);
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write('{}');
        await request.response.close();
      });
      return server;
    }

    test('选节点：分组名里的空格、#、?、/ 原样到达内核', () async {
      const groupTag = '🚀 节点选择 #1?/a';
      late List<String> segments;
      await startServer((request) => segments = request.uri.pathSegments);

      await ClashHttpClient().setOutbound(groupTag: groupTag, outboundTag: 'node-a');

      expect(segments, ['proxies', groupTag]);
    });

    test('整组测速：分组名里的空格不变成 +，原样到达内核', () async {
      const groupTag = '🚀 节点选择';
      late List<String> segments;
      await startServer((request) => segments = request.uri.pathSegments);

      await ClashHttpClient().testGroup(groupTag);

      expect(segments, ['group', groupTag, 'delay']);
    });

    test('整组测速：内核测得久也等到结果，不在 5 秒时报错', () async {
      late Map<String, String> query;
      await startServer(
        (request) => query = request.uri.queryParameters,
        delay: const Duration(seconds: 6),
      );

      await ClashHttpClient().testGroup('auto');

      // 内核每批同时测 10 个节点、每个最多 15 秒，到总时限还没测到的节点拿不到这次的结果。
      // 总时限至少要够 400 个节点测完（40 批 × 15 秒）。
      expect(int.parse(query['timeout']!), greaterThanOrEqualTo(40 * 15000));
    }, timeout: const Timeout(Duration(seconds: 30)));
  });
}
