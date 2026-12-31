@TestOn('!windows')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_sing_box/flutter_sing_box.dart';
import 'package:flutter_sing_box/src/constants/windows_constants.dart';
import 'package:flutter_sing_box/src/windows/config_check_process.dart';
import 'package:flutter_test/flutter_test.dart';

/// 用脚本顶替 sing-box.exe，走真的进程。
void main() {
  late Directory dir;
  late FlutterSingBoxWindows plugin;
  final config = Uint8List.fromList(utf8.encode('{"secret":"p"}'));

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('fsb_check_process');
    plugin = FlutterSingBoxWindows()..storageDirectoryOverride = dir;
  });
  tearDown(() => dir.delete(recursive: true));

  Future<void> kernel(String script) async {
    final file = File('${dir.path}/${WindowsConstants.singBoxFileName}');
    await file.writeAsString('#!/bin/sh\n$script\n');
    await Process.run('chmod', ['+x', file.path]);
    await File('${dir.path}/${WindowsConstants.libcronetFileName}').writeAsString('cronet');
    plugin.setBundledDigestsForTest({
      WindowsConstants.singBoxFileName: '${sha256.convert(await file.readAsBytes())}',
      WindowsConstants.libcronetFileName: '${sha256.convert(utf8.encode('cronet'))}',
    });
  }

  Future<ConfigCheckResult> check({Duration timeout = const Duration(seconds: 10)}) =>
      plugin.checkConfig(config, timeout: timeout);

  test('这个平台能检查', () => expect(plugin.canCheckConfig, isTrue));

  test('退出码 0：通过。配置从标准输入传，不出现在参数里', () async {
    await kernel('echo "\$@" > "${dir.path}/args"; cat > "${dir.path}/stdin"');
    expect(await check(), isA<ConfigCheckPassed>());
    expect(await File('${dir.path}/args').readAsString(), 'check -c stdin --disable-color\n');
    expect(await File('${dir.path}/stdin').readAsString(), '{"secret":"p"}');
  });

  test('退出码 1、有 FATAL 行：拒收。前面的提醒不算', () async {
    await kernel(r'''
cat > /dev/null
echo "WARN[0000] legacy option is deprecated" >&2
echo "FATAL[0000] initialize outbound[1]: TLS required" >&2
exit 1''');
    expect(
      await check(),
      isA<ConfigCheckRefused>().having(
        (r) => r.error,
        'error',
        'FATAL[0000] initialize outbound[1]: TLS required',
      ),
    );
  });

  for (final (name, script) in [
    ('内核崩溃（退出码 2）', 'cat > /dev/null; echo "FATAL[0000] x" >&2; exit 2'),
    ('退出码 1 但没有 FATAL 行', 'cat > /dev/null; echo "cannot start" >&2; exit 1'),
    ('什么都没读就退出', 'exit 3'),
    ('被结束', r'kill -9 $$'),
  ]) {
    test('$name：没有做完', () async {
      await kernel(script);
      expect(await check(), isA<ConfigCheckIncomplete>());
    });
  }

  test('错误输出很长：不会卡住，仍认得出拒收', () async {
    await kernel(r'''
cat > /dev/null
echo "FATAL[0000] decode config at stdin: outbounds[0]: x" >&2
head -c 3000000 /dev/zero | tr '\0' 'a' >&2
exit 1''');
    final result = await check();
    expect(result, isA<ConfigCheckRefused>());
    expect((result as ConfigCheckRefused).error.length, lessThan(100));
  });

  test('配置很大而内核不读：到时限返回，不留下进程', () async {
    await kernel('echo \$\$ > "${dir.path}/pid"; exec sleep 30');
    final watch = Stopwatch()..start();
    final result = await plugin.checkConfig(
      Uint8List(4 << 20),
      timeout: const Duration(seconds: 2),
    );
    expect(result, isA<ConfigCheckIncomplete>());
    expect(watch.elapsed, lessThan(const Duration(seconds: 15)));
    final pid = (await File('${dir.path}/pid').readAsString()).trim();
    expect((await Process.run('ps', ['-p', pid])).exitCode, isNot(0));
  });

  test('时限已经用完：不启动进程，没有做完', () async {
    for (final timeout in const [Duration.zero, Duration(milliseconds: -1)]) {
      expect(
        await runConfigCheck('${dir.path}/missing', config, timeout: timeout),
        isA<ConfigCheckIncomplete>().having((r) => r.reason, 'reason', 'timeout'),
      );
    }
  });

  test('内核要加载的 libcronet.dll 不在或被换过：不运行，不算 naive 节点的错', () async {
    await kernel(
      'touch "${dir.path}/ran"; echo "FATAL[0000] initialize outbound[1]: cronet: x" >&2; exit 1',
    );
    final library = File('${dir.path}/${WindowsConstants.libcronetFileName}');
    await library.writeAsString('changed');
    expect(await check(), isA<ConfigCheckIncomplete>());
    await library.delete();
    expect(await check(), isA<ConfigCheckIncomplete>());
    expect(File('${dir.path}/ran').existsSync(), isFalse);
  });

  test('内核文件被换过、不在、插件没有初始化：不运行，没有做完', () async {
    await kernel('touch "${dir.path}/ran"');
    final file = File('${dir.path}/${WindowsConstants.singBoxFileName}');
    await file.writeAsString('#!/bin/sh\ntouch "${dir.path}/ran"\nexit 0\n');
    expect(await check(), isA<ConfigCheckIncomplete>());
    await file.delete();
    expect(await check(), isA<ConfigCheckIncomplete>());
    plugin.setBundledDigestsForTest({});
    expect(await check(), isA<ConfigCheckIncomplete>());
    expect(File('${dir.path}/ran').existsSync(), isFalse);
  });
}
