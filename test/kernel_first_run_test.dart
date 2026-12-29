@TestOn('!windows')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_sing_box/flutter_sing_box.dart';
import 'package:flutter_sing_box/flutter_sing_box_platform_interface.dart';
import 'package:flutter_sing_box/src/constants/windows_constants.dart';
import 'package:flutter_test/flutter_test.dart';

/// Windows 第一次运行一个新的程序文件要好几秒，会用完检查的时限。用脚本顶替 sing-box.exe，走真的初始化和进程。
void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  late Directory dir;
  late FlutterSingBoxWindows plugin;
  late String kernel;
  final config = Uint8List.fromList(utf8.encode('{"import":1}'));

  File log() => File('${dir.path}/log');
  Future<List<String>> lines() async => await log().exists() ? log().readAsLines() : const [];

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('fsb_first_run');
    CoreStorage.mockInit();
    CsSettingsStorage.mockInit();
    CoreStorage().setStorageDirectoryOverride(dir.path);
    plugin = FlutterSingBoxWindows()..storageDirectoryOverride = dir;
    // 初始化只换内容，留着这里给的运行权限
    final exe = File('${dir.path}/${WindowsConstants.singBoxFileName}')..writeAsStringSync('old');
    await Process.run('chmod', ['+x', exe.path]);
    messenger.setMockMessageHandler('flutter/assets', (message) async {
      final key = utf8.decode(Uint8List.sublistView(message!));
      final assets = {
        WindowsConstants.singBoxAsset: '#!/bin/sh\n$kernel\n',
        WindowsConstants.libcronetAsset: 'cronet',
        WindowsConstants.helperAsset: 'helper',
        'packages/flutter_sing_box/assets/configs/singbox_config_template.json': File(
          'assets/configs/singbox_config_template.json',
        ).readAsStringSync(),
      };
      if (key == 'AssetManifest.bin') {
        return const StandardMessageCodec().encodeMessage(<String, Object>{
          for (final name in assets.keys)
            name: <Object>[
              <String, Object>{'asset': name},
            ],
        });
      }
      final content = assets[key];
      return content == null ? null : ByteData.sublistView(utf8.encode(content));
    });
  });

  tearDown(() async {
    messenger.setMockMessageHandler('flutter/assets', null);
    CoreStorage.mockInit();
    CsSettingsStorage.mockInit();
    await dir.delete(recursive: true);
  });

  test('初始化时先在后台运行一次内核，第一次导入就不用再等：不挡住初始化，这时导入也等它结束再检查', () async {
    // 运行到 go 文件出现为止
    kernel =
        'cat >> "${dir.path}/log"; echo >> "${dir.path}/log"; '
        'while [ ! -e "${dir.path}/go" ]; do sleep 0.05; done; echo end >> "${dir.path}/log"';
    await plugin.init();
    expect(await lines(), isNot(contains('end')), reason: '初始化不等内核');

    final ready = plugin.prepareCheck();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(await lines(), isNot(contains('end')));
    File('${dir.path}/go').writeAsStringSync('');
    await ready;
    expect(
      await plugin.checkConfig(config, timeout: const Duration(seconds: 10)),
      isA<ConfigCheckPassed>(),
    );
    final all = await lines();
    expect(all, hasLength(4), reason: '先运行的那一次，和这次检查');
    // 带一个要用 libcronet.dll 的节点：这个库第一次加载也慢
    expect(all[0], contains('"naive"'));
    expect(all.sublist(1), ['end', '{"import":1}', 'end']);
  });

  /// 导入一份有一个坏节点的订阅：第一次检查指出它，去掉以后要再查一次。
  ///
  /// [first] 是先运行的那一次做的事。
  Future<({List<String> skipped, Duration took})> importWithBadNode(String first) async {
    kernel =
        'body=\$(cat); case "\$body" in '
        '*\\"naive\\"*) $first ;; '
        '*node-bad*) echo refused >> "${dir.path}/log"; '
        'echo "FATAL[0000] initialize outbound[3]: TLS required" >&2; exit 1 ;; '
        '*) echo passed >> "${dir.path}/log" ;; esac';
    final previous = FlutterSingBoxPlatform.instance;
    FlutterSingBoxPlatform.instance = plugin;
    addTearDown(() => FlutterSingBoxPlatform.instance = previous);
    KernelCheck.resetForTest();
    await plugin.init();
    final watch = Stopwatch()..start();
    final result = await SingBoxConfigProvider.provideWithSkipped(
      // 密码不同：内核对相同的节点报同样的错，会一起去掉
      '''
proxies:
  - {name: node-a, type: trojan, server: example.com, port: 443, password: a}
  - {name: node-bad, type: trojan, server: example.com, port: 443, password: b}
proxy-groups:
  - {name: proxy, type: select, proxies: [node-a, node-bad]}
''',
      kernelInput: (config) => config,
    );
    return (skipped: [for (final node in result.skipped) node.tag], took: watch.elapsed);
  }

  test('先运行的那一次要 4 秒：等它的时间不占检查的 3 秒，要查两次的订阅也查得完', () async {
    final result = await importWithBadNode('sleep 4; echo first >> "${dir.path}/log"');
    expect(result.skipped, ['node-bad']);
    expect(await lines(), ['first', 'refused', 'passed'], reason: '等它结束才开始检查');
    expect(result.took, lessThan(const Duration(seconds: 7)));
  });

  test('先运行的那一次一直不结束：只等 5 秒，之后照常检查；后面的导入不再等', () async {
    final result = await importWithBadNode('exec sleep 20');
    expect(result.skipped, ['node-bad']);
    expect(result.took, greaterThan(const Duration(milliseconds: 4900)));
    expect(result.took, lessThan(const Duration(seconds: 8)));

    final watch = Stopwatch()..start();
    await plugin.prepareCheck();
    expect(watch.elapsed, lessThan(const Duration(seconds: 1)));
  });

  for (final (name, first) in [
    ('报错', 'echo "FATAL[0000] x" >&2; exit 1'),
    ('被结束', r'kill -9 $$'),
  ]) {
    test('先运行的那一次$name：不等满 5 秒，马上检查', () async {
      final result = await importWithBadNode(first);
      expect(result.skipped, ['node-bad']);
      expect(result.took, lessThan(const Duration(seconds: 3)));
    });
  }

  test('内核启动不了（例如被系统拦下）：不等，没有做完，照常保存', () async {
    kernel = 'exit 0';
    await Process.run('chmod', ['-x', '${dir.path}/${WindowsConstants.singBoxFileName}']);
    await plugin.init();
    final watch = Stopwatch()..start();
    await plugin.prepareCheck();
    expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
  });
}
