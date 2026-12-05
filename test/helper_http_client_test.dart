import 'dart:io';

import 'package:flutter_sing_box/flutter_sing_box.dart';
import 'package:flutter_sing_box/flutter_sing_box_platform_interface.dart';
import 'package:flutter_sing_box/src/windows/config_port_patcher.dart';
import 'package:flutter_sing_box/src/windows/helper_http_client.dart';
import 'package:flutter_sing_box/src/windows/port_resolver.dart';
import 'package:flutter_test/flutter_test.dart';

/// 单条假 helper 响应。
class _FakeResponse {
  const _FakeResponse(this.body, {this.status = 200, this.plainText = false});

  /// 响应体：JSON 响应为字符串值（外层补引号），text/plain 为原始文本。
  final String body;

  /// HTTP 状态码。
  final int status;

  /// true 时按 text/plain 原样返回错误文本（模拟 helper 的失败响应）。
  final bool plainText;
}

/// 本地假 helper API：记录收到的请求路径，按注入的响应返回。
class _FakeHelperServer {
  _FakeHelperServer(this.server);

  final HttpServer server;
  final List<String> requests = [];

  /// 按请求顺序使用的响应；用尽后重复最后一条。
  final List<_FakeResponse> _responses = [];
  int _cursor = 0;

  static Future<_FakeHelperServer> start(
    String response, {
    int status = 200,
    bool plainText = false,
  }) async {
    return _FakeHelperServer.sequence([
      _FakeResponse(response, status: status, plainText: plainText),
    ]);
  }

  /// 按请求顺序依次返回 [responses]（帮助模拟「先失败后成功」的 TOCTOU 场景）。
  static Future<_FakeHelperServer> sequence(List<_FakeResponse> responses) async {
    final fake = _FakeHelperServer(await HttpServer.bind('127.0.0.1', 0));
    fake._responses.addAll(responses);
    fake.server.listen(fake._handle);
    return fake;
  }

  Future<void> _handle(HttpRequest request) async {
    requests.add(request.uri.path);
    final index = _cursor < _responses.length ? _cursor++ : _responses.length - 1;
    final response = _responses[index];
    request.response.statusCode = response.status;
    if (response.plainText) {
      request.response.headers.contentType = ContentType.text;
      request.response.write(response.body);
    } else {
      // dio 只对 application/json 响应做 JSON 解码（生产 Go 服务端也设了此头）
      request.response.headers.contentType = ContentType.json;
      request.response.write('"${response.body}"');
    }
    await request.response.close();
  }

  int get port => server.port;
}

/// 假配置端口改写器：记录 read/patch 调用与参数，结果可配置。
class _FakeConfigPortPatcher extends ConfigPortPatcher {
  _FakeConfigPortPatcher({required this.parsed, this.patchResult = true});

  /// read 的返回值；null 模拟配置不可读。
  final ConfigPorts? parsed;

  /// patch 的返回值；false 模拟改写失败。
  final bool patchResult;

  /// read 收到的 configPath 序列。
  final List<String> readPaths = [];

  /// patch 收到的端口参数序列。
  final List<({int? mixed, int? clashApi})> patches = [];

  @override
  Future<ConfigPorts?> read(String configPath) async {
    readPaths.add(configPath);
    return parsed;
  }

  @override
  Future<bool> patch(
    String configPath, {
    required int? mixed,
    required int? clashApi,
  }) async {
    patches.add((mixed: mixed, clashApi: clashApi));
    return patchResult;
  }
}

/// 构造 fake 探测的解析器：[available] 为 null 时所有端口视为可用。
PortResolver _fakeResolver({bool Function(int port)? available, List<int>? probed}) {
  return PortResolver(
    probe: (int port) async {
      probed?.add(port);
      return available?.call(port) ?? true;
    },
    // 固定随机端口，避免测试依赖真实 socket 分配
    randomFreePort: () async => 55001,
  );
}

HelperConfig _configOf(int port) => HelperConfig(
      helperServiceName: 'test',
      helperServiceDisplayName: 'test',
      helperServiceDescription: 'test',
      singBoxExecute: 'test.exe',
      singBoxConfig: 'config.json',
      helperPort: port,
    );

