import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_sing_box/flutter_sing_box.dart'
    hide Inbound, Outbound, RuleSet, SingBox;
import 'package:flutter_sing_box/src/data/models/singbox/gen/index.dart';
import 'package:flutter_test/flutter_test.dart';

/// 订阅只有一个节点、或节点重名时的导入结果。
///
/// sing-box 1.14 接受只有一个成员的 selector / urltest，但会拒收重复的
/// 出站 tag（duplicate outbound/endpoint tag），整份配置起不来。
void main() {
  setUpAll(() {
    // _fixSingBoxConfig 经 rootBundle 加载内置模板；按 asset key 读仓库内真实文件
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler('flutter/assets', (ByteData? message) async {
          final key = utf8.decode(message!.buffer.asUint8List());
          final file = File(key.replaceFirst(RegExp(r'^packages/[^/]+/'), ''));
          if (!file.existsSync()) return null;
          final bytes = utf8.encode(file.readAsStringSync());
          return ByteData.view(Uint8List.fromList(bytes).buffer);
        });
    SingBoxSchemaValidator.resetCache();
  });

  String trojan(String host, String name) =>
      'trojan://pw@$host:443?sni=$host#${Uri.encodeComponent(name)}';

  /// 机场下发的 Base64 订阅：链接按行拼接后整体编码。
  String b64(List<String> links) => base64Encode(utf8.encode(links.join('\n')));

  List<String> tags(SingBox singBox) =>
      singBox.outbounds.map((outbound) => outbound.tag).toList();

  Outbound outbound(SingBox singBox, String tag) =>
      singBox.outbounds.firstWhere((outbound) => outbound.tag == tag);

  List<String> members(SingBox singBox, String tag) =>
      switch (outbound(singBox, tag)) {
        SelectorOutbound(:final outbounds) => outbounds ?? [],
        UrltestOutbound(:final outbounds) => outbounds ?? [],
        _ => fail('$tag 不是分组'),
      };

  String serverOf(SingBox singBox, String tag) =>
      outbound(singBox, tag).toJson()['server'] as String;

  void expectNoSelfReference(SingBox singBox) {
    for (final outbound in singBox.outbounds) {
      final groupMembers = switch (outbound) {
        SelectorOutbound(:final outbounds) => outbounds,
        UrltestOutbound(:final outbounds) => outbounds,
        _ => null,
      };
      expect(
        groupMembers ?? [],
        isNot(contains(outbound.tag)),
        reason: '${outbound.tag} 引用了自己',
      );
    }
  }

  void expectUniqueTags(SingBox singBox) {
    final all = tags(singBox);
    expect(all.toSet().length, all.length, reason: '出站 tag 有重复：$all');
  }

  group('只有一个节点的订阅', () {
    test('Base64：导入成功，节点留在默认分组里，默认出站指向该分组', () async {
      final singBox = await SingBoxConfigProvider.provide(
        b64([trojan('a.example.com', 'node-a')]),
      );

      expect(tags(singBox), contains('node-a'));
      expect(
        members(singBox, FlutterSingBoxConstants.defaultGroup),
        contains('node-a'),
      );
      expect(singBox.route.final_, FlutterSingBoxConstants.defaultGroup);
    });

    test('Clash：只有一个成员的分组保留', () async {
      const yaml = '''
proxies:
  - {name: node-a, type: trojan, server: a.example.com, port: 443, password: pw, sni: a.example.com}
proxy-groups:
  - {name: 节点选择, type: select, proxies: [node-a]}
''';
      final singBox = await SingBoxConfigProvider.provide(yaml);

      expect(members(singBox, '节点选择'), ['node-a']);
      expect(singBox.route.final_, '节点选择');
    });
  });

  group('只剩一个成员的组：成员是直连或组名是 direct 时仍删除', () {
    test('只剩直连的组被删，默认出站不会悄悄变成直连', () async {
      // tun 入站缺 tag → SingBox.fromJson 失败 → 走回退合并
      final singBox = await SingBoxConfigProvider.provide({
        'inbounds': [
          {
            'type': 'tun',
            'address': ['172.19.0.1/30'],
            'auto_route': true,
          },
        ],
        'outbounds': [
          {
            'tag': 'proxy',
            'type': 'selector',
            'outbounds': ['missing-node', 'direct'],
          },
          {
            'tag': '节点选择',
            'type': 'selector',
            'outbounds': ['node-a'],
          },
          {
            'tag': 'node-a',
            'type': 'vmess',
            'server': 'a.example.com',
            'server_port': 1,
            'uuid': 'u1',
          },
          {'tag': 'direct', 'type': 'direct'},
        ],
        'route': {'rules': []},
      });

      expect(tags(singBox), isNot(contains('proxy')));
      expect(singBox.route.final_, '节点选择');
    });

    test('Clash：叫 direct 的单成员组被删，不和补进来的 direct 撞名', () async {
      const yaml = '''
proxies:
  - {name: node-a, type: trojan, server: a.example.com, port: 443, password: pw, sni: a.example.com}
proxy-groups:
  - {name: 节点选择, type: select, proxies: [node-a]}
  - {name: direct, type: select, proxies: [node-a]}
''';
      final singBox = await SingBoxConfigProvider.provide(yaml);

      expectUniqueTags(singBox);
      expect(outbound(singBox, 'direct'), isA<DirectOutbound>());
      expect(singBox.route.final_, '节点选择');
    });
  });

  group('原来的规则还能留下 selector 时，删组结果和原来一样', () {
    test('只因保留单成员组才留下的子组，不会让主分组的默认出站变成直连', () async {
      // tun 入站缺 tag → SingBox.fromJson 失败 → 走回退合并
      final singBox = await SingBoxConfigProvider.provide({
        'inbounds': [
          {
            'type': 'tun',
            'address': ['172.19.0.1/30'],
            'auto_route': true,
          },
        ],
        'outbounds': [
          {
            'tag': 'proxy',
            'type': 'selector',
            'outbounds': ['首组', 'node-a', 'node-b'],
          },
          {
            'tag': '首组',
            'type': 'selector',
            'outbounds': ['direct', '单节点'],
          },
          {
            'tag': '单节点',
            'type': 'selector',
            'outbounds': ['node-a'],
          },
          {
            'tag': 'node-a',
            'type': 'vmess',
            'server': 'a.example.com',
            'server_port': 1,
            'uuid': 'u1',
          },
          {
            'tag': 'node-b',
            'type': 'vmess',
            'server': 'b.example.com',
            'server_port': 1,
            'uuid': 'u2',
          },
          {'tag': 'direct', 'type': 'direct'},
        ],
        'route': {'rules': []},
      });

      expect(tags(singBox), isNot(contains('首组')));
      expect(tags(singBox), isNot(contains('单节点')));
      expect(members(singBox, 'proxy'), ['node-a', 'node-b']);
      expect(singBox.route.final_, 'proxy');
    });
  });

  group('原来能导入的订阅，删组结果和原来一样', () {
    test('没有 selector 但有叫 proxy 的 url-test 组：单成员子组仍删，不放宽', () async {
      const yaml = '''
proxies:
  - {name: node-a, type: trojan, server: a.example.com, port: 443, password: pw, sni: a.example.com}
  - {name: node-b, type: trojan, server: b.example.com, port: 443, password: pw, sni: b.example.com}
  - {name: node-c, type: trojan, server: c.example.com, port: 443, password: pw, sni: c.example.com}
proxy-groups:
  - {name: proxy, type: url-test, proxies: [node-a, node-b, 子组], url: 'https://www.gstatic.com/generate_204', interval: 300}
  - {name: 子组, type: select, proxies: [node-c]}
''';
      final singBox = await SingBoxConfigProvider.provide(yaml);

      expect(tags(singBox), isNot(contains('子组')));
      expect(members(singBox, 'proxy'), ['node-a', 'node-b']);
      expect(singBox.route.final_, 'proxy');
    });
  });

  group('节点重名', () {
    test('Base64：重名节点都保留、改成不同的名字，默认分组里都有', () async {
      final singBox = await SingBoxConfigProvider.provide(
        b64([
          trojan('a1.example.com', 'node-a'),
          trojan('a2.example.com', 'node-a'),
          trojan('b.example.com', 'node-b'),
        ]),
      );

      expectUniqueTags(singBox);
      final group = members(singBox, FlutterSingBoxConstants.defaultGroup);
      final servers = group
          .where((tag) => tag != 'Auto')
          .map((tag) => serverOf(singBox, tag))
          .toSet();
      expect(servers, {'a1.example.com', 'a2.example.com', 'b.example.com'});
      expect(serverOf(singBox, 'node-a'), 'a1.example.com', reason: '第一个保留原名');
    });

    test('Clash：重名节点都保留，引用这个名字的分组里两个都有', () async {
      const yaml = '''
proxies:
  - {name: node-a, type: trojan, server: a1.example.com, port: 443, password: pw, sni: a1.example.com}
  - {name: node-a, type: trojan, server: a2.example.com, port: 443, password: pw, sni: a2.example.com}
  - {name: node-b, type: trojan, server: b.example.com, port: 443, password: pw, sni: b.example.com}
proxy-groups:
  - {name: 节点选择, type: select, proxies: [自动选择, node-a, node-b]}
  - {name: 自动选择, type: url-test, url: 'https://www.gstatic.com/generate_204', interval: 300, proxies: [node-a, node-b]}
''';
      final singBox = await SingBoxConfigProvider.provide(yaml);

      expectUniqueTags(singBox);
      for (final group in ['节点选择', '自动选择']) {
        final servers = members(singBox, group)
            .where((tag) => tag != '自动选择')
            .map((tag) => serverOf(singBox, tag))
            .toSet();
        expect(servers, {
          'a1.example.com',
          'a2.example.com',
          'b.example.com',
        }, reason: group);
      }
    });

    test('改出的名字和已有节点撞名时继续顺延', () async {
      final singBox = await SingBoxConfigProvider.provide(
        b64([
          trojan('a1.example.com', 'node-a'),
          trojan('a2.example.com', 'node-a'),
          trojan('a3.example.com', 'node-a 2'),
        ]),
      );

      expectUniqueTags(singBox);
      expect(
        serverOf(singBox, 'node-a 2'),
        'a3.example.com',
        reason: '订阅里原有的名字不被占用',
      );
    });

    test('Base64 节点名和插件生成的分组或 direct 同名：节点改名，分组不引用自己', () async {
      final singBox = await SingBoxConfigProvider.provide(
        b64([
          trojan('p.example.com', FlutterSingBoxConstants.defaultGroup),
          trojan('u.example.com', 'Auto'),
          trojan('d.example.com', 'direct'),
        ]),
      );

      expectUniqueTags(singBox);
      expectNoSelfReference(singBox);
      expect(outbound(singBox, 'direct'), isA<DirectOutbound>());
      final nodes = members(
        singBox,
        'Auto',
      ).map((tag) => serverOf(singBox, tag)).toSet();
      expect(nodes, {'p.example.com', 'u.example.com', 'd.example.com'});
    });

    test('Clash 节点名叫 direct：节点改名且分组同步改写，不和补进来的 direct 撞名，DIRECT 引用不受影响', () async {
      const yaml = '''
proxies:
  - {name: direct, type: trojan, server: d.example.com, port: 443, password: pw, sni: d.example.com}
  - {name: node-a, type: trojan, server: a.example.com, port: 443, password: pw, sni: a.example.com}
  - {name: node-b, type: trojan, server: b.example.com, port: 443, password: pw, sni: b.example.com}
proxy-groups:
  - {name: 节点选择, type: select, proxies: [direct, node-a]}
  - {name: 其他分组, type: select, proxies: [DIRECT, node-a, node-b]}
''';
      final singBox = await SingBoxConfigProvider.provide(yaml);

      expectUniqueTags(singBox);
      expect(outbound(singBox, 'direct'), isA<DirectOutbound>());
      final primary = members(singBox, '节点选择');
      expect(primary, isNot(contains('direct')));
      expect(
        primary.map((tag) => serverOf(singBox, tag)).toSet(),
        {'d.example.com', 'a.example.com'},
      );
      expect(
        members(singBox, '其他分组'),
        ['node-a', 'node-b'],
        reason: '分组里指向直连的大写 DIRECT 不应被误扩展成改名后的 direct 节点',
      );
    });

    test('Clash 唯一节点名叫 direct，或多个节点都叫 direct：全部改名保留且不与 direct 出站撞名', () async {
      const singleYaml = '''
proxies:
  - {name: direct, type: trojan, server: d.example.com, port: 443, password: pw, sni: d.example.com}
proxy-groups:
  - {name: 节点选择, type: select, proxies: [direct]}
''';
      final singleSingBox = await SingBoxConfigProvider.provide(singleYaml);

      expectUniqueTags(singleSingBox);
      expect(outbound(singleSingBox, 'direct'), isA<DirectOutbound>());
      expect(
        members(singleSingBox, '节点选择').map((tag) => serverOf(singleSingBox, tag)).toList(),
        ['d.example.com'],
      );
      expect(singleSingBox.route.final_, '节点选择');

      const multiYaml = '''
proxies:
  - {name: direct, type: trojan, server: d1.example.com, port: 443, password: pw, sni: d1.example.com}
  - {name: direct, type: trojan, server: d2.example.com, port: 443, password: pw, sni: d2.example.com}
proxy-groups:
  - {name: 节点选择, type: select, proxies: [direct]}
''';
      final multiSingBox = await SingBoxConfigProvider.provide(multiYaml);

      expectUniqueTags(multiSingBox);
      expect(outbound(multiSingBox, 'direct'), isA<DirectOutbound>());
      expect(
        members(multiSingBox, '节点选择').map((tag) => serverOf(multiSingBox, tag)).toSet(),
        {'d1.example.com', 'd2.example.com'},
      );
    });

    test('改出的名字不占用分组里引用过的名字', () async {
      const yaml = '''
proxies:
  - {name: node-a, type: trojan, server: a1.example.com, port: 443, password: pw, sni: a1.example.com}
  - {name: node-a, type: trojan, server: a2.example.com, port: 443, password: pw, sni: a2.example.com}
proxy-groups:
  - {name: 节点选择, type: select, proxies: [node-a, node-a 2]}
''';
      final singBox = await SingBoxConfigProvider.provide(yaml);

      expectUniqueTags(singBox);
      expect(
        tags(singBox),
        isNot(contains('node-a 2')),
        reason: '分组里的 node-a 2 指的不是改名出来的节点',
      );
      final servers = members(
        singBox,
        '节点选择',
      ).map((tag) => serverOf(singBox, tag)).toSet();
      expect(servers, {'a1.example.com', 'a2.example.com'});
    });
  });

  group('selector 的默认成员', () {
    test('默认成员所在的组被删后不再指向它（内核启动时报 default outbound not found）', () async {
      // tun 入站缺 tag → SingBox.fromJson 失败 → 走回退合并
      final singBox = await SingBoxConfigProvider.provide({
        'inbounds': [
          {
            'type': 'tun',
            'address': ['172.19.0.1/30'],
            'auto_route': true,
          },
        ],
        'outbounds': [
          {
            'tag': '节点选择',
            'type': 'selector',
            'outbounds': ['自动选择', 'node-a'],
            'default': '自动选择',
          },
          {
            'tag': '自动选择',
            'type': 'urltest',
            'outbounds': ['missing-node'],
          },
          {
            'tag': 'node-a',
            'type': 'vmess',
            'server': 'a.example.com',
            'server_port': 1,
            'uuid': 'u1',
          },
        ],
        'route': {'rules': []},
      });

      final group = outbound(singBox, '节点选择') as SelectorOutbound;
      expect(group.outbounds, ['node-a']);
      expect(group.default_, isNull);
    });
  });
}
