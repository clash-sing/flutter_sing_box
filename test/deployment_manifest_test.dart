import 'dart:io';

import 'package:flutter_sing_box/src/windows/deployment_manifest.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test('matches 要求所有 bundled 摘要都能在清单中找到且一致', () {
    final m = DeploymentManifest.fromJson({
      'schema': 1,
      'helperVersion': '0.3.0',
      'files': {
        'clash_sing_helper.exe': {'sha256': 'a', 'size': 1},
        'sing-box.exe': {'sha256': 'b', 'size': 2},
        'libcronet.dll': {'sha256': 'c', 'size': 3},
      },
    });
    const all = {
      'clash_sing_helper.exe': 'a',
      'sing-box.exe': 'b',
      'libcronet.dll': 'c',
    };
    expect(m.matches(all), isTrue);
    expect(m.matches({'sing-box.exe': 'X'}), isFalse);
    expect(m.matches({'sing-box.exe': 'b', 'libcronet.dll': 'c'}), isFalse); // 缺 helper
    expect(
      m.matches({
        'clash_sing_helper.exe': 'a',
        'sing-box.exe': 'X',
        'libcronet.dll': 'c',
      }),
      isFalse,
    );
  });

  test('read 对缺失/损坏文件返回 null', () async {
    final dir = await Directory.systemTemp.createTemp('fsb_manifest_');
    addTearDown(() => dir.delete(recursive: true));
    expect(await DeploymentManifest.read(p.join(dir.path, 'missing.json')), isNull);
    final bad = File(p.join(dir.path, 'bad.json'))..writeAsStringSync('{');
    expect(await DeploymentManifest.read(bad.path), isNull);
  });
}
