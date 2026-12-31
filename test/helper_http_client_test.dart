import 'dart:async';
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

/// 假 helper 加一个假内核：内核在运行，但控制接口要等 [listen] 才打开（例如还在下载规则集）。
class _FakeKernel {
  _FakeKernel(this._helper, this.clashApiPort);

  final HttpServer _helper;
  final int clashApiPort;
  bool running = false;
  ServerSocket? _api;

  /// 启动和重启最多等控制接口这么久才答复；为 null 时马上答复。
  ///
  /// 等的时候自己启动的内核退出了，helper 稍后才发现，那时停掉正在运行的内核再答失败，
  /// 不管那是不是它启动的。
  Duration? answerWithin;
  int _launched = 0;
  final List<String> requests = [];

  /// 正在运行的内核收到停止以后过多久才退出；停止和重启都等它退出，谁先来都一样。
  Duration exitTakes = Duration.zero;
  Future<void>? _exiting;

  static Future<_FakeKernel> start({bool running = false}) async {
    // 先占一个空端口再放开，留给控制接口用
    final probe = await ServerSocket.bind('127.0.0.1', 0);
    final port = probe.port;
    await probe.close();
    final kernel = _FakeKernel(await HttpServer.bind('127.0.0.1', 0), port)..running = running;
    kernel._helper.listen((request) async {
      final path = request.uri.path;
      if (path != '/status') kernel.requests.add(path);
      if (path == '/stop' || path == '/restart') await kernel._stop();
      if (path == '/restart' && kernel.answerWithin == null) {
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
      final body = switch (path) {
        '/status' => kernel.running ? 'running' : 'stopped',
        '/start' || '/restart' => await kernel._launch(),
        _ => 'success',
      };
      request.response.headers.contentType = ContentType.json;
      request.response.write('"$body"');
      await request.response.close();
    });
    return kernel;
  }

  Future<void> _stop() async {
    if (running && exitTakes > Duration.zero) {
      await (_exiting ??= Future<void>.delayed(
        exitTakes,
        exit,
      ).whenComplete(() => _exiting = null));
    } else {
      await exit();
    }
  }

  Future<String> _launch() async {
    final mine = ++_launched;
    running = true;
    final watch = Stopwatch()..start();
    while (answerWithin != null && _api == null && watch.elapsed < answerWithin!) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      if (running && mine == _launched) continue;
      await exit();
      return 'start failed: signal: killed';
    }
    return 'success';
  }

  Future<void> listen() async => _api = await ServerSocket.bind('127.0.0.1', clashApiPort);

  Future<void> exit() async {
    running = false;
    await _api?.close();
    _api = null;
  }

  Future<void> close() async {
    await exit();
    await _helper.close(force: true);
  }