void main() {
  setUp(() {
    // emitProxyState 会读 CsSettingsStorage().systemProxyActive，需 mock MMKV
    CsSettingsStorage.mockInit();
  });

  /// 平台实例 + 状态流收集（含初始 stopped 重放），返回收集列表供断言。
  Future<List<ProxyState>> setUpPlatform() async {
    final platform = FlutterSingBoxWindows();
    FlutterSingBoxPlatform.instance = platform;
    final events = <ProxyState>[];
    final sub = platform.proxyStateStream.listen(events.add);
    addTearDown(() async {
      await sub.cancel();
      platform.dispose();
      FlutterSingBoxPlatform.instance = MethodChannelFlutterSingBox();
    });
    await Future<void>.delayed(Duration.zero); // 收初始 stopped 重放
    return events;
  }

  group('start/restart/stop 失败（B 模型：错误唯一出口是状态流）', () {
    test('start 失败：emit 带 errMessage 的 stopped，不抛异常', () async {
      final events = await setUpPlatform();
      await HelperHttpClient.forTest(() async => _configOf(1)).start();
      await Future<void>.delayed(Duration.zero);
      expect(events.length, 3);
      expect(events[0], ProxyState.stopped);
      expect(events[1], ProxyState.starting);
      expect(events[2], isA<ProxyStopped>());
      expect((events[2] as ProxyStopped).errMessage, isNotNull);
    });

    test('restart 失败：emit 带 errMessage 的 stopped，不抛异常', () async {
      final events = await setUpPlatform();
      await HelperHttpClient.forTest(() async => _configOf(1)).restart();
      await Future<void>.delayed(Duration.zero);
      expect(events.length, 3);
      expect(events[0], ProxyState.stopped);
      expect(events[1], ProxyState.starting);
      expect(events[2], isA<ProxyStopped>());
      expect((events[2] as ProxyStopped).errMessage, isNotNull);
    });

    test('stop 失败：emit 带 errMessage 的 stopped，不抛异常', () async {
      final events = await setUpPlatform();
      await HelperHttpClient.forTest(() async => _configOf(1)).stop();
      await Future<void>.delayed(Duration.zero);
      expect(events.length, 3);
      expect(events[0], ProxyState.stopped);
      expect(events[1], ProxyState.stopping);
      expect(events[2], isA<ProxyStopped>());
      expect((events[2] as ProxyStopped).errMessage, isNotNull);
    });

    test('start 失败（400 带原因）：errMessage 用响应体，不透出 DioException 文本', () async {
      final events = await setUpPlatform();
      final fake = await _FakeHelperServer.start(
        'start failed: sing-box exited: exit status 1; recent output: FATAL: bad config',
        status: 400,
      );
      addTearDown(() => fake.server.close(force: true));

      await HelperHttpClient.forTest(() async => _configOf(fake.port)).start();
      await Future<void>.delayed(Duration.zero);

      final errMessage = (events.last as ProxyStopped).errMessage!;
      expect(errMessage, contains('FATAL: bad config'));
      expect(errMessage, isNot(contains('DioException')));
    });
  });

  group('start 端口回退与重试', () {
    test('start 成功：按解析端口改写配置并持久化 effective', () async {
      final events = await setUpPlatform();
      final fake = await _FakeHelperServer.start('success');
      addTearDown(() => fake.server.close(force: true));
      final patcher = _FakeConfigPortPatcher(
        parsed: const ConfigPorts(mixed: 8899, clashApi: 9091),
      );
      final client = HelperHttpClient.forTest(
        () async => _configOf(fake.port),
        resolver: _fakeResolver(available: (port) => port == 8890 || port == 9090),
        patcher: patcher,
      );

      await client.start();
      await Future<void>.delayed(Duration.zero);

      expect(patcher.readPaths, ['config.json']);
      expect(patcher.patches, [(mixed: 8890, clashApi: 9090)]);
      expect(fake.requests, ['/start']);
      expect(CsSettingsStorage().effectiveMixedPort, 8890);
      expect(CsSettingsStorage().effectiveClashApiPort, 9090);
      expect(events, [ProxyState.stopped, ProxyState.starting, ProxyState.started]);
    });

    test('首选端口来自 storage 而非配置文件', () async {
      final events = await setUpPlatform();
      final fake = await _FakeHelperServer.start('success');
      addTearDown(() => fake.server.close(force: true));
      CsSettingsStorage().mixedPort = 8890;
      final probed = <int>[];
      final patcher = _FakeConfigPortPatcher(
        parsed: const ConfigPorts(mixed: 8899, clashApi: 9091),
      );
      final client = HelperHttpClient.forTest(
        () async => _configOf(fake.port),
        resolver: _fakeResolver(probed: probed),
        patcher: patcher,
      );

      await client.start();
      await Future<void>.delayed(Duration.zero);

      expect(probed.first, 8890);
      expect(probed, isNot(contains(8899)));
      expect(patcher.patches.single.mixed, 8890);
      expect(events, [ProxyState.stopped, ProxyState.starting, ProxyState.started]);
    });

    test('TOCTOU：端口绑定失败后换端口重试，无中间 stopped', () async {
      final events = await setUpPlatform();
      final fake = await _FakeHelperServer.sequence(const [
        _FakeResponse(
          'start failed: :8890: bind: Only one usage of each socket address',
          status: 500,
          plainText: true,
        ),
        _FakeResponse('success'),
      ]);
      addTearDown(() => fake.server.close(force: true));
      final patcher = _FakeConfigPortPatcher(
        parsed: const ConfigPorts(mixed: 8890, clashApi: 9090),
      );
      final client = HelperHttpClient.forTest(
        () async => _configOf(fake.port),
        resolver: _fakeResolver(),
        patcher: patcher,
      );

      await client.start();
      await Future<void>.delayed(Duration.zero);

      expect(fake.requests, ['/start', '/start']);
      expect(patcher.patches.length, 2);
      expect(patcher.patches[0], (mixed: 8890, clashApi: 9090));
      expect(patcher.patches[1].mixed, isNot(8890));
      expect(CsSettingsStorage().effectiveMixedPort, patcher.patches[1].mixed);
      expect(CsSettingsStorage().effectiveClashApiPort, patcher.patches[1].clashApi);
      expect(events, [ProxyState.stopped, ProxyState.starting, ProxyState.started]);
    });

    test('三次端口绑定失败：停止并清空 effective，errMessage 含自动切换失败', () async {
      final events = await setUpPlatform();
      CsSettingsStorage().effectiveMixedPort = 8891;
      CsSettingsStorage().effectiveClashApiPort = 9091;
      final fake = await _FakeHelperServer.start(
        'start failed: :8890: bind: Only one usage of each socket address',
        status: 500,
        plainText: true,
      );
      addTearDown(() => fake.server.close(force: true));
      final patcher = _FakeConfigPortPatcher(
        parsed: const ConfigPorts(mixed: 8890, clashApi: 9090),
      );
      final client = HelperHttpClient.forTest(
        () async => _configOf(fake.port),
        resolver: _fakeResolver(),
        patcher: patcher,
      );

      await client.start();
      await Future<void>.delayed(Duration.zero);

      expect(fake.requests.length, 3);
      expect(patcher.patches.length, 3);
      expect(events.length, 3);
      expect(events[1], ProxyState.starting);
      expect(events[2], isA<ProxyStopped>());
      final String errMessage = (events.last as ProxyStopped).errMessage!;
      expect(errMessage, contains('端口自动切换失败'));
      expect(errMessage, contains('Only one usage of each socket address'));
      expect(CsSettingsStorage().effectiveMixedPort, isNull);
      expect(CsSettingsStorage().effectiveClashApiPort, isNull);
    });

    test('非端口错误：不重试，直接停止', () async {
      final events = await setUpPlatform();
      final fake = await _FakeHelperServer.start(
        'start failed: sing-box exited: FATAL: initialize rule-set: no such file',
        status: 500,
        plainText: true,
      );
      addTearDown(() => fake.server.close(force: true));
      final patcher = _FakeConfigPortPatcher(
        parsed: const ConfigPorts(mixed: 8899, clashApi: 9091),
      );
      final client = HelperHttpClient.forTest(
        () async => _configOf(fake.port),
        resolver: _fakeResolver(),
        patcher: patcher,
      );

      await client.start();
      await Future<void>.delayed(Duration.zero);

      expect(fake.requests, ['/start']);
      expect(patcher.patches.length, 1);
      expect(events.last, isA<ProxyStopped>());
      expect((events.last as ProxyStopped).errMessage, contains('FATAL: initialize rule-set'));
      expect(CsSettingsStorage().effectiveMixedPort, isNull);
    });

    test('配置不可读：不探测端口，成功时清空 effective 并 started', () async {
      final events = await setUpPlatform();
      CsSettingsStorage().effectiveMixedPort = 8891;
      CsSettingsStorage().effectiveClashApiPort = 9091;
      final fake = await _FakeHelperServer.start('success');
      addTearDown(() => fake.server.close(force: true));
      final probed = <int>[];
      final patcher = _FakeConfigPortPatcher(parsed: null);
      final client = HelperHttpClient.forTest(
        () async => _configOf(fake.port),
        resolver: _fakeResolver(probed: probed),
        patcher: patcher,
      );

      await client.start();
      await Future<void>.delayed(Duration.zero);

      expect(probed, isEmpty);
      expect(patcher.patches, isEmpty);
      expect(fake.requests, ['/start']);
      expect(CsSettingsStorage().effectiveMixedPort, isNull);
      expect(CsSettingsStorage().effectiveClashApiPort, isNull);
      expect(events, [ProxyState.stopped, ProxyState.starting, ProxyState.started]);
    });

    test('配置不可读：失败时停止', () async {
      final events = await setUpPlatform();
      final fake = await _FakeHelperServer.start(
        'start failed: sing-box exited',
        status: 500,
        plainText: true,
      );
      addTearDown(() => fake.server.close(force: true));
      final patcher = _FakeConfigPortPatcher(parsed: null);
      final client = HelperHttpClient.forTest(
        () async => _configOf(fake.port),
        resolver: _fakeResolver(),
        patcher: patcher,
      );

      await client.start();
      await Future<void>.delayed(Duration.zero);

      expect(fake.requests, ['/start']);
      expect(events.last, isA<ProxyStopped>());
      expect((events.last as ProxyStopped).errMessage, contains('sing-box exited'));
      expect(CsSettingsStorage().effectiveMixedPort, isNull);
    });

    test('patch 失败但配置可读：持久化配置端口并只请求一次', () async {
      final events = await setUpPlatform();
      final fake = await _FakeHelperServer.start('success');
      addTearDown(() => fake.server.close(force: true));
      final patcher = _FakeConfigPortPatcher(
        parsed: const ConfigPorts(mixed: 8899, clashApi: 9091),
        patchResult: false,
      );
      final client = HelperHttpClient.forTest(
        () async => _configOf(fake.port),
        resolver: _fakeResolver(),
        patcher: patcher,
      );

      await client.start();
      await Future<void>.delayed(Duration.zero);

      expect(patcher.patches.length, 1);
      expect(fake.requests, ['/start']);
      expect(CsSettingsStorage().effectiveMixedPort, 8899);
      expect(CsSettingsStorage().effectiveClashApiPort, 9091);
      expect(events, [ProxyState.stopped, ProxyState.starting, ProxyState.started]);
    });

    test('配置无 mixed inbound：mixed 直接用首选且不探测', () async {
      final events = await setUpPlatform();
      final fake = await _FakeHelperServer.start('success');
      addTearDown(() => fake.server.close(force: true));
      CsSettingsStorage().mixedPort = 8891;
      final probed = <int>[];
      final patcher = _FakeConfigPortPatcher(parsed: const ConfigPorts(clashApi: 9091));
      final client = HelperHttpClient.forTest(
        () async => _configOf(fake.port),
        resolver: _fakeResolver(probed: probed),
        patcher: patcher,
      );

      await client.start();
      await Future<void>.delayed(Duration.zero);

      expect(patcher.patches.single.mixed, 8891);
      expect(probed, isNot(contains(8891)));
      expect(probed, contains(9090));
      expect(CsSettingsStorage().effectiveMixedPort, 8891);
      expect(CsSettingsStorage().effectiveClashApiPort, 9090);
      expect(events, [ProxyState.stopped, ProxyState.starting, ProxyState.started]);
    });
  });

  group('端口现读（服务重启换端口，任何跨调用缓存都会作废）', () {
    test('stop：helper.json 端口变化后，请求打到新端口', () async {
      await setUpPlatform();
      final fake1 = await _FakeHelperServer.start('success');
      final fake2 = await _FakeHelperServer.start('success');
      addTearDown(() => fake1.server.close(force: true));
      addTearDown(() => fake2.server.close(force: true));

      // currentPort 模拟 helper.json 当前内容：服务重启后由旧端口换成新端口
      var currentPort = fake1.port;
      final client = HelperHttpClient.forTest(() async => _configOf(currentPort));

      await client.stop();
      currentPort = fake2.port; // 模拟服务崩溃自愈、端口回写
      await client.stop();

      expect(fake1.requests, ['/stop']);
      expect(fake2.requests, ['/stop']);
    });

    test('stop：连接被拒后重读配置重试一次（撞上服务自动重启窗口）', () async {
      final events = await setUpPlatform();
      final live = await _FakeHelperServer.start('success');
      addTearDown(() => live.server.close(force: true));

      var loadCount = 0;
      final client = HelperHttpClient.forTest(() async {
        loadCount++;
        // 第一次读到旧端口（已失效），重试读到服务重启后的新端口
        return loadCount == 1 ? _configOf(1) : _configOf(live.port);
      });

      await client.stop();
      await Future<void>.delayed(Duration.zero);

      expect(loadCount, 2);
      expect(live.requests, ['/stop']);
      expect(events, [ProxyState.stopped, ProxyState.stopping, ProxyState.stopped]);
    });
  });

  test('status：running → emit started', () async {
    final events = await setUpPlatform();
    final fake = await _FakeHelperServer.start('running');
    addTearDown(() => fake.server.close(force: true));
    await HelperHttpClient.forTest(() async => _configOf(fake.port)).status();
    await Future<void>.delayed(Duration.zero);
    expect(events, [ProxyState.stopped, ProxyState.started]);
  });
}
