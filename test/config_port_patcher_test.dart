import 'dart:convert';
import 'dart:io';

import 'package:flutter_sing_box/src/windows/config_port_patcher.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// 样例配置：tun + mixed 入站、Clash API、直连出站。
Map<String, Object?> sampleConfig() => <String, Object?>{
  'inbounds': <Object?>[
    <String, Object?>{'type': 'tun', 'tag': 'tun-in'},
    <String, Object?>{
      'type': 'mixed',
      'tag': 'mixed-in',
      'listen': '127.0.0.1',
      'listen_port': 8890,
    },
  ],
  'experimental': <String, Object?>{
    'clash_api': <String, Object?>{'external_controller': '127.0.0.1:9090'},
  },
  'outbounds': <Object?>[
    <String, Object?>{'type': 'direct', 'tag': 'direct'},
  ],
};

void main() {
  late Directory tempDir;
  late String configPath;
  const ConfigPortPatcher patcher = ConfigPortPatcher();

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('config_port_patcher_test');
    configPath = p.join(tempDir.path, 'using_config.json');
  });

  tearDown(() async {
    await tempDir.delete(recursive: true);
  });

  /// 写配置：传入 String 原样写入（用于非法 JSON），否则编码为 JSON。
  Future<void> writeConfig(Object config) async {
    final String content = config is String ? config : jsonEncode(config);
    await File(configPath).writeAsString(content);
  }

  Future<Map<String, dynamic>> readConfigJson() async =>
      jsonDecode(await File(configPath).readAsString()) as Map<String, dynamic>;

  group('ConfigPortPatcher.read', () {
    test('解析第一个 mixed 的 listen_port 与 Clash API 端口', () async {
      await writeConfig(sampleConfig());

      final ConfigPorts? ports = await patcher.read(configPath);

      expect(ports, isNotNull);
      expect(ports!.mixed, 8890);
      expect(ports.clashApi, 9090);
    });

    test('两个 mixed inbound 时取第一个 mixed 的端口', () async {
      await writeConfig(<String, Object?>{
        'inbounds': <Object?>[
          <String, Object?>{'type': 'tun'},
          <String, Object?>{'type': 'mixed', 'listen_port': 8890},
          <String, Object?>{'type': 'mixed', 'listen_port': 8891},
        ],
      });

      final ConfigPorts? ports = await patcher.read(configPath);

      expect(ports?.mixed, 8890);
    });
  });

  group('ConfigPortPatcher.patch', () {
    test('改写 mixed 与 Clash API 端口，回读为新值', () async {
      await writeConfig(sampleConfig());

      final bool patched = await patcher.patch(
        configPath,
        mixed: 8899,
        clashApi: 9091,
      );
      expect(patched, isTrue);

      final ConfigPorts? ports = await patcher.read(configPath);
      expect(ports?.mixed, 8899);
      expect(ports?.clashApi, 9091);
    });

    test('保留 outbounds、tun inbound 等其它字段', () async {
      await writeConfig(sampleConfig());

      await patcher.patch(configPath, mixed: 8899, clashApi: 9091);

      final Map<String, dynamic> json = await readConfigJson();
      expect(json['outbounds'], sampleConfig()['outbounds']);
      final List<dynamic> inbounds = json['inbounds'] as List<dynamic>;
      expect(inbounds[0], <String, dynamic>{'type': 'tun', 'tag': 'tun-in'});
      expect(inbounds[1], <String, dynamic>{
        'type': 'mixed',
        'tag': 'mixed-in',
        'listen': '127.0.0.1',
        'listen_port': 8899,
      });
    });

    test('无 mixed inbound：read.mixed 为 null，patch 不新增 inbound', () async {
      await writeConfig(<String, Object?>{
        'inbounds': <Object?>[
          <String, Object?>{'type': 'tun', 'tag': 'tun-in'},
        ],
      });
      expect((await patcher.read(configPath))?.mixed, isNull);

      final bool patched = await patcher.patch(
        configPath,
        mixed: 8899,
        clashApi: null,
      );

      expect(patched, isTrue);
      final Map<String, dynamic> json = await readConfigJson();
      expect(json['inbounds'], <dynamic>[
        <String, dynamic>{'type': 'tun', 'tag': 'tun-in'},
      ]);
    });

    test('无 clash_api：read.clashApi 为 null，patch 不新增该结构', () async {
      await writeConfig(<String, Object?>{
        'inbounds': <Object?>[
          <String, Object?>{'type': 'mixed', 'listen_port': 8890},
        ],
        'experimental': <String, Object?>{
          'log': <String, Object?>{'level': 'info'},
        },
      });
      expect((await patcher.read(configPath))?.clashApi, isNull);

      final bool patched = await patcher.patch(
        configPath,
        mixed: null,
        clashApi: 9091,
      );

      expect(patched, isTrue);
      final Map<String, dynamic> json = await readConfigJson();
      expect(json['experimental'], <String, dynamic>{
        'log': <String, dynamic>{'level': 'info'},
      });
      // mixed 未传入新值，保持原样
      expect((json['inbounds'] as List<dynamic>).first, <String, dynamic>{
        'type': 'mixed',
        'listen_port': 8890,
      });
    });

    test('两个 mixed inbound：patch 后两者都是新端口', () async {
      await writeConfig(<String, Object?>{
        'inbounds': <Object?>[
          <String, Object?>{'type': 'mixed', 'listen_port': 8890},
          <String, Object?>{'type': 'tun'},
          <String, Object?>{'type': 'mixed', 'listen_port': 8891},
        ],
      });

      await patcher.patch(configPath, mixed: 8899, clashApi: null);

      final Map<String, dynamic> json = await readConfigJson();
      final List<dynamic> inbounds = json['inbounds'] as List<dynamic>;
      expect(inbounds[0]['listen_port'], 8899);
      expect(inbounds[1], <String, dynamic>{'type': 'tun'});
      expect(inbounds[2]['listen_port'], 8899);
    });

    test('external_controller 为 0.0.0.0:9090 时保留 host', () async {
      await writeConfig(<String, Object?>{
        'experimental': <String, Object?>{
          'clash_api': <String, Object?>{'external_controller': '0.0.0.0:9090'},
        },
      });

      await patcher.patch(configPath, mixed: null, clashApi: 9091);

      final Map<String, dynamic> json = await readConfigJson();
      final Map<String, dynamic> clashApi =
          (json['experimental'] as Map<String, dynamic>)['clash_api']
              as Map<String, dynamic>;
      expect(clashApi['external_controller'], '0.0.0.0:9091');
    });

    test('external_controller 为 [::1]（无端口后缀）：不误拼端口、保持原样', () async {
      await writeConfig(<String, Object?>{
        'experimental': <String, Object?>{
          'clash_api': <String, Object?>{'external_controller': '[::1]'},
        },
      });

      await patcher.patch(configPath, mixed: null, clashApi: 9091);

      final Map<String, dynamic> json = await readConfigJson();
      final Map<String, dynamic> clashApi =
          (json['experimental'] as Map<String, dynamic>)['clash_api']
              as Map<String, dynamic>;
      // 最后一段不是整数端口：不改写，避免把 `[::1]` 拼成 `[::9091`
      expect(clashApi['external_controller'], '[::1]');
    });

    test('mixed 与 clashApi 都为 null 时端口保持不变', () async {
      await writeConfig(sampleConfig());

      final bool patched = await patcher.patch(
        configPath,
        mixed: null,
        clashApi: null,
      );

      expect(patched, isTrue);
      final ConfigPorts? ports = await patcher.read(configPath);
      expect(ports?.mixed, 8890);
      expect(ports?.clashApi, 9090);
    });
  });

  group('ConfigPortPatcher 错误处理', () {
    test('文件不存在：read 返回 null，patch 返回 false', () async {
      expect(await patcher.read(configPath), isNull);
      expect(
        await patcher.patch(configPath, mixed: 8899, clashApi: 9091),
        isFalse,
      );
    });

    test('非法 JSON：read 返回 null，patch 返回 false', () async {
      await writeConfig('{ "inbounds": [');

      expect(await patcher.read(configPath), isNull);
      expect(
        await patcher.patch(configPath, mixed: 8899, clashApi: 9091),
        isFalse,
      );
    });

    test('JSON 合法但顶层不是对象：read 返回 null，patch 返回 false', () async {
      await writeConfig('[1, 2, 3]');

      expect(await patcher.read(configPath), isNull);
      expect(
        await patcher.patch(configPath, mixed: 8899, clashApi: 9091),
        isFalse,
      );
    });
  });
}
