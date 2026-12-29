@TestOn('!windows')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_sing_box/flutter_sing_box.dart';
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

    final check = plugin.checkConfig(config, timeout: const Duration(seconds: 10));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    File('${dir.path}/go').writeAsStringSync('');
    expect(await check, isA<ConfigCheckPassed>());
    final all = await lines();
    expect(all, hasLength(4), reason: '先运行的那一次，和这次检查');
    // 带一个要用 libcronet.dll 的节点：这个库第一次加载也慢
    expect(all[0], contains('"naive"'));
    expect(all.sublist(1), ['end', '{"import":1}', 'end']);
  });

  test('先运行的那一次一直不结束：检查仍按时限返回，没有做完', () async {
    kernel = 'exec sleep 20';
    await plugin.init();
    final watch = Stopwatch()..start();
    final result = await plugin.checkConfig(config, timeout: const Duration(seconds: 1));
    expect(result, isA<ConfigCheckIncomplete>());
    expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
  });

  test('先运行的那一次报错：不影响后面的检查', () async {
    kernel =
        'cat > /dev/null; [ -e "${dir.path}/log" ] && exit 0; '
        'touch "${dir.path}/log"; echo "FATAL[0000] x" >&2; exit 1';
    await plugin.init();
    expect(
      await plugin.checkConfig(config, timeout: const Duration(seconds: 10)),
      isA<ConfigCheckPassed>(),
    );
  });
}
