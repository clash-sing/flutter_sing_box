import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_sing_box/flutter_sing_box.dart' hide Inbound, Outbound, RuleSet, SingBox;
import 'package:flutter_sing_box/src/data/models/singbox/gen/index.dart';
import 'package:flutter_test/flutter_test.dart';

/// Clash 分组不逐个写出成员的写法：`include-all`、`use`、空的 `proxies`，以及用
/// YAML 合并键（`<<`）引用公共字段。一个分组这样写不能让整份订阅导入失败。
void main() {
  setUpAll(() {
    // 内置模板经 rootBundle 加载；按 asset key 读仓库内真实文件
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMessageHandler(
      'flutter/assets',
      (ByteData? message) async {
        final key = utf8.decode(message!.buffer.asUint8List());
        final file = File(key.replaceFirst(RegExp(r'^packages/[^/]+/'), ''));
        if (!file.existsSync()) return null;
        return ByteData.view(Uint8List.fromList(file.readAsBytesSync()).buffer);
      },
    );
    SingBoxSchemaValidator.resetCache();
  });

  const nodes = '''
proxies:
  - {name: 香港 02, type: trojan, server: 192.0.2.2, port: 443, password: pw, sni: example.com}
  - {name: 香港 01, type: trojan, server: 192.0.2.1, port: 443, password: pw, sni: example.com}
  - {name: HK 高倍率, type: trojan, server: 192.0.2.3, port: 443, password: pw, sni: example.com}
  - {name: 日本 01, type: trojan, server: 192.0.2.4, port: 443, password: pw, sni: example.com}
''';
  const all = ['HK 高倍率', '日本 01', '香港 01', '香港 02'];

  Future<SingBox> import(String groups) =>
      SingBoxConfigProvider.provide('${nodes}proxy-groups:\n$groups');

  /// 分组标签 → 成员。
  Map<String, List<dynamic>> groupsOf(SingBox singBox) => {
    for (final outbound in singBox.toJson()['outbounds'] as List)
      if (outbound['outbounds'] case final List members) outbound['tag'] as String: members,
  };

  group('include-all', () {
    test('成员是订阅里的全部节点，按名字排序', () async {
      final groups = groupsOf(
        await import('''
  - {name: 节点选择, type: select, include-all: true}
'''),
      );
      expect(groups, {'节点选择': all});
    });

    test('include-all-proxies 相同；写出的成员排在前面，不重复', () async {
      final groups = groupsOf(
        await import('''
  - {name: 节点选择, type: select, proxies: [自动, 香港 02], include-all-proxies: true}
  - {name: 自动, type: url-test, include-all: true}
'''),
      );
      expect(groups['节点选择'], ['自动', '香港 02', 'HK 高倍率', '日本 01', '香港 01']);
      expect(groups['自动'], all);
    });

    test('filter 只留名字匹配的节点，反引号分隔多个，(?i) 不分大小写；不筛写出的成员', () async {
      final groups = groupsOf(
        await import('''
  - {name: 节点选择, type: select, include-all: true}
  - {name: 香港, type: select, proxies: [日本 01], include-all: true, filter: "(?i)hk`香港"}
  - {name: 香港正则, type: select, include-all: true, filter: "^(?=.*((?i)香港|hk)).*\$"}
'''),
      );
      expect(groups['香港'], ['日本 01', 'HK 高倍率', '香港 01', '香港 02']);
      expect(groups['香港正则'], ['HK 高倍率', '香港 01', '香港 02']);
    });

    test('exclude-filter 去掉名字匹配的节点，写出的成员也算', () async {
      final groups = groupsOf(
        await import('''
  - {name: 节点选择, type: select, include-all: true}
  - {name: 低倍率, type: select, proxies: [日本 01], include-all: true, exclude-filter: "高倍率`日本"}
'''),
      );
      expect(groups['低倍率'], ['香港 01', '香港 02']);
    });

    test('没有节点匹配、filter 读不懂：去掉这个组，其余照常导入', () async {
      final groups = groupsOf(
        await import('''
  - {name: 节点选择, type: select, proxies: [韩国, 坏正则, 香港 01, 香港 02]}
  - {name: 韩国, type: select, include-all: true, filter: "韩国"}
  - {name: 坏正则, type: select, include-all: true, filter: "("}
'''),
      );
      expect(groups, {
        '节点选择': ['香港 01', '香港 02'],
      });
    });

    test('include-all: false 不展开', () async {
      final groups = groupsOf(
        await import('''
  - {name: 节点选择, type: select, proxies: [香港 01, 日本 01], include-all: false}
'''),
      );
      expect(groups['节点选择'], ['香港 01', '日本 01']);
    });

    test('写成节点的直连（type: direct）没有对应的出站，不会成为默认选中的成员', () async {
      final singBox = await SingBoxConfigProvider.provide('''
proxies:
  - {name: 0 直连, type: direct}
  - {name: node-a, type: trojan, server: 192.0.2.1, port: 443, password: pw, sni: example.com}
  - {name: node-b, type: trojan, server: 192.0.2.2, port: 443, password: pw, sni: example.com}
proxy-groups:
  - {name: choice, type: select, include-all: true, exclude-type: direct}
''');
      expect(groupsOf(singBox), {
        'choice': ['node-a', 'node-b'],
      });
    });
  });

  group('没有能用的成员', () {
    for (final (name, fields) in [
      ('只写 use', 'use: [示例订阅]'),
      ('proxies 为空', 'proxies: '),
      ('什么都没写', 'url: "https://www.gstatic.com/generate_204"'),
    ]) {
      test('$name：去掉这个组和对它的引用，其余照常导入', () async {
        final groups = groupsOf(
          await import('''
  - {name: 节点选择, type: select, proxies: [外部, 香港 01, 日本 01]}
  - {name: 外部, type: url-test, $fields}
'''),
        );
        expect(groups, {
          '节点选择': ['香港 01', '日本 01'],
        });
      });
    }
  });

  group('YAML 合并键', () {
    test('分组用 << 引用公共字段，自己写的字段优先', () async {
      final singBox = await SingBoxConfigProvider.provide('''
$nodes
common: &common {type: select, include-all: true}
auto: &auto {type: url-test, interval: 600, include-all: true}
proxy-groups:
  - {name: 节点选择, <<: *common}
  - {name: 自动, <<: *auto, interval: 60}
''');
      expect(groupsOf(singBox), {'节点选择': all, '自动': all});
      final auto = (singBox.toJson()['outbounds'] as List).firstWhere((o) => o['tag'] == '自动');
      expect(auto['type'], 'urltest');
      expect(auto['interval'], '1m');
    });

    test('<< 的值是列表时前面的优先', () async {
      final singBox = await SingBoxConfigProvider.provide('''
$nodes
a: &a {type: select, filter: 香港}
b: &b {type: url-test, include-all: true, filter: 日本}
proxy-groups:
  - {name: 节点选择, <<: [*a, *b]}
''');
      expect(groupsOf(singBox), {
        '节点选择': ['香港 01', '香港 02'],
      });
    });

    test('节点用 << 引用公共字段', () async {
      final singBox = await SingBoxConfigProvider.provide('''
common: &common {type: trojan, port: 443, password: pw, sni: example.com}
proxies:
  - {name: node-a, server: 192.0.2.1, <<: *common}
  - {name: node-b, server: 192.0.2.2, <<: *common}
proxy-groups:
  - {name: choice, type: select, proxies: [node-a, node-b]}
''');
      expect(groupsOf(singBox), {
        'choice': ['node-a', 'node-b'],
      });
    });
  });
}
