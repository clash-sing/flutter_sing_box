// 读写真实的 HKCU Internet Settings，只在 Windows 上跑。结果用系统自带的 reg.exe 核对，
// 不经过被测代码；测试前后把这三项还原成测试开始时的样子。
@TestOn('windows')
library;

import 'dart:io';

import 'package:flutter_sing_box/src/storage/cs_settings_storage.dart';
import 'package:flutter_sing_box/src/windows/system_proxy_service.dart';
import 'package:flutter_test/flutter_test.dart';

const _key = r'HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings';
const _names = ['ProxyEnable', 'ProxyServer', 'ProxyOverride'];

/// 用 reg.exe 读一项；不存在为 null。DWORD 读成十进制字符串。
Future<String?> _query(String name) async {
  final r = await Process.run('reg', ['query', _key, '/v', name]);
  if (r.exitCode != 0) return null;
  final line = (r.stdout as String)
      .split(RegExp(r'\r?\n'))
      .firstWhere((l) => l.trim().startsWith(name));
  final parts = line.trim().split(RegExp(r'\s{4,}'));
  final value = parts.length > 2 ? parts[2] : '';
  return parts[1] == 'REG_DWORD' ? int.parse(value.substring(2), radix: 16).toString() : value;
}

Future<Map<String, String?>> _snapshot() async => {for (final n in _names) n: await _query(n)};

Future<void> _set(Map<String, String?> values) async {
  for (final MapEntry(:key, :value) in values.entries) {
    final args = value == null
        ? ['delete', _key, '/v', key, '/f']
        : [
            'add',
            _key,
            '/v',
            key,
            '/t',
            key == 'ProxyEnable' ? 'REG_DWORD' : 'REG_SZ',
            '/d',
            value,
            '/f',
          ];
    await Process.run('reg', args);
  }
}

void main() {
  late Map<String, String?> before;

  setUpAll(() async => before = await _snapshot());
  tearDownAll(() async => _set(before));
  setUp(CsSettingsStorage.mockInit);

  test('用户原来设了手动代理：连接时换成本机端口，断开后三项原样恢复', () async {
    final user = {
      'ProxyEnable': '1',
      'ProxyServer': '127.0.0.1:3128',
      'ProxyOverride': '*.example.com;<local>',
    };
    await _set(user);

    await SystemProxyService().enable();
    expect(await _snapshot(), {
      'ProxyEnable': '1',
      'ProxyServer': '127.0.0.1:8890',
      'ProxyOverride': '<local>',
    });

    await SystemProxyService().disable();
    expect(await _snapshot(), user);
  });

  test('原来开着代理、没有例外项：两次连接断开后代理仍开着，仍然没有例外项', () async {
    await _set({'ProxyEnable': '1', 'ProxyServer': '127.0.0.1:3128', 'ProxyOverride': null});

    for (var i = 0; i < 2; i++) {
      await SystemProxyService().enable();
      await SystemProxyService().disable();
      expect(await _snapshot(), {
        'ProxyEnable': '1',
        'ProxyServer': '127.0.0.1:3128',
        'ProxyOverride': null,
      });
    }
  });

  // 删掉这几项再通知系统时，WinINet 会按它保存的连接配置把三项连同 ProxyEnable=1 写回，
  // 所以断开时不删值：原来没有的项写成 0 或空字符串。写入的空字符串，系统收到通知后会自己删掉，
  // 结果和原来一样没有这一项。
  test('原来没有这三项：断开后代理是关的，地址和例外也没有了', () async {
    await _set({for (final n in _names) n: null});

    await SystemProxyService().enable();
    await SystemProxyService().disable();
    expect(await _snapshot(), {'ProxyEnable': '0', 'ProxyServer': null, 'ProxyOverride': null});
  });
}
