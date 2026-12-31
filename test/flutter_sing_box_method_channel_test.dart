import 'dart:io' as io;

import 'package:flutter/services.dart';
import 'package:flutter_sing_box/flutter_sing_box.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// EventChannel 模拟辅助：响应 listen/cancel，并提供向客户端推送事件的能力。
class _FakeEventChannelHost {
  _FakeEventChannelHost(String channelName) : _channelName = channelName;

  final String _channelName;
  static const StandardMethodCodec _codec = StandardMethodCodec();

  void register() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMessageHandler(
      _channelName,
      (ByteData? message) async {
        // 校验消息可解码（listen/cancel 的 MethodCall），统一以 success envelope 回复
        _codec.decodeMethodCall(message);
        return _codec.encodeSuccessEnvelope(null);
      },
    );
  }

  void unregister() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMessageHandler(
      _channelName,
      null,
    );
  }

  /// 模拟原生侧 success 事件。
  Future<void> emitSuccess(Object? event) async {
    await _deliver(_codec.encodeSuccessEnvelope(event));
  }

  /// 模拟原生侧 error 事件（对应原生侧 EventSink.error(code, message, null)）。
  Future<void> emitError(String code, String? message) async {
    await _deliver(_codec.encodeErrorEnvelope(code: code, message: message));
  }

  Future<void> _deliver(ByteData? envelope) async {
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.handlePlatformMessage(
      _channelName,
      envelope,
      (ByteData? data) {},
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late final _FakeEventChannelHost proxyStateHost;
  setUpAll(() {
    proxyStateHost = _FakeEventChannelHost('proxy_state_event')..register();
  });

  tearDownAll(() {
    proxyStateHost.unregister();
  });

  setUp(() {
    CoreStorage.mockInit();
    CsSettingsStorage.mockInit();
  });

  group('proxyStateStream', () {
    test('未收到原生事件时 first 立即返回初始 stopped 状态', () async {
      final platform = MethodChannelFlutterSingBox(isApple: false);
      expect(await platform.proxyStateStream.first, ProxyState.stopped);
    });

    test('success 事件按状态名解析，且二次订阅立即重放最近状态', () async {
      final platform = MethodChannelFlutterSingBox(isApple: false);
      final events = <ProxyState>[];
      final sub = platform.proxyStateStream.listen(events.add);
      await Future<void>.delayed(Duration.zero);

      await proxyStateHost.emitSuccess('Started');
      await Future<void>.delayed(Duration.zero);

      // 模拟 ExitProxyService 在已有活跃订阅后调用 proxyStateStream.first
      expect(await platform.proxyStateStream.first, ProxyState.started);

      await sub.cancel();
      expect(events, [ProxyState.stopped, ProxyState.started]);
    });

    test('error 事件的 message 透传为 stopped 的 errMessage', () async {
      final platform = MethodChannelFlutterSingBox(isApple: false);
      final events = <ProxyState>[];
      final sub = platform.proxyStateStream.listen(events.add);
      await Future<void>.delayed(Duration.zero);

      await proxyStateHost.emitError('Stopped', '启动失败');
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();

      expect(events, [ProxyState.stopped, const ProxyStopped(errMessage: '启动失败')]);
    });

    test('状态、模式、分组一起送来时，按送来的次序收到', () async {
      final modeHost = _FakeEventChannelHost('clash_mode_event')..register();
      final groupHost = _FakeEventChannelHost('group_event')..register();
      addTearDown(modeHost.unregister);
      addTearDown(groupHost.unregister);
      final platform = MethodChannelFlutterSingBox(isApple: false);
      final events = <String>[];
      final subs = [
        platform.proxyStateStream.listen((state) => events.add(state.name)),
        platform.clashModeStream.listen((mode) => events.add(mode.currentMode)),
        platform.groupStream.listen((groups) => events.add('${groups.length} 个分组')),
      ];
      await Future<void>.delayed(Duration.zero);
      events.clear();

      // 服务已经在运行时重开界面：三样在 Dart 监听以前就准备好了，原生连着送来，中间不等 Dart 处理
      await Future.wait([
        proxyStateHost.emitSuccess('Started'),
        modeHost.emitSuccess('{"modes":["Rule","Global"],"currentMode":"Rule"}'),
        groupHost.emitSuccess('[]'),
      ]);
      await Future<void>.delayed(Duration.zero);
      for (final sub in subs) {
        await sub.cancel();
      }

      expect(events, ['Started', 'Rule', '0 个分组']);
    });
  });

  group('init 与 Apple App Group 交接顺序', () {
    const channel = MethodChannel('flutter_sing_box_method');

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      );
    });

    test('Apple 平台先注入 App Group 路径并迁移旧档案，再释放规则集，最后调用原生 init', () async {
      final legacyDir = await io.Directory.systemTemp.createTemp('fsb_legacy_');
      final sharedDir = await io.Directory.systemTemp.createTemp('fsb_app_group_');
      addTearDown(() async {
        await legacyDir.delete(recursive: true);
        await sharedDir.delete(recursive: true);
      });
      final legacyProfiles = io.Directory(p.join(legacyDir.path, 'profiles'))..createSync();
      io.File(p.join(legacyProfiles.path, 'profile_1.json')).writeAsStringSync('{"ok":true}');

      final callLog = <String>[];
      String? storageDirWhenExtracting;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (MethodCall call) async {
          callLog.add(call.method);
          if (call.method == 'getSharedDirectory') return sharedDir.path;
          return null;
        },
      );

      final platform = MethodChannelFlutterSingBox(
        isApple: true,
        legacyDocumentsResolver: () async => legacyDir,
        ruleSetExtractor: () async {
          callLog.add('extractRuleSets');
          storageDirWhenExtracting = (await CoreStorage().getStorageDirectory()).path;
          return true;
        },
      );

      await platform.init();

      expect(callLog, ['getSharedDirectory', 'extractRuleSets', 'init']);
      expect(storageDirWhenExtracting, sharedDir.path);
      expect(io.File(p.join(sharedDir.path, 'profiles', 'profile_1.json')).existsSync(), isTrue);
    });

    test('无签名环境 getSharedDirectory 返回 null 时优雅降级不中断 init', () async {
      final callLog = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (MethodCall call) async {
          callLog.add(call.method);
          if (call.method == 'getSharedDirectory') return null;
          return null;
        },
      );

      final platform = MethodChannelFlutterSingBox(
        isApple: true,
        ruleSetExtractor: () async {
          callLog.add('extractRuleSets');
          return true;
        },
      );

      await platform.init();

      expect(callLog, ['getSharedDirectory', 'extractRuleSets', 'init']);
    });

    test('非 Windows helper 接口返回 false 而非抛 UnimplementedError', () async {
      final platform = MethodChannelFlutterSingBox(isApple: true);
      expect(await platform.hasPendingHelperUpdate(), isFalse);
      expect(await platform.restartService(), isFalse);
    });

    test('Apple 平台在 init / Started 事件 / serviceReload 时同步 effective_ports.json', () async {
      final sharedDir = await io.Directory.systemTemp.createTemp('fsb_ports_');
      addTearDown(() async => sharedDir.delete(recursive: true));

      final portsFile = io.File(p.join(sharedDir.path, 'effective_ports.json'));
      portsFile.writeAsStringSync('{"mixed":7890,"clashApi":9091}');

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (MethodCall call) async {
          if (call.method == 'getSharedDirectory') return sharedDir.path;
          return null;
        },
      );

      final platform = MethodChannelFlutterSingBox(
        isApple: true,
        legacyDocumentsResolver: () async => sharedDir,
        ruleSetExtractor: () async => true,
      );

      await platform.init();
      expect(CsSettingsStorage().effectiveMixedPort, 7890);
      expect(CsSettingsStorage().effectiveClashApiPort, 9091);

      // 模拟 PacketTunnel 启动时端口回退到新值并推送 Started
      portsFile.writeAsStringSync('{"mixed":8891,"clashApi":9092}');
      final events = <ProxyState>[];
      final sub = platform.proxyStateStream.listen(events.add);
      await Future<void>.delayed(Duration.zero);
      await proxyStateHost.emitSuccess('Started');
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();
      expect(CsSettingsStorage().effectiveMixedPort, 8891);
      expect(CsSettingsStorage().effectiveClashApiPort, 9092);

      // 模拟 serviceReload 后扩展更新了端口
      portsFile.writeAsStringSync('{"mixed":8892,"clashApi":9097}');
      await platform.serviceReload();
      expect(CsSettingsStorage().effectiveMixedPort, 8892);
      expect(CsSettingsStorage().effectiveClashApiPort, 9097);
    });
  });

  group('checkConfig', () {
    const channel = MethodChannel('flutter_sing_box_method');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    Future<ConfigCheckResult> check(Object? reply, [void Function(MethodCall)? onCall]) {
      messenger.setMockMethodCallHandler(channel, (call) async {
        onCall?.call(call);
        return reply;
      });
      return MethodChannelFlutterSingBox(
        isApple: false,
      ).checkConfig(Uint8List.fromList([1, 2]), timeout: const Duration(milliseconds: 1500));
    }

    test('安卓能检查，苹果平台不能', () {
      expect(MethodChannelFlutterSingBox(isApple: false).canCheckConfig, isTrue);
      expect(MethodChannelFlutterSingBox(isApple: true).canCheckConfig, isFalse);
    });

    test('把配置和时限交给原生', () async {
      MethodCall? sent;
      await check({'result': 'passed'}, (call) => sent = call);
      expect(sent!.method, 'checkConfig');
      expect(sent!.arguments, {
        'config': [1, 2],
        'timeoutMillis': 1500,
      });
    });

    test('三种结果', () async {
      expect(await check({'result': 'passed'}), isA<ConfigCheckPassed>());
      expect(
        await check({'result': 'refused', 'message': 'initialize outbound[1]: x'}),
        isA<ConfigCheckRefused>().having((r) => r.error, 'error', 'initialize outbound[1]: x'),
      );
      expect(
        await check({'result': 'incomplete', 'message': 'timeout'}),
        isA<ConfigCheckIncomplete>().having((r) => r.reason, 'reason', 'timeout'),
      );
      expect(await check(null), isA<ConfigCheckIncomplete>());
    });
  });
}