  HelperHttpClient client({bool hasClashApi = true}) => HelperHttpClient.forTest(
    () async => _configOf(_helper.port),
    resolver: _fakeResolver(available: (port) => port == 8890 || port == clashApiPort),
    patcher: _FakeConfigPortPatcher(
      parsed: ConfigPorts(mixed: 8890, clashApi: hasClashApi ? clashApiPort : null),
    ),
    canConnect: HelperHttpClient.canConnect,
  );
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
  Future<bool> patch(String configPath, {required int? mixed, required int? clashApi}) async {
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

    test('bind 错误无法解析失败端口：把本次已 patch 的端口计入已尝试', () async {
      final events = await setUpPlatform();
      final fake = await _FakeHelperServer.start(
        'start failed: listen tcp: bind: Only one usage of each socket address',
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
      final String errMessage = (events.last as ProxyStopped).errMessage!;
      expect(errMessage, contains('端口自动切换失败'));
      // 错误文本没有 `:port: bind:` 时，仍应把已尝试的端口列出来
      expect(errMessage, isNot(contains('已尝试 无')));
      expect(errMessage, contains('8890'));
      expect(errMessage, contains('9090'));
      // 下一轮重选不再回到已 patch 过的端口
      expect(patcher.patches[1].mixed, isNot(8890));
      expect(patcher.patches[1].clashApi, isNot(9090));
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

    test('配置不可读：失败时停止并清空 effective', () async {
      final events = await setUpPlatform();
      // 预置有效端口：验证失败路径确实清空，而非只断言 setUp 清零后的 null
      CsSettingsStorage().effectiveMixedPort = 8891;
      CsSettingsStorage().effectiveClashApiPort = 9091;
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
      expect(CsSettingsStorage().effectiveClashApiPort, isNull);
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

  group('restart 端口选择与重试（D4）', () {
    test('preferred == effective：不探测，patch 用 effective', () async {
      final events = await setUpPlatform();
      final fake = await _FakeHelperServer.start('success');
      addTearDown(() => fake.server.close(force: true));
      // storage 首选为默认值 mixed=8890 / Clash API=9090，与 effective 相同
      CsSettingsStorage().effectiveMixedPort = 8890;
      CsSettingsStorage().effectiveClashApiPort = 9090;
      final probed = <int>[];
      final patcher = _FakeConfigPortPatcher(
        parsed: const ConfigPorts(mixed: 8899, clashApi: 9091),
      );
      final client = HelperHttpClient.forTest(
        () async => _configOf(fake.port),
        resolver: _fakeResolver(probed: probed),
        patcher: patcher,
      );

      await client.restart();
      await Future<void>.delayed(Duration.zero);

      expect(probed, isEmpty);
      expect(patcher.patches, [(mixed: 8890, clashApi: 9090)]);
      expect(fake.requests, ['/restart']);
      expect(CsSettingsStorage().effectiveMixedPort, 8890);
      expect(CsSettingsStorage().effectiveClashApiPort, 9090);
      expect(events, [ProxyState.stopped, ProxyState.starting, ProxyState.started]);
    });

    test('preferred != effective 且 preferred 可用：探测后切到 preferred', () async {
      final events = await setUpPlatform();
      final fake = await _FakeHelperServer.start('success');
      addTearDown(() => fake.server.close(force: true));
      CsSettingsStorage().effectiveMixedPort = 8891;
      CsSettingsStorage().effectiveClashApiPort = 9090;
      final probed = <int>[];
      final patcher = _FakeConfigPortPatcher(
        parsed: const ConfigPorts(mixed: 8891, clashApi: 9090),
      );
      final client = HelperHttpClient.forTest(
        () async => _configOf(fake.port),
        resolver: _fakeResolver(probed: probed),
        patcher: patcher,
      );

      await client.restart();
      await Future<void>.delayed(Duration.zero);

      // 只探测 mixed 首选；Clash API 首选 == effective 不探测
      expect(probed, [8890]);
      expect(patcher.patches, [(mixed: 8890, clashApi: 9090)]);
      expect(CsSettingsStorage().effectiveMixedPort, 8890);
      expect(CsSettingsStorage().effectiveClashApiPort, 9090);
      expect(events, [ProxyState.stopped, ProxyState.starting, ProxyState.started]);
    });

    test('preferred != effective 且 preferred 不可用：沿用 effective', () async {
      final events = await setUpPlatform();
      final fake = await _FakeHelperServer.start('success');
      addTearDown(() => fake.server.close(force: true));
      CsSettingsStorage().effectiveMixedPort = 8891;
      CsSettingsStorage().effectiveClashApiPort = 9090;
      final probed = <int>[];
      final patcher = _FakeConfigPortPatcher(
        parsed: const ConfigPorts(mixed: 8891, clashApi: 9090),
      );
      final client = HelperHttpClient.forTest(
        () async => _configOf(fake.port),
        resolver: _fakeResolver(available: (port) => port != 8890, probed: probed),
        patcher: patcher,
      );

      await client.restart();
      await Future<void>.delayed(Duration.zero);

      expect(probed, [8890]);
      expect(patcher.patches, [(mixed: 8891, clashApi: 9090)]);
      expect(CsSettingsStorage().effectiveMixedPort, 8891);
      expect(CsSettingsStorage().effectiveClashApiPort, 9090);
      expect(events, [ProxyState.stopped, ProxyState.starting, ProxyState.started]);
    });

    test('effective 缺失：用配置端口且不探测', () async {
      final events = await setUpPlatform();
      final fake = await _FakeHelperServer.start('success');
      addTearDown(() => fake.server.close(force: true));
      final probed = <int>[];
      final patcher = _FakeConfigPortPatcher(
        parsed: const ConfigPorts(mixed: 8899, clashApi: 9091),
      );
      final client = HelperHttpClient.forTest(
        () async => _configOf(fake.port),
        resolver: _fakeResolver(probed: probed),
        patcher: patcher,
      );

      await client.restart();
      await Future<void>.delayed(Duration.zero);

      // 服务在跑：配置里的端口即实际端口，不能预检（会被自身进程占用误导）
      expect(probed, isEmpty);
      expect(patcher.patches, [(mixed: 8899, clashApi: 9091)]);
      expect(CsSettingsStorage().effectiveMixedPort, 8899);
      expect(CsSettingsStorage().effectiveClashApiPort, 9091);
      expect(events, [ProxyState.stopped, ProxyState.starting, ProxyState.started]);
    });

    test('重启 bind 错误后换端口重试，无中间 stopped', () async {
      final events = await setUpPlatform();
      final fake = await _FakeHelperServer.sequence(const [
        _FakeResponse(
          'restart failed: :8890: bind: Only one usage of each socket address',
          status: 500,
          plainText: true,
        ),
        _FakeResponse('success'),
      ]);
      addTearDown(() => fake.server.close(force: true));
      CsSettingsStorage().effectiveMixedPort = 8890;
      CsSettingsStorage().effectiveClashApiPort = 9090;
      final patcher = _FakeConfigPortPatcher(
        parsed: const ConfigPorts(mixed: 8890, clashApi: 9090),
      );
      final client = HelperHttpClient.forTest(
        () async => _configOf(fake.port),
        resolver: _fakeResolver(),
        patcher: patcher,
      );

      await client.restart();
      await Future<void>.delayed(Duration.zero);

      expect(fake.requests, ['/restart', '/restart']);
      expect(patcher.patches.length, 2);
      expect(patcher.patches[0], (mixed: 8890, clashApi: 9090));
      expect(patcher.patches[1].mixed, isNot(8890));
      expect(CsSettingsStorage().effectiveMixedPort, patcher.patches[1].mixed);
      expect(CsSettingsStorage().effectiveClashApiPort, patcher.patches[1].clashApi);
      expect(events, [ProxyState.stopped, ProxyState.starting, ProxyState.started]);
    });

    test('restart 三次端口绑定失败：停止并清空 effective，errMessage 含自动切换失败', () async {
      final events = await setUpPlatform();
      CsSettingsStorage().effectiveMixedPort = 8891;
      CsSettingsStorage().effectiveClashApiPort = 9091;
      final fake = await _FakeHelperServer.start(
        'restart failed: :8890: bind: Only one usage of each socket address',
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

      await client.restart();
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

    test('restart 非端口错误：不重试，直接停止并清空 effective', () async {
      final events = await setUpPlatform();
      CsSettingsStorage().effectiveMixedPort = 8891;
      CsSettingsStorage().effectiveClashApiPort = 9091;
      final fake = await _FakeHelperServer.start(
        'restart failed: sing-box exited: FATAL: initialize rule-set: no such file',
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

      await client.restart();
      await Future<void>.delayed(Duration.zero);

      expect(fake.requests, ['/restart']);
      expect(patcher.patches.length, 1);
      expect(events.last, isA<ProxyStopped>());
      expect((events.last as ProxyStopped).errMessage, contains('FATAL: initialize rule-set'));
      expect(CsSettingsStorage().effectiveMixedPort, isNull);
      expect(CsSettingsStorage().effectiveClashApiPort, isNull);
    });

    test('parsed.mixed 缺失：mixed 用首选且不探测', () async {
      final events = await setUpPlatform();
      final fake = await _FakeHelperServer.start('success');
      addTearDown(() => fake.server.close(force: true));
      CsSettingsStorage().effectiveMixedPort = 8891;
      CsSettingsStorage().effectiveClashApiPort = 9090;
      final probed = <int>[];
      // 配置无 mixed inbound：无法 patch，直接用首选（不探测、不沿用 effective）
      final patcher = _FakeConfigPortPatcher(parsed: const ConfigPorts(clashApi: 9090));
      final client = HelperHttpClient.forTest(
        () async => _configOf(fake.port),
        resolver: _fakeResolver(probed: probed),
        patcher: patcher,
      );

      await client.restart();
      await Future<void>.delayed(Duration.zero);

      expect(probed, isEmpty);
      expect(patcher.patches, [(mixed: 8890, clashApi: 9090)]);
      expect(CsSettingsStorage().effectiveMixedPort, 8890);
      expect(events, [ProxyState.stopped, ProxyState.starting, ProxyState.started]);
    });

    test('Clash API 与 mixed 相等时换一个候选端口', () async {
      final events = await setUpPlatform();
      final fake = await _FakeHelperServer.start('success');
      addTearDown(() => fake.server.close(force: true));
      // 用户把 Clash API 首选也设为 8890，与 mixed 相同
      CsSettingsStorage().setClashApiPort(8890);
      CsSettingsStorage().effectiveMixedPort = 8890;
      CsSettingsStorage().effectiveClashApiPort = 8890;
      final probed = <int>[];
      final patcher = _FakeConfigPortPatcher(
        parsed: const ConfigPorts(mixed: 8890, clashApi: 8890),
      );
      final client = HelperHttpClient.forTest(
        () async => _configOf(fake.port),
        resolver: _fakeResolver(probed: probed),
        patcher: patcher,
      );

      await client.restart();
      await Future<void>.delayed(Duration.zero);

      // Clash API 在候选里重选（9090），mixed 保留给 mixed
      expect(probed, [9090]);
      expect(patcher.patches, [(mixed: 8890, clashApi: 9090)]);
      expect(CsSettingsStorage().effectiveMixedPort, 8890);
      expect(CsSettingsStorage().effectiveClashApiPort, 9090);
      expect(events, [ProxyState.stopped, ProxyState.starting, ProxyState.started]);
    });

    test('配置不可读：不探测、不 patch，成功时清空 effective 并 started', () async {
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

      await client.restart();
      await Future<void>.delayed(Duration.zero);

      expect(probed, isEmpty);
      expect(patcher.patches, isEmpty);
      expect(fake.requests, ['/restart']);
      // 无法确认实际端口：清空 effective，消费方回退首选
      expect(CsSettingsStorage().effectiveMixedPort, isNull);
      expect(CsSettingsStorage().effectiveClashApiPort, isNull);
      expect(events, [ProxyState.stopped, ProxyState.starting, ProxyState.started]);
    });

    test('配置不可读：失败时停止并清空 effective', () async {
      final events = await setUpPlatform();
      // 预置有效端口：验证失败路径确实清空，而非只断言 setUp 清零后的 null
      CsSettingsStorage().effectiveMixedPort = 8891;
      CsSettingsStorage().effectiveClashApiPort = 9091;
      final fake = await _FakeHelperServer.start(
        'restart failed: sing-box exited',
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

      await client.restart();
      await Future<void>.delayed(Duration.zero);

      expect(fake.requests, ['/restart']);
      expect(events.last, isA<ProxyStopped>());
      expect((events.last as ProxyStopped).errMessage, contains('sing-box exited'));
      expect(CsSettingsStorage().effectiveMixedPort, isNull);
      expect(CsSettingsStorage().effectiveClashApiPort, isNull);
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

  group('status 启动恢复：以 effective 为准', () {
    test('effective 已存在：不读配置、不覆盖，emit started', () async {
      final events = await setUpPlatform();
      final fake = await _FakeHelperServer.start('running');
      addTearDown(() => fake.server.close(force: true));
      CsSettingsStorage().effectiveMixedPort = 8899;
      CsSettingsStorage().effectiveClashApiPort = 9091;
      final patcher = _FakeConfigPortPatcher(
        parsed: const ConfigPorts(mixed: 8890, clashApi: 9090),
      );
      final client = HelperHttpClient.forTest(() async => _configOf(fake.port), patcher: patcher);

      await client.status();
      await Future<void>.delayed(Duration.zero);

      expect(patcher.readPaths, isEmpty);
      expect(CsSettingsStorage().effectiveMixedPort, 8899);
      expect(CsSettingsStorage().effectiveClashApiPort, 9091);
      expect(events, [ProxyState.stopped, ProxyState.started]);
    });

    test('effective 缺失：读配置兜底补齐，emit started', () async {
      final events = await setUpPlatform();
      final fake = await _FakeHelperServer.start('running');
      addTearDown(() => fake.server.close(force: true));
      final patcher = _FakeConfigPortPatcher(
        parsed: const ConfigPorts(mixed: 8890, clashApi: 9090),
      );
      final client = HelperHttpClient.forTest(() async => _configOf(fake.port), patcher: patcher);

      await client.status();
      await Future<void>.delayed(Duration.zero);

      expect(patcher.readPaths, ['config.json']);
      expect(CsSettingsStorage().effectiveMixedPort, 8890);
      expect(CsSettingsStorage().effectiveClashApiPort, 9090);
      expect(events, [ProxyState.stopped, ProxyState.started]);
    });

    test('stopped 分支：不读配置，emit stopped', () async {
      final events = await setUpPlatform();
      final fake = await _FakeHelperServer.start('stopped');
      addTearDown(() => fake.server.close(force: true));
      final patcher = _FakeConfigPortPatcher(
        parsed: const ConfigPorts(mixed: 8890, clashApi: 9090),
      );
      final client = HelperHttpClient.forTest(() async => _configOf(fake.port), patcher: patcher);

      await client.status();
      await Future<void>.delayed(Duration.zero);

      expect(patcher.readPaths, isEmpty);
      expect(CsSettingsStorage().effectiveMixedPort, isNull);
      expect(CsSettingsStorage().effectiveClashApiPort, isNull);
      expect(events, [ProxyState.stopped, ProxyState.stopped]);
    });

    test('部分 effective 缺失：只补缺失项，不覆盖已有项', () async {
      final events = await setUpPlatform();
      final fake = await _FakeHelperServer.start('running');
      addTearDown(() => fake.server.close(force: true));
      CsSettingsStorage().effectiveMixedPort = 8899;
      final patcher = _FakeConfigPortPatcher(
        parsed: const ConfigPorts(mixed: 8890, clashApi: 9090),
      );
      final client = HelperHttpClient.forTest(() async => _configOf(fake.port), patcher: patcher);

      await client.status();
      await Future<void>.delayed(Duration.zero);

      expect(patcher.readPaths, ['config.json']);
      expect(CsSettingsStorage().effectiveMixedPort, 8899);
      expect(CsSettingsStorage().effectiveClashApiPort, 9090);
      expect(events, [ProxyState.stopped, ProxyState.started]);
    });

    test('配置不可读：缺失项保持 null，emit started', () async {
      final events = await setUpPlatform();
      final fake = await _FakeHelperServer.start('running');
      addTearDown(() => fake.server.close(force: true));
      final patcher = _FakeConfigPortPatcher(parsed: null);
      final client = HelperHttpClient.forTest(() async => _configOf(fake.port), patcher: patcher);

      await client.status();
      await Future<void>.delayed(Duration.zero);

      expect(patcher.readPaths, ['config.json']);
      expect(CsSettingsStorage().effectiveMixedPort, isNull);
      expect(CsSettingsStorage().effectiveClashApiPort, isNull);
      expect(events, [ProxyState.stopped, ProxyState.started]);
    });
  });

  group('内核还没有准备好（例如在下载规则集）：不写已连接', () {
    late _FakeKernel kernel;
    late List<ProxyState> events;

    Future<void> prepare({bool running = false}) async {
      events = await setUpPlatform();
      kernel = await _FakeKernel.start(running: running);
      addTearDown(kernel.close);
      CsSettingsStorage().setClashApiPort(kernel.clashApiPort);
    }

    Future<void> wait([int milliseconds = 700]) =>
        Future<void>.delayed(Duration(milliseconds: milliseconds));

    test('控制接口打开以后才写', () async {
      await prepare();
      final started = kernel.client().start();
      await wait();
      expect(events, [ProxyState.stopped, ProxyState.starting]);

      await kernel.listen();
      await started;
      await wait(0);
      expect(events, [ProxyState.stopped, ProxyState.starting, ProxyState.started]);
    });

    test('等的时候内核退出：连接失败，带原因', () async {
      await prepare();
      final started = kernel.client().start();
      await wait(300);
      await kernel.exit();
      await started;
      await wait(0);
      expect(events.sublist(0, 2), [ProxyState.stopped, ProxyState.starting]);
      expect((events.last as ProxyStopped).errMessage, isNotEmpty);
      expect(events, hasLength(3));
    });

    test('等的时候取消：先收到被打断的启动报的错，再停下；之后不再写状态', () async {
      await prepare();
      final client = kernel.client();
      final started = client.start();
      await wait(300);
      await client.stop();
      expect(kernel.running, isFalse);
      await started;
      await kernel.listen();
      await wait();
      expect(events.sublist(0, 3), [ProxyState.stopped, ProxyState.starting, ProxyState.stopping]);
      expect((events[3] as ProxyStopped).errMessage, isNotEmpty);
      expect(events.sublist(4), [ProxyState.stopped]);
    });

    test('等的时候重新加载：前一次的等待作废，不报失败，新内核好了只写一次', () async {
      await prepare();
      final client = kernel.client();
      final started = client.start();
      await wait(300);
      final restarted = client.restart();
      await wait();
      expect(events.whereType<ProxyStopped>(), hasLength(1), reason: '只有最初的那一个');
      await kernel.listen();
      await Future.wait([started, restarted]);
      await wait();
      expect(events.whereType<ProxyStopped>(), hasLength(1));
      expect(events.whereType<ProxyStarted>(), hasLength(1));
      expect(events.last, ProxyState.started);
    });

    // helper 发现前一次的内核没了，会停掉正在运行的那个，所以要等它答复了再重启
    test('启动的请求还没有答复时重新加载：新内核不会被停掉，能连上', () async {
      await prepare();
      kernel.answerWithin = const Duration(milliseconds: 600);
      final client = kernel.client();
      final started = client.start();
      await wait(100);
      final restarted = client.restart();
      await wait(1000);
      expect(kernel.running, isTrue);
      await kernel.listen();
      await Future.wait([started, restarted]);
      await wait(0);
      expect(events.whereType<ProxyStopped>(), hasLength(1), reason: '只有最初的那一个');
      expect(events.last, ProxyState.started);
    });

    test('还没有答复时连着重新加载两次：只重启一次，能连上', () async {
      await prepare();
      kernel.answerWithin = const Duration(milliseconds: 600);
      final client = kernel.client();
      final all = [client.start()];
      await wait(100);
      all.add(client.restart());
      await wait(100);
      all.add(client.restart());
      await wait(1000);
      await kernel.listen();
      await Future.wait(all);
      await wait(0);
      expect(kernel.requests, ['/start', '/restart']);
      expect(events.whereType<ProxyStopped>(), hasLength(1), reason: '只有最初的那一个');
      expect(events.last, ProxyState.started);
    });

    test('还没有答复时重新加载，接着取消：停下，不再启动', () async {
      await prepare();
      kernel.answerWithin = const Duration(milliseconds: 600);
      final client = kernel.client();
      final started = client.start();
      await wait(100);
      final restarted = client.restart();
      await wait(100);
      await client.stop();
      await Future.wait([started, restarted]);
      await wait();
      expect(kernel.running, isFalse);
      expect(kernel.requests, isNot(contains('/restart')));
      // 和只有一次启动时一样：先报一次被打断的错，再停下。App 靠这个错知道取消的那一次完了
      expect(events.whereType<ProxyStopped>().map((e) => e.errMessage != null), [
        false,
        true,
        false,
      ]);
      expect(events.last, ProxyState.stopped);
    });

    test('重启正在等旧内核退出时取消：新内核起来以后也停掉', () async {
      await prepare(running: true);
      kernel
        ..answerWithin = const Duration(milliseconds: 600)
        ..exitTakes = const Duration(milliseconds: 400);
      final client = kernel.client();
      final all = [client.restart()];
      await wait(100);
      all.add(client.restart());
      await wait(100);
      await client.stop();
      await Future.wait(all);
      await wait();
      expect(kernel.running, isFalse);
      expect(events.last, ProxyState.stopped);
    });

    test('重启正在等旧内核退出时取消，报错以后马上再连：能连上，不被前面的停止关掉', () async {
      await prepare(running: true);
      kernel
        ..answerWithin = const Duration(milliseconds: 300)
        ..exitTakes = const Duration(milliseconds: 300);
      final client = kernel.client();
      final all = [client.restart()];
      await wait(50);
      all.add(client.restart());
      await wait(50);
      all.add(client.stop());
      await wait(100);
      all.add(client.start());
      await wait(1500);
      await kernel.listen();
      await Future.wait(all);
      await wait(0);
      expect(kernel.running, isTrue);
      expect(events.last, ProxyState.started);
    });

    test('还没有答复时取消，马上再连：能连上', () async {
      await prepare();
      kernel.answerWithin = const Duration(milliseconds: 600);
      final client = kernel.client();
      final first = client.start();
      await wait(100);
      await client.stop();
      final second = client.start();
      await wait(300);
      await kernel.listen();
      await Future.wait([first, second]);
      await wait(0);
      expect(kernel.running, isTrue);
      expect(events.last, ProxyState.started);
    });

    test('App 重新打开时内核还在等：写连接中，不拖住启动，好了再写已连接', () async {
      await prepare(running: true);
      CsSettingsStorage().effectiveClashApiPort = kernel.clashApiPort;
      await kernel.client().status().timeout(const Duration(seconds: 2));
      await wait();
      expect(events, [ProxyState.stopped, ProxyState.starting]);
      await kernel.listen();
      await wait();
      expect(events, [ProxyState.stopped, ProxyState.starting, ProxyState.started]);
    });

    test('配置里没有控制接口：没有可等的，照旧写已连接', () async {
      await prepare();
      await kernel.client(hasClashApi: false).start();
      await kernel.client(hasClashApi: false).status();
      await wait(0);
      expect(events.last, ProxyState.started);
      expect(events.whereType<ProxyStarting>(), hasLength(1));
    });

    test('start 还在读 helper.json 时取消：不发 /start，先报取消再停下', () async {
      final localEvents = await setUpPlatform();
      final fake = await _FakeHelperServer.start('success');
      addTearDown(() => fake.server.close(force: true));
      final firstRead = Completer<HelperConfig?>();
      var reads = 0;
      final client = HelperHttpClient.forTest(
        () {
          reads++;
          if (reads == 1) return firstRead.future;
          return Future<HelperConfig?>.value(_configOf(fake.port));
        },
        resolver: _fakeResolver(),
        patcher: _FakeConfigPortPatcher(parsed: const ConfigPorts(mixed: 8890, clashApi: 9090)),
      );

      final started = client.start();
      await Future<void>.delayed(Duration.zero);
      final stopped = client.stop();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      firstRead.complete(_configOf(fake.port));
      await Future.wait([started, stopped]);
      await Future<void>.delayed(Duration.zero);

      expect(fake.requests, isNot(contains('/start')));
      expect(localEvents.whereType<ProxyStopped>().map((e) => e.errMessage != null), [
        false,
        true,
        false,
      ]);
      expect(localEvents.last, ProxyState.stopped);
    });

    test('restart 还在读 helper.json 时取消：不发 /restart，先报取消再停下', () async {
      final localEvents = await setUpPlatform();
      final fake = await _FakeHelperServer.start('success');
      addTearDown(() => fake.server.close(force: true));
      final firstRead = Completer<HelperConfig?>();
      var reads = 0;
      final client = HelperHttpClient.forTest(
        () {
          reads++;
          if (reads == 1) return firstRead.future;
          return Future<HelperConfig?>.value(_configOf(fake.port));
        },
        resolver: _fakeResolver(),
        patcher: _FakeConfigPortPatcher(parsed: const ConfigPorts(mixed: 8890, clashApi: 9090)),
      );

      final restarted = client.restart();
      await Future<void>.delayed(Duration.zero);
      final stopped = client.stop();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      firstRead.complete(_configOf(fake.port));
      await Future.wait([restarted, stopped]);
      await Future<void>.delayed(Duration.zero);

      expect(fake.requests, isNot(contains('/restart')));
      expect(localEvents.whereType<ProxyStopped>().map((e) => e.errMessage != null), [
        false,
        true,
        false,
      ]);
      expect(localEvents.last, ProxyState.stopped);
    });
  });
}
