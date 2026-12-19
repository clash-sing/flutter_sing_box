import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_sing_box/flutter_sing_box.dart';
import 'package:flutter_test/flutter_test.dart';

/// Clash 订阅里直接写的 `rules` 转成路由规则。
void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMessageHandler(
      'flutter/assets',
      (ByteData? message) async {
        final key = utf8.decode(message!.buffer.asUint8List());
        final file = File(key.replaceFirst(RegExp(r'^packages/[^/]+/'), ''));
        if (!file.existsSync()) return null;
        final bytes = utf8.encode(file.readAsStringSync());
        return ByteData.view(Uint8List.fromList(bytes).buffer);
      },
    );
    SingBoxSchemaValidator.resetCache();
  });

  const nodes = '''
proxies:
  - {name: node-a, type: trojan, server: 192.0.2.1, port: 443, password: pw, sni: example.com, udp: true}
  - {name: node-b, type: trojan, server: 192.0.2.2, port: 443, password: pw, sni: example.com, udp: true}
''';
  const groups = '''
proxy-groups:
  - {name: 主组, type: select, proxies: [自动, node-a, node-b, DIRECT]}
  - {name: 自动, type: url-test, proxies: [node-a, node-b], url: "http://example.com", interval: 300}
  - {name: 视频, type: select, proxies: [node-b, 主组]}
  - {name: 国内, type: select, proxies: [DIRECT, 主组]}
  - {name: 广告, type: select, proxies: [REJECT, DIRECT]}
  - {name: 兜底, type: select, proxies: [主组, DIRECT]}
''';

  Future<SingBoxImportResult> import(
    List<String> rules, {
    String groups = groups,
    String nodes = nodes,
  }) => SingBoxConfigProvider.provideDetailed(
    '$nodes$groups${['rules:', for (final rule in rules) "  - '$rule'"].join('\n')}\n',
  );

  List<Map<String, dynamic>> routeRules(SingBox singBox) =>
      (jsonDecode(jsonEncode(singBox.toJson()))['route']['rules'] as List)
          .cast<Map<String, dynamic>>();

  /// 全局模式那一条以后的规则：前面是模板的嗅探、DNS、局域网和两种模式。
  List<Map<String, dynamic>> afterModes(SingBox singBox) {
    final rules = routeRules(singBox);
    return rules.sublist(rules.indexWhere((rule) => rule['clash_mode'] == 'global') + 1);
  }

  Map<String, dynamic> byTag(SingBox singBox) => {
    for (final outbound in jsonDecode(jsonEncode(singBox.toJson()))['outbounds'] as List)
      outbound['tag'] as String: outbound,
  };

  const quicReject = {
    'protocol': ['quic'],
    'action': 'reject',
  };
  Map<String, dynamic> matchRule(String outbound) => {
    'network': ['tcp', 'udp'],
    'action': 'route',
    'outbound': outbound,
  };

  group('规则转换', () {
    test('域名和 IP 规则按原来的顺序转换，去向是订阅里写的那个组；模板的国内外规则不再用', () async {
      final result = await import([
        'DOMAIN,www.example.com,视频',
        'DOMAIN-SUFFIX,example.net,DIRECT',
        'DOMAIN-KEYWORD,ads,REJECT',
        'IP-CIDR,198.51.100.0/24,视频,no-resolve',
        'IP-CIDR6,2001:db8::/32,国内,no-resolve',
        'MATCH,主组',
      ]);
      expect(afterModes(result.singBox), [
        {
          'domain': ['www.example.com'],
          'action': 'route',
          'outbound': '视频',
        },
        {
          'domain_suffix': ['example.net'],
          'action': 'route',
          'outbound': 'direct',
        },
        {
          'domain_keyword': ['ads'],
          'action': 'reject',
        },
        {
          'ip_cidr': ['198.51.100.0/24'],
          'action': 'route',
          'outbound': '视频',
        },
        {
          'ip_cidr': ['2001:db8::/32'],
          'action': 'route',
          'outbound': '国内',
        },
        quicReject,
        matchRule('主组'),
      ]);
      expect(result.clashRules!.applied, isTrue);
      expect(result.clashRules!.total, 6);
      expect(result.clashRules!.skipped, isEmpty);
    });

    test('相邻、去向相同的域名和 IP 规则合成一条，隔着别的去向时不合', () async {
      final result = await import([
        'DOMAIN,a.example.com,视频',
        'DOMAIN-SUFFIX,example.net,视频',
        'DOMAIN-SUFFIX,example.org,视频',
        'DOMAIN-SUFFIX,b.example.com,DIRECT',
        'DOMAIN-SUFFIX,example.com,视频',
        'MATCH,主组',
      ]);
      expect(afterModes(result.singBox).take(3), [
        {
          'domain': ['a.example.com'],
          'domain_suffix': ['example.net', 'example.org'],
          'action': 'route',
          'outbound': '视频',
        },
        {
          'domain_suffix': ['b.example.com'],
          'action': 'route',
          'outbound': 'direct',
        },
        {
          'domain_suffix': ['example.com'],
          'action': 'route',
          'outbound': '视频',
        },
      ]);
      expect(result.clashRules!.total, 6);
    });

    test('国内 IP 和国内域名用内置的规则集；局域网用私有地址判断', () async {
      final result = await import([
        'GEOIP,LAN,DIRECT',
        'GEOSITE,cn,国内',
        'GEOIP,CN,DIRECT',
        'MATCH,主组',
      ]);
      expect(afterModes(result.singBox), [
        {'ip_is_private': true, 'action': 'route', 'outbound': 'direct'},
        {
          'rule_set': ['geosite-cn'],
          'action': 'route',
          'outbound': '国内',
        },
        // 域名不解析就比不了 IP：国内域名那一份一起比
        {
          'rule_set': ['geoip-cn', 'geosite-cn'],
          'action': 'route',
          'outbound': 'direct',
        },
        quicReject,
        matchRule('主组'),
      ]);
    });

    test('端口、网络、REJECT-DROP 和组合规则', () async {
      final result = await import([
        'AND,((NETWORK,UDP),(DST-PORT,443)),REJECT',
        'DST-PORT,8000-8100/9000,DIRECT',
        'NOT,((DOMAIN-SUFFIX,example.com)),视频',
        'OR,((DOMAIN,a.example.com),(AND,((NETWORK,TCP),(DST-PORT,22)))),REJECT-DROP',
        'MATCH,主组',
      ]);
      expect(afterModes(result.singBox).take(4), [
        {
          'type': 'logical',
          'mode': 'and',
          'rules': [
            {
              'network': ['udp'],
            },
            {
              'port': [443],
            },
          ],
          'action': 'reject',
        },
        {
          'port': [9000],
          'port_range': ['8000:8100'],
          'action': 'route',
          'outbound': 'direct',
        },
        {
          'type': 'logical',
          'mode': 'or',
          'rules': [
            {
              'domain_suffix': ['example.com'],
            },
          ],
          'invert': true,
          'action': 'route',
          'outbound': '视频',
        },
        {
          'type': 'logical',
          'mode': 'or',
          'rules': [
            {
              'domain': ['a.example.com'],
            },
            {
              'type': 'logical',
              'mode': 'and',
              'rules': [
                {
                  'network': ['tcp'],
                },
                {
                  'port': [22],
                },
              ],
            },
          ],
          'action': 'reject',
          'method': 'drop',
        },
      ]);
      expect(result.clashRules!.skipped, isEmpty);
    });

    test('MATCH 后面的规则到不了，不转也不计数；类型不分大小写，域名转小写，多余的空格去掉', () async {
      final result = await import([
        'domain-suffix , Example.COM , 视频',
        'MATCH,主组',
        'DOMAIN,late.example.com,DIRECT',
      ]);
      expect(afterModes(result.singBox), [
        {
          'domain_suffix': ['example.com'],
          'action': 'route',
          'outbound': '视频',
        },
        quicReject,
        matchRule('主组'),
      ]);
      expect(result.clashRules!.total, 2);
    });

    test('没写 MATCH：没匹配到的流量仍走默认出站', () async {
      final result = await import(['DOMAIN-SUFFIX,example.com,DIRECT']);
      expect(afterModes(result.singBox), [
        {
          'domain_suffix': ['example.com'],
          'action': 'route',
          'outbound': 'direct',
        },
        quicReject,
      ]);
      expect(result.singBox.route.final_, '主组');
    });
  });

  group('默认出站和代理组', () {
    test('MATCH 指到别的组：默认出站仍是主组，没匹配到的流量走 MATCH 的那个组', () async {
      final result = await import(['DOMAIN,example.com,DIRECT', 'MATCH,兜底']);
      expect(result.singBox.route.final_, '主组');
      expect(afterModes(result.singBox).last, matchRule('兜底'));
    });

    test('MATCH 直连：不拦 QUIC', () async {
      for (final target in ['DIRECT', '国内']) {
        final result = await import(['DOMAIN-SUFFIX,example.com,主组', 'MATCH,$target']);
        expect(afterModes(result.singBox), [
          {
            'domain_suffix': ['example.com'],
            'action': 'route',
            'outbound': '主组',
          },
          matchRule(target == 'DIRECT' ? 'direct' : target),
        ], reason: target);
      }
    });

    test('组里的 DIRECT、REJECT 保留：默认选第一个，和订阅写的一样', () async {
      final result = await import([
        'DOMAIN-SUFFIX,example.com,国内',
        'DOMAIN-KEYWORD,ads,广告',
        'MATCH,主组',
      ]);
      final outbounds = byTag(result.singBox);
      expect(outbounds['国内']['outbounds'], ['direct', '主组']);
      expect(outbounds['广告']['outbounds'], ['REJECT', 'direct']);
      expect(outbounds['REJECT']['type'], 'block');
      expect(outbounds['direct']['type'], 'direct');
      expect(outbounds['主组']['outbounds'], ['自动', 'node-a', 'node-b', 'direct']);
      // 自动测速的组里放直连，直连总是最快
      expect(outbounds['自动']['outbounds'], ['node-a', 'node-b']);
    });

    test('默认出站不落到默认直连或默认拦截的组上', () async {
      final result = await import(
        ['DOMAIN-KEYWORD,ads,广告', 'GEOIP,CN,国内', 'MATCH,主组'],
        groups: '''
proxy-groups:
  - {name: 广告, type: select, proxies: [REJECT, DIRECT]}
  - {name: 国内, type: select, proxies: [DIRECT, 主组]}
  - {name: 主组, type: select, proxies: [node-a, node-b]}
''',
      );
      expect(result.singBox.route.final_, '主组');
    });

    test('只有一个节点：主组留着，默认出站是它', () async {
      final result = await import(
        ['DOMAIN-KEYWORD,ads,广告', 'GEOIP,CN,国内', 'MATCH,主组'],
        nodes: '${nodes.split('\n').take(2).join('\n')}\n',
        groups: '''
proxy-groups:
  - {name: 主组, type: select, proxies: [node-a]}
  - {name: 国内, type: select, proxies: [DIRECT, 主组]}
  - {name: 广告, type: select, proxies: [REJECT, DIRECT]}
''',
      );
      expect(result.singBox.route.final_, '主组');
      expect(byTag(result.singBox)['主组']['outbounds'], ['node-a']);
      expect(afterModes(result.singBox).last, matchRule('主组'));
    });

    test('去向是没转换的组：用它的第一个能用的成员；只有 DIRECT、REJECT 的组直接用直连、拦截', () async {
      final result = await import(
        [
          'DOMAIN,a.example.com,备用',
          'DOMAIN,b.example.com,只直连',
          'DOMAIN,c.example.com,只拦截',
          'MATCH,主组',
        ],
        groups: '''
proxy-groups:
  - {name: 主组, type: select, proxies: [备用, node-a, node-b]}
  - {name: 备用, type: relay, proxies: [node-b, node-a], url: "http://example.com", interval: 300}
  - {name: 只直连, type: select, proxies: [DIRECT]}
  - {name: 只拦截, type: select, proxies: [REJECT]}
''',
      );
      expect(byTag(result.singBox).keys, isNot(contains('备用')));
      expect(afterModes(result.singBox).take(3), [
        {
          'domain': ['a.example.com'],
          'action': 'route',
          'outbound': 'node-b',
        },
        {
          'domain': ['b.example.com'],
          'action': 'route',
          'outbound': 'direct',
        },
        {
          'domain': ['c.example.com'],
          'action': 'reject',
        },
      ]);
    });
  });

  group('转不了的规则', () {
    test('跳过并写明原因，其余照转', () async {
      final result = await import([
        'PROCESS-NAME,example.exe,DIRECT',
        'DOMAIN-REGEX,^ad[0-9]+,REJECT',
        'DOMAIN,a.example.com,没有这个组',
        'IP-CIDR,198.51.100.0/64,DIRECT',
        'IP-CIDR,not-an-ip/8,DIRECT',
        'DST-PORT,99999,DIRECT',
        'DOMAIN-SUFFIX,,DIRECT',
        'AND,((NETWORK,UDP),(PROCESS-NAME,example.exe)),REJECT',
        'AND,((NETWORK,UDP),REJECT',
        'DOMAIN-SUFFIX,example.com',
        'DOMAIN,b.example.com,DIRECT',
        'MATCH,主组',
      ]);
      expect(afterModes(result.singBox), [
        {
          'domain': ['b.example.com'],
          'action': 'route',
          'outbound': 'direct',
        },
        quicReject,
        matchRule('主组'),
      ]);
      const type = ClashRuleSkipReason.unsupportedType, value = ClashRuleSkipReason.invalidValue;
      expect(
        [for (final rule in result.clashRules!.skipped) rule.reason],
        [
          type,
          type,
          ClashRuleSkipReason.targetNotFound,
          value,
          value,
          value,
          value,
          type,
          value,
          value, //
        ],
      );
      expect(result.clashRules!.skipped.first.rule, 'PROCESS-NAME,example.exe,DIRECT');
      expect(result.clashRules!.total, 12);
    });

    test('有规则集没转：模板的国内直连放在订阅规则后面，国内网站不会改走代理', () async {
      final result = await import(['RULE-SET,cn,DIRECT', 'DOMAIN,a.example.com,视频', 'MATCH,主组']);
      final rules = afterModes(result.singBox);
      expect(rules.first, {
        'domain': ['a.example.com'],
        'action': 'route',
        'outbound': '视频',
      });
      expect(
        rules,
        contains(
          equals({
            'rule_set': ['geoip-cn', 'geosite-cn'],
            'action': 'route',
            'outbound': 'direct',
          }),
        ),
      );
      expect(rules.sublist(rules.length - 2), [quicReject, matchRule('主组')]);
      expect(result.clashRules!.skipped.single.reason, ClashRuleSkipReason.ruleSet);
      expect(result.clashRules!.applied, isTrue);
    });

    test('走代理的规则集没转、MATCH 又是直连：整份不用，和没有规则时一样', () async {
      final result = await import(['RULE-SET,gfw,主组', 'DOMAIN,a.example.com,视频', 'MATCH,国内']);
      final without = await SingBoxConfigProvider.provide('$nodes$groups');
      expect(jsonEncode(result.singBox.toJson()), jsonEncode(without.toJson()));
      expect(result.clashRules!.applied, isFalse);
      expect(result.clashRules!.total, 3);
    });

    test('写出转换后的规则占几条：接在最后一条模式规则后面，不含 MATCH', () async {
      for (final (rules, count) in [
        (
          ['DOMAIN,a.example.com,视频', 'DOMAIN,b.example.com,视频', 'DST-PORT,22,DIRECT', 'MATCH,主组'],
          2,
        ),
        (['MATCH,主组'], 0),
        (['RULE-SET,gfw,主组', 'DOMAIN,a.example.com,视频', 'MATCH,国内'], 0),
        (['RULE-SET,cn,DIRECT', 'DOMAIN,a.example.com,视频', 'MATCH,主组'], 1),
      ]) {
        final result = await import(rules);
        expect(result.clashRules!.routeRules, count, reason: '$rules');
        for (final rule in afterModes(result.singBox).take(count)) {
          expect(rule['outbound'], anyOf('视频', 'direct'), reason: '$rules');
        }
      }
    });

    test('rules 不是列表、有空行：不影响导入', () async {
      final bad = await SingBoxConfigProvider.provideDetailed('$nodes${groups}rules: 1\n');
      expect(bad.clashRules, isNull);
      final blank = await SingBoxConfigProvider.provideDetailed(
        '$nodes${groups}rules:\n  -\n  - "MATCH,主组"\n',
      );
      expect(blank.clashRules!.total, 1);
    });
  });

  Future<String> importError(Future<Object?> importing) async {
    try {
      await importing;
    } catch (e) {
      return '$e';
    }
    return '导入成功';
  }

  Future<SingBox> withoutRules({String nodes = nodes, String groups = groups}) =>
      SingBoxConfigProvider.provide('$nodes$groups');

  /// 默认出站和全局模式指到 [tag]，沿默认成员走下去是代理。
  void expectDefaultOutbound(SingBoxImportResult result, String tag, {String? reason}) {
    final singBox = result.singBox;
    expect(singBox.route.final_, tag, reason: '默认出站不对：$reason');
    final global = routeRules(singBox).singleWhere((rule) => rule['clash_mode'] == 'global');
    expect(global['outbound'], tag, reason: '全局模式的出站不对：$reason');
    expect(ClashRules.leadsToProxy(singBox.outbounds, tag), isTrue, reason: '默认出站不走代理：$reason');
  }

  List<String> tagsOf(SingBox singBox) => [for (final outbound in singBox.outbounds) outbound.tag];

  Map<String, List<String>> membersOf(SingBox singBox) => {
    for (final outbound in singBox.outbounds)
      ...switch (outbound) {
        SelectorOutbound(:final tag, :final outbounds) => {tag: outbounds ?? const []},
        UrltestOutbound(:final tag, :final outbounds) => {tag: outbounds ?? const []},
        _ => const {},
      },
  };

  /// 分组都有成员、成员都存在、沿全部成员走不会回到自己；出站标签不重复。
  void expectValidGroups(SingBox singBox) {
    final tags = tagsOf(singBox), members = membersOf(singBox);
    expect(tags.toSet().length, tags.length, reason: '出站标签重复：$tags');
    void walk(String tag, List<String> path) {
      expect(path, isNot(contains(tag)), reason: '分组互相引用：${[...path, tag].join(' → ')}');
      for (final member in members[tag] ?? const <String>[]) {
        walk(member, [...path, tag]);
      }
    }

    for (final MapEntry(:key, :value) in members.entries) {
      expect(value, isNotEmpty, reason: '$key 没有成员');
      expect(tags, containsAll(value), reason: '$key 的成员不存在');
      walk(key, []);
    }
  }

  group('默认出站走代理', () {
    test('select 分组都默认直连或拦截：补一个默认分组，放在最前面', () async {
      for (final (name, groups, rules, members) in [
        (
          '有测速组',
          '''
proxy-groups:
  - {name: 自动, type: url-test, proxies: [node-a, node-b]}
  - {name: 国内, type: select, proxies: [DIRECT, 自动]}
  - {name: 广告, type: select, proxies: [REJECT, DIRECT]}
''',
          ['DOMAIN,a.example.com,国内', 'DOMAIN,b.example.com,广告', 'MATCH,自动'],
          ['自动', 'node-a', 'node-b'],
        ),
        (
          '没有 MATCH，只有一个分组',
          '''
proxy-groups:
  - {name: 国内, type: select, proxies: [DIRECT, node-a, node-b]}
''',
          ['DOMAIN,a.example.com,国内'],
          ['node-a', 'node-b'],
        ),
        (
          '只有拦截的分组',
          '''
proxy-groups:
  - {name: 广告, type: select, proxies: [REJECT, DIRECT]}
''',
          ['DOMAIN,b.example.com,广告', 'MATCH,node-b'],
          ['node-a', 'node-b'],
        ),
      ]) {
        final result = await import(rules, groups: groups);
        expectDefaultOutbound(result, 'proxy', reason: name);
        expect(tagsOf(result.singBox).first, 'proxy', reason: name);
        expect(membersOf(result.singBox)['proxy'], members, reason: name);
        expect(result.clashRules!.skipped, isEmpty, reason: name);
        for (final rule in afterModes(result.singBox)) {
          expect(rule['outbound'], isNot('proxy'), reason: '$name：规则的去向不变');
        }
        expectValidGroups(result.singBox);
      }
    });

    test('测速组里有默认直连的分组：测速会选中直连，默认出站避开它', () async {
      final result = await import(
        ['DOMAIN,a.example.com,国内', 'MATCH,主组'],
        groups: '''
proxy-groups:
  - {name: 主组, type: select, proxies: [自动]}
  - {name: 自动, type: url-test, proxies: [node-b, 国内]}
  - {name: 国内, type: select, proxies: [DIRECT, node-a]}
  - {name: 手动, type: select, proxies: [node-a, node-b]}
''',
      );
      expect(result.singBox.route.final_, '手动');
      expect(afterModes(result.singBox).last, matchRule('主组'), reason: 'MATCH 照订阅写的');
    });

    test('分组名是 proxy 但默认直连：默认出站是默认走代理的那个', () async {
      final main = await import(
        ['MATCH,主组'],
        groups: '''
proxy-groups:
  - {name: 主组, type: select, proxies: [node-a, node-b]}
  - {name: proxy, type: select, proxies: [DIRECT, 主组]}
''',
      );
      expectDefaultOutbound(main, '主组', reason: '有默认走代理的 select 分组');
      // proxy 这个名字用掉了，补不出默认分组
      final auto = await import(
        ['MATCH,proxy'],
        groups: '''
proxy-groups:
  - {name: proxy, type: select, proxies: [DIRECT, 自动]}
  - {name: 自动, type: url-test, proxies: [node-a, node-b]}
''',
      );
      expectDefaultOutbound(auto, '自动', reason: '只有测速组');
      expect(afterModes(auto.singBox), [matchRule('proxy')]);
      final node = await import(
        ['MATCH,proxy'],
        groups: '''
proxy-groups:
  - {name: proxy, type: select, proxies: [DIRECT, node-b]}
''',
      );
      expectDefaultOutbound(node, 'node-a', reason: '只有节点');
    });

    test('名为 proxy 的节点和默认走代理的 proxy 分组：默认出站仍是它', () async {
      final node = await import(
        ['MATCH,DIRECT'],
        nodes: nodes.replaceAll('node-b', 'proxy'),
        groups: '''
proxy-groups:
  - {name: 国内, type: select, proxies: [DIRECT, node-a]}
  - {name: 主组, type: select, proxies: [node-a, proxy]}
''',
      );
      expectDefaultOutbound(node, 'proxy', reason: '节点');
      final group = await import(
        ['MATCH,DIRECT'],
        groups: '''
proxy-groups:
  - {name: 主组, type: select, proxies: [node-a, node-b]}
  - {name: proxy, type: select, proxies: [主组, DIRECT]}
''',
      );
      expectDefaultOutbound(group, 'proxy', reason: '分组');
    });

    test('规则写的 proxy 没有出站：不指到补入的默认分组', () async {
      for (final (proxy, outbound) in [
        ('{name: proxy, type: select, proxies: [DIRECT]}', 'direct'),
        ('{name: proxy, type: relay, proxies: [node-b, node-a]}', 'node-b'),
      ]) {
        final result = await import([
          'DOMAIN,a.example.com,proxy',
          'MATCH,DIRECT',
        ], groups: 'proxy-groups:\n  - $proxy\n');
        expectDefaultOutbound(result, 'proxy', reason: proxy);
        expect(afterModes(result.singBox).first['outbound'], outbound, reason: proxy);
      }
      final missing = await import(['DOMAIN,a.example.com,proxy', 'MATCH,DIRECT'], groups: '');
      expect(missing.clashRules!.skipped.single.reason, ClashRuleSkipReason.targetNotFound);
    });
  });

  test('fallback、load-balance 分组转成测速组，规则和别的组指到它：第一个节点不通时能换', () async {
    for (final type in ['fallback', 'load-balance']) {
      final result = await import(
        ['DOMAIN,a.example.com,备用', 'MATCH,主组'],
        groups:
            """
proxy-groups:
  - {name: 主组, type: select, proxies: [备用, node-a]}
  - {name: 备用, type: $type, proxies: [node-b, node-a], url: "http://example.com", interval: 300}
  - {name: 本地优先, type: $type, proxies: [DIRECT, node-a]}
  - {name: 国内, type: select, proxies: [本地优先, 主组]}
""",
      );
      final tags = byTag(result.singBox);
      expect(tags['备用'], containsPair('type', 'urltest'), reason: type);
      expect(tags['备用']['outbounds'], ['node-b', 'node-a']);
      expect(tags['主组']['outbounds'], ['备用', 'node-a']);
      expect(afterModes(result.singBox).first['outbound'], '备用');
      // 优先直连的不转：测速组不收直连，转了就不再是直连
      expect(tags, isNot(contains('本地优先')));
      expect(tags['国内']['outbounds'], ['direct', '主组']);
    }
  });

  test('fallback 分组按顺序优先：前面的节点能用时，不因为后面的更快就换', () async {
    final result = await import(
      ['MATCH,主组'],
      groups: '''
proxy-groups:
  - {name: 主组, type: select, proxies: [备用, 均衡]}
  - {name: 备用, type: fallback, proxies: [node-b, node-a]}
  - {name: 均衡, type: load-balance, proxies: [node-b, node-a]}
''',
    );
    final tags = byTag(result.singBox);
    // 内核测速 15 秒超时，延迟差不会超过它
    expect(tags['备用']['tolerance'], 15000);
    expect(tags['均衡']['tolerance'], 50);
  });

  test('fallback、load-balance 优先直连、或成员里有组的：不转，用第一个成员', () async {
    for (final type in ['fallback', 'load-balance']) {
      final result = await import(
        ['GEOIP,CN,国内优先', 'DOMAIN,a.example.com,本地优先', 'MATCH,备用'],
        nodes: '$nodes  - {name: 本地, type: direct}\n',
        groups:
            '''
proxy-groups:
  - {name: 主组, type: url-test, proxies: [node-a, node-b]}
  - {name: 全球直连, type: select, proxies: [DIRECT, 主组]}
  - {name: 备用, type: $type, proxies: [主组, 全球直连, node-a]}
  - {name: 国内优先, type: $type, proxies: [全球直连, node-a]}
  - {name: 本地优先, type: $type, proxies: [本地, node-a]}
''',
      );
      expect(byTag(result.singBox).keys, isNot(contains('备用')), reason: type);
      final rules = afterModes(result.singBox);
      expect(rules[0]['outbound'], '全球直连');
      expect(rules[1]['outbound'], 'direct');
      expect(rules.last, matchRule('主组'));
    }
  });

  group('没有出站的组作成员', () {
    test('没转换的组：在原来的位置换成它的第一个成员', () async {
      final result = await import(
        ['MATCH,主组'],
        groups: '''
proxy-groups:
  - {name: 主组, type: select, proxies: [备用, DIRECT, node-b]}
  - {name: 备用, type: relay, proxies: [node-a, node-b]}
''',
      );
      expect(membersOf(result.singBox)['主组'], ['node-a', 'direct', 'node-b']);
      expectDefaultOutbound(result, '主组');
    });

    test('只有 DIRECT、REJECT 的组：换成直连、拦截，默认去向不变', () async {
      final result = await import(
        ['DOMAIN,a.example.com,苹果', 'DOMAIN,b.example.com,广告', 'MATCH,主组'],
        groups: '''
proxy-groups:
  - {name: 主组, type: select, proxies: [node-a, node-b]}
  - {name: 国内, type: select, proxies: [DIRECT]}
  - {name: 苹果, type: select, proxies: [国内, 主组]}
  - {name: 拦截, type: select, proxies: [REJECT]}
  - {name: 广告, type: select, proxies: [拦截, 主组]}
''',
      );
      final members = membersOf(result.singBox);
      expect(members['苹果'], ['direct', '主组'], reason: '苹果的默认成员变了');
      expect(members['广告'], ['REJECT', '主组'], reason: '广告的默认成员变了');
      expect(byTag(result.singBox)['REJECT']['type'], 'block');
      expect(members.keys, unorderedEquals(['主组', '苹果', '广告']));
      expectValidGroups(result.singBox);
    });

    test('换出来只剩直连的组也换掉：一层套一层', () async {
      final result = await import(
        ['DOMAIN,a.example.com,外层', 'MATCH,主组'],
        groups: '''
proxy-groups:
  - {name: 外层, type: select, proxies: [中层, 主组]}
  - {name: 中层, type: select, proxies: [内层, DIRECT]}
  - {name: 内层, type: relay, proxies: [DIRECT, node-a]}
  - {name: 主组, type: select, proxies: [node-a, node-b]}
''',
      );
      expect(membersOf(result.singBox), {
        '外层': ['direct', '主组'],
        '主组': ['node-a', 'node-b'],
      }, reason: '外层的默认成员变了');
    });

    test('没转换的组套着没转换的组，两个组共用同一个', () async {
      final result = await import(
        ['MATCH,主组'],
        groups: '''
proxy-groups:
  - {name: 主组, type: select, proxies: [备用, DIRECT, node-a]}
  - {name: 视频, type: select, proxies: [DIRECT, 备用, node-a]}
  - {name: 备用, type: relay, proxies: [轮询, node-a]}
  - {name: 轮询, type: relay, proxies: [node-b, node-a]}
''',
      );
      expect(membersOf(result.singBox), {
        '主组': ['node-b', 'direct', 'node-a'],
        '视频': ['direct', 'node-b', 'node-a'],
      }, reason: '共用的组没有换成它的第一个成员');
    });

    test('没转换的组的第一个成员没能导入：取下一个', () async {
      final result = await import(
        ['DOMAIN,a.example.com,备用', 'MATCH,主组'],
        nodes:
            '$nodes  - {name: node-c, type: ss, server: 192.0.2.3, port: 443, cipher: unknown, password: pw}\n',
        groups: '''
proxy-groups:
  - {name: 主组, type: select, proxies: [备用, DIRECT, node-a]}
  - {name: 备用, type: relay, proxies: [node-c, node-b, node-a]}
''',
      );
      expect(result.skipped.single.tag, 'node-c');
      expect(membersOf(result.singBox)['主组'], ['node-b', 'direct', 'node-a'], reason: '没有取下一个成员');
      expect(afterModes(result.singBox).first['outbound'], 'node-b');
    });

    test('没转换的组互相引用：取得出成员就换，取不出就去掉', () async {
      final result = await import(
        ['DOMAIN,a.example.com,空转', 'MATCH,主组'],
        groups: '''
proxy-groups:
  - {name: 主组, type: select, proxies: [甲, 空转, DIRECT, node-a]}
  - {name: 甲, type: relay, proxies: [乙, node-a]}
  - {name: 乙, type: relay, proxies: [甲, node-b]}
  - {name: 空转, type: relay, proxies: [空转]}
''',
      );
      expect(membersOf(result.singBox)['主组'], [
        'node-b',
        'direct',
        'node-a',
      ], reason: '互相引用的组没有换成能用的成员');
      expect(result.clashRules!.skipped.single.reason, ClashRuleSkipReason.targetNotFound);
    });

    test('测速组的成员不换：直连放进去总是最快', () async {
      final result = await import(
        ['DOMAIN,a.example.com,备用', 'MATCH,主组'],
        groups: '''
proxy-groups:
  - {name: 主组, type: select, proxies: [自动, node-a]}
  - {name: 自动, type: url-test, proxies: [只直连, 备用, DIRECT, REJECT, node-a, node-b]}
  - {name: 只直连, type: select, proxies: [DIRECT]}
  - {name: 备用, type: relay, proxies: [DIRECT, node-a]}
  - {name: 广告, type: select, proxies: [REJECT, DIRECT]}
''',
      );
      expect(membersOf(result.singBox)['自动'], ['node-a', 'node-b']);
      expect(afterModes(result.singBox).first['outbound'], 'direct');
    });

    test('没有分组用到拦截：不留拦截出站', () async {
      final result = await import(['DOMAIN,a.example.com,REJECT', 'MATCH,主组']);
      expect(tagsOf(result.singBox), contains('REJECT'));
      final unused = await import(
        ['DOMAIN,a.example.com,REJECT', 'MATCH,主组'],
        groups: '''
proxy-groups:
  - {name: 主组, type: select, proxies: [node-a, node-b]}
  - {name: 广告, type: select, proxies: [REJECT]}
''',
      );
      expect(tagsOf(unused.singBox), isNot(contains('REJECT')), reason: '多出一个没用的拦截出站');
    });
  });

  group('没有代理节点', () {
    const groups = '''
proxy-groups:
  - {name: 广告, type: select, proxies: [REJECT, DIRECT]}
  - {name: 主组, type: select, proxies: [node-a, DIRECT]}
''';
    test('节点列表是空的、节点都是不支持的类型：导入失败，报错和没写规则时相同', () async {
      for (final nodes in [
        'proxies: []\n',
        'proxies:\n  - {name: node-a, type: snell, server: 192.0.2.1, port: 443}\n',
      ]) {
        final error = await importError(import(['MATCH,DIRECT'], nodes: nodes, groups: groups));
        expect(error, contains('Bad state: No element'), reason: '没有代理节点却导入了：$nodes');
        expect(error, await importError(withoutRules(nodes: nodes, groups: groups)));
      }
    });

    test('节点都因内核不认被跳过：报错写明节点和原因', () async {
      const nodes =
          'proxies:\n  - {name: node-a, type: ss, server: 192.0.2.1, port: 443, cipher: unknown, password: pw}\n';
      final error = await importError(import(['MATCH,DIRECT'], nodes: nodes, groups: groups));
      expect(error, contains('node-a (shadowsocks): unknown method: unknown'));
      expect(error, await importError(withoutRules(nodes: nodes, groups: groups)));
    });

    test('有一个能用的节点：照常导入', () async {
      final result = await import(
        ['MATCH,DIRECT'],
        nodes: '${nodes.split('\n').take(2).join('\n')}\n',
        groups: groups,
      );
      expectDefaultOutbound(result, '主组', reason: '有代理节点');
    });
  });

  group('按源地址匹配的参数', () {
    test('带 src 的 IP 规则跳过，不当作目的地址', () async {
      const skipped = [
        'IP-CIDR,192.0.2.0/24,DIRECT,src',
        'IP-CIDR6,2001:db8::/32,DIRECT, src ',
        'GEOIP,CN,DIRECT,src',
        'GEOIP,LAN,DIRECT,no-resolve,src',
        'AND,((IP-CIDR,192.0.2.0/24,src),(NETWORK,TCP)),DIRECT',
        'OR,((NETWORK,TCP),(GEOIP,CN,no-resolve,src)),DIRECT',
      ];
      final result = await import([...skipped, 'MATCH,主组']);
      expect(
        [for (final rule in result.clashRules!.skipped) '${rule.rule} ${rule.reason.name}'],
        [for (final rule in skipped) '${rule.trim()} unsupportedType'],
        reason: '源地址规则没有跳过',
      );
      // 源地址规则不管网站走哪里，跳过它不用接上模板的国内外分流
      expect(afterModes(result.singBox), [quicReject, matchRule('主组')]);
    });

    test('只有 no-resolve、大小写不同的参数：照常按目的地址', () async {
      final result = await import([
        'IP-CIDR,192.0.2.0/24,DIRECT,no-resolve',
        'IP-CIDR,198.51.100.0/24,DIRECT,SRC',
        'AND,((IP-CIDR,203.0.113.0/24,no-resolve),(NETWORK,TCP)),DIRECT',
        'MATCH,主组',
      ]);
      expect(result.clashRules!.skipped, isEmpty);
      final rules = afterModes(result.singBox);
      expect(rules.first['ip_cidr'], ['192.0.2.0/24', '198.51.100.0/24']);
      expect((rules[1]['rules'] as List).first, {
        'ip_cidr': ['203.0.113.0/24'],
      });
    });
  });

  group('小写 direct', () {
    const direct =
        '  - {name: direct, type: trojan, server: 192.0.2.3, port: 443, password: pw, sni: example.com}\n';

    test('节点名是 direct：规则、MATCH 和没转换的组都指到这个节点，DIRECT 仍是直连', () async {
      for (final (extra, renamed) in [
        ('', 'direct 2'),
        // 「direct 2」已被占用
        (direct.replaceFirst('name: direct', 'name: direct 2'), 'direct 3'),
      ]) {
        final result = await import(
          [
            'DOMAIN,a.example.com,direct',
            'DOMAIN,b.example.com,DIRECT',
            'DOMAIN,c.example.com,备用',
            'MATCH,direct',
          ],
          nodes: '$nodes$direct$extra',
          groups: '''
proxy-groups:
  - {name: 主组, type: select, proxies: [备用, DIRECT, direct, node-a]}
  - {name: 备用, type: relay, proxies: [direct, node-a]}
''',
        );
        expect(
          [for (final rule in afterModes(result.singBox)) ?rule['outbound']],
          [renamed, 'direct', renamed, renamed],
          reason: '名为 direct 的节点被当成直连',
        );
        expect(membersOf(result.singBox)['主组'], [renamed, 'direct', 'node-a']);
        expectValidGroups(result.singBox);
      }
    });

    test('没有名为 direct 的节点或组：规则按去向不存在跳过', () async {
      final result = await import(['DOMAIN,a.example.com,direct', 'MATCH,主组']);
      expect(
        [for (final rule in result.clashRules!.skipped) rule.reason],
        [ClashRuleSkipReason.targetNotFound],
        reason: '指到了补入的直连出站',
      );
      expect(afterModes(result.singBox), [quicReject, matchRule('主组')]);
    });

    test('名为 direct 的没转换的组：用它的第一个成员', () async {
      final result = await import(
        ['DOMAIN,a.example.com,direct', 'MATCH,主组'],
        groups: '''
proxy-groups:
  - {name: 主组, type: select, proxies: [direct, DIRECT, node-a]}
  - {name: direct, type: relay, proxies: [node-b, node-a]}
''',
      );
      expect(afterModes(result.singBox).first['outbound'], 'node-b', reason: '组被当成直连');
      expect(membersOf(result.singBox)['主组'], ['node-b', 'direct', 'node-a']);
    });

    test('名为 direct 的组：改名，不和补入的直连重名；规则和别的组指到它', () async {
      for (final (reason, backup, members) in [
        ('成员都能用', '', '[node-a, node-b, DIRECT]'),
        ('成员里有没转换的组', '  - {name: 备用, type: relay, proxies: [node-a]}\n', '[备用, node-b, DIRECT]'),
        (
          '新名字已被占用',
          '  - {name: direct 2, type: select, proxies: [node-b]}\n',
          '[node-a, node-b, DIRECT]',
        ),
      ]) {
        final renamed = reason == '新名字已被占用' ? 'direct 3' : 'direct 2';
        final result = await import(
          ['DOMAIN,a.example.com,direct', 'DOMAIN,b.example.com,DIRECT', 'MATCH,主组'],
          groups:
              '''
proxy-groups:
  - {name: 主组, type: select, proxies: [direct, DIRECT, node-a]}
  - {name: direct, type: select, proxies: $members}
$backup''',
        );
        expectValidGroups(result.singBox);
        final groups = membersOf(result.singBox);
        expect(groups['主组'], [renamed, 'direct', 'node-a'], reason: reason);
        expect(groups[renamed], ['node-a', 'node-b', 'direct'], reason: reason);
        expect(
          [for (final rule in afterModes(result.singBox)) ?rule['outbound']],
          [renamed, 'direct', '主组'],
          reason: reason,
        );
      }
    });

    test('重名的节点：规则指到保留原名的第一个，分组里都能选', () async {
      final result = await import(
        ['DOMAIN,a.example.com,node-a', 'MATCH,主组'],
        nodes: nodes.replaceAll('node-b', 'node-a'),
        groups: '''
proxy-groups:
  - {name: 主组, type: select, proxies: [DIRECT, node-a]}
  - {name: 视频, type: select, proxies: [node-a]}
''',
      );
      expect(afterModes(result.singBox).first['outbound'], 'node-a');
      expect(membersOf(result.singBox)['主组'], ['direct', 'node-a', 'node-a 2']);
      expect(membersOf(result.singBox)['视频'], ['node-a', 'node-a 2']);
    });
  });

  group('没能导入的节点和组', () {
    const lost =
        '  - {name: node-x, type: ssr, server: 192.0.2.9, port: 443, password: pw, cipher: aes-256-cfb, obfs: plain, protocol: origin}\n';

    test('默认成员没能导入、下一个是直连或拦截：默认选第一个走代理的成员', () async {
      for (final builtin in ['DIRECT', 'REJECT']) {
        final result = await import(
          ['MATCH,主组'],
          nodes: '$nodes$lost',
          groups:
              '''
proxy-groups:
  - {name: 主组, type: select, proxies: [node-x, $builtin, 国内, 上层, node-a]}
  - {name: 上层, type: select, proxies: [没有的组, $builtin, node-b]}
  - {name: 国内, type: select, proxies: [DIRECT, node-a]}
''',
        );
        final outbounds = byTag(result.singBox);
        final tag = builtin == 'DIRECT' ? 'direct' : 'REJECT';
        expect(outbounds['上层']['outbounds'], [tag, 'node-b'], reason: '成员照样都能选');
        expect(outbounds['上层']['default'], 'node-b');
        expect(outbounds['主组']['outbounds'], [tag, '国内', '上层', 'node-a']);
        expect(outbounds['主组']['default'], '上层');
        expect(outbounds['国内']['default'], isNull, reason: '订阅就是默认直连');
        expect(result.singBox.route.final_, '主组');
      }
    });

    test('只剩直连：这个组不留，也不当成直连', () async {
      final result = await import(
        [
          'DOMAIN,a.example.com,专线',
          'DOMAIN,b.example.com,备用',
          'DOMAIN,c.example.com,视频',
          'MATCH,主组',
        ],
        nodes: '$nodes$lost',
        groups: '''
proxy-groups:
  - {name: 主组, type: select, proxies: [专线, node-a]}
  - {name: 专线, type: select, proxies: [node-x, DIRECT]}
  - {name: 备用, type: relay, proxies: [node-x, DIRECT]}
  - {name: 视频, type: select, proxies: [node-b, DIRECT]}
''',
      );
      expect(membersOf(result.singBox).keys, unorderedEquals(['主组', '视频']));
      expect(membersOf(result.singBox)['主组'], ['node-a']);
      expect(
        [for (final rule in result.clashRules!.skipped) (rule.rule, rule.reason)],
        [
          ('DOMAIN,a.example.com,专线', ClashRuleSkipReason.targetNotFound),
          ('DOMAIN,b.example.com,备用', ClashRuleSkipReason.targetNotFound),
        ],
      );
      expect(afterModes(result.singBox).first['domain'], ['c.example.com']);
    });

    test('规则的去向没能导入、MATCH 又是直连：整份不用', () async {
      for (final rules in [
        ['DOMAIN-SUFFIX,a.example.com,专线', 'DOMAIN,b.example.com,视频', 'MATCH,DIRECT'],
        ['RULE-SET,gfw,专线', 'DOMAIN,b.example.com,视频', 'MATCH,DIRECT'],
        ['SUB-RULE,(NETWORK,tcp),sub1', 'DOMAIN,b.example.com,视频', 'MATCH,DIRECT'],
      ]) {
        final result = await import(rules, nodes: '$nodes$lost');
        expect(result.clashRules!.applied, isFalse, reason: '$rules');
      }
      // 没匹配到的走代理：跳过的规则也还是走代理，其余的照用
      final proxied = await import([
        'DOMAIN-SUFFIX,a.example.com,专线',
        'DOMAIN,b.example.com,视频',
        'MATCH,主组',
      ]);
      expect(proxied.clashRules!.applied, isTrue);
      // 写法不对的规则不说明它要走代理
      final invalid = await import(['DST-PORT,abc,主组', 'DOMAIN,b.example.com,视频', 'MATCH,DIRECT']);
      expect(invalid.clashRules!.applied, isTrue);
    });
  });

  test('直连、拦截写成节点：和 DIRECT、REJECT 一样', () async {
    final result = await import(
      ['DOMAIN,a.example.com,直连', 'DOMAIN,b.example.com,拦截', 'GEOIP,CN,国内', 'MATCH,主组'],
      nodes: '$nodes  - {name: 直连, type: direct}\n  - {name: 拦截, type: reject}\n',
      groups: '''
proxy-groups:
  - {name: 主组, type: select, proxies: [自动, node-a, 直连]}
  - {name: 自动, type: url-test, proxies: [node-a, node-b, 直连]}
  - {name: 国内, type: select, proxies: [直连, 主组]}
''',
    );
    expect(result.clashRules!.skipped, isEmpty);
    final rules = afterModes(result.singBox);
    expect(rules[0]['outbound'], 'direct');
    expect(rules[1]['action'], 'reject');
    expect(membersOf(result.singBox)['国内'], ['direct', '主组']);
    expect(membersOf(result.singBox)['主组'], ['自动', 'node-a', 'direct']);
    expect(membersOf(result.singBox)['自动'], ['node-a', 'node-b']);
  });

  group('节点不支持 UDP', () {
    final tcpNodes = nodes.replaceAll(', udp: true', '');
    const rules = [
      'DOMAIN,a.example.com,主组',
      'DOMAIN,b.example.com,国内',
      'AND,((DOMAIN,c.example.com),(DST-PORT,443)),node-a',
      'MATCH,主组',
    ];

    test('走代理的规则只管 TCP，UDP 接着比后面的规则，QUIC 由模板的规则拦下', () async {
      final result = await import(rules, nodes: tcpNodes);
      final converted = afterModes(result.singBox);
      expect(converted[0], {
        'domain': ['a.example.com'],
        'network': ['tcp'],
        'action': 'route',
        'outbound': '主组',
      });
      expect(converted[1].containsKey('network'), isFalse, reason: '默认直连的不限');
      expect(converted[2], {
        'type': 'logical',
        'mode': 'and',
        'rules': [
          {
            'network': ['tcp'],
          },
          {
            'type': 'logical',
            'mode': 'and',
            'rules': [
              {
                'domain': ['c.example.com'],
              },
              {
                'port': [443],
              },
            ],
          },
        ],
        'action': 'route',
        'outbound': 'node-a',
      });
      expect(converted.skip(3), [quicReject, matchRule('主组')]);
    });

    test('组里有支持 UDP 的节点：不限', () async {
      final result = await import(rules, nodes: nodes.replaceFirst(', udp: true', ''));
      final converted = afterModes(result.singBox);
      expect(converted[0].containsKey('network'), isFalse);
      expect(converted[2]['rules'][0]['network'], ['tcp'], reason: 'node-a 自己不支持');
    });
  });

  test('有规则集没转：只接回模板的直连规则，Google 域名仍照订阅的 MATCH 走', () async {
    final result = await import(['RULE-SET,ads,REJECT', 'MATCH,视频']);
    expect(
      afterModes(result.singBox).where((rule) => rule['outbound'] == result.singBox.route.final_),
      isEmpty,
    );
    expect(afterModes(result.singBox).where((rule) => rule['outbound'] == 'direct'), isNotEmpty);
  });

  test('走代理的规则集没转：在后面的国内规则之前接回模板的 Google 域名规则，内置的国内域名不会先命中', () async {
    final google = isA<Map<String, dynamic>>()
        .having((rule) => rule['mode'], 'mode', 'and')
        .having(
          (rule) => rule['rules']?[0]['domain_suffix'],
          'domain_suffix',
          contains('dl.google.com'),
        )
        // 只管内置国内域名里有的，其他 Google 域名照订阅的规则走
        .having((rule) => rule['rules']?[1], '国内域名', {
          'rule_set': ['geosite-cn'],
        })
        .having((rule) => rule['outbound'], 'outbound', '视频');
    Map<String, dynamic> domain(String name, String outbound) => {
      'domain': [name],
      'action': 'route',
      'outbound': outbound,
    };
    for (final skipped in ['RULE-SET,google,视频', 'GEOSITE,google,视频', 'RULE-SET,google,没有的组']) {
      final result = await import([
        'DOMAIN,a.example.com,主组',
        skipped,
        'RULE-SET,gfw,主组',
        'DOMAIN,b.example.com,主组',
        'GEOIP,CN,国内',
        'MATCH,视频',
      ]);
      expect(afterModes(result.singBox).take(4), [
        domain('a.example.com', '主组'),
        domain('b.example.com', '主组'),
        google,
        {
          'rule_set': ['geoip-cn', 'geosite-cn'],
          'action': 'route',
          'outbound': '国内',
        },
      ], reason: skipped);
      expect(result.clashRules!.routeRules, 4);
    }

    // cn 后缀能盖住 services.googleapis.cn；组合规则里的国内条件不算，它只管一部分流量
    final suffix = await import([
      'RULE-SET,gfw,主组',
      'AND,((NETWORK,UDP),(NOT,((GEOIP,CN)))),REJECT',
      'DOMAIN-SUFFIX,cn,国内',
      'GEOIP,CN,国内',
      'MATCH,视频',
    ]);
    expect(afterModes(suffix.singBox).first['type'], 'logical');
    expect(afterModes(suffix.singBox)[1], google);

    // 国内规则不并进前一条：订阅先写明的 Google 域名还是先比
    for (final china in ['DOMAIN-SUFFIX,cn,国内', 'GEOIP,CN,国内']) {
      final explicit = await import([
        'RULE-SET,gfw,主组',
        'DOMAIN,dl.google.com,国内',
        china,
        'MATCH,视频',
      ]);
      expect(afterModes(explicit.singBox).take(2), [domain('dl.google.com', '国内'), google]);
    }

    // 没有国内规则时，排在模板的国内直连之前
    final last = await import(['RULE-SET,gfw,主组', 'DOMAIN,www.google.com,主组', 'MATCH,视频']);
    expect(afterModes(last.singBox).take(2), [domain('www.google.com', '主组'), google]);
    expect(afterModes(last.singBox)[2]['outbound'], 'direct');

    final direct = await import(['RULE-SET,cn,国内', 'GEOIP,CN,国内', 'MATCH,视频']);
    expect(afterModes(direct.singBox), isNot(contains(google)), reason: '没转的是直连规则');
  });

  test('接回的 Google 域名规则：MATCH 的去向不支持 UDP 时只管 TCP', () async {
    const tcpNode =
        '  - {name: node-t, type: trojan, server: 192.0.2.9, port: 443, password: pw}\n';
    const noUdp = '  - {name: 禁用, type: select, disable-udp: true, proxies: [node-a, node-b]}\n';
    for (final (match, network) in [
      ('node-t', ['tcp']),
      ('禁用', ['tcp']),
      ('视频', null),
    ]) {
      final result = await import(
        ['RULE-SET,google,主组', 'MATCH,$match'],
        nodes: '$nodes$tcpNode',
        groups: '$groups$noUdp',
      );
      final google = afterModes(result.singBox).first;
      expect(google['rules'][0]['domain_suffix'], contains('dl.google.com'));
      expect(google['outbound'], match);
      expect(google['rules'][0]['network'], network, reason: match);
    }
    // 没写 MATCH：去向是默认出站
    final noMatch = await import([
      'RULE-SET,google,主组',
    ], nodes: nodes.replaceAll(', udp: true', ''));
    expect(afterModes(noMatch.singBox).first['rules'][0]['network'], ['tcp']);
  });

  test('GEOIP,CN 带 no-resolve：不比域名', () async {
    final result = await import(['GEOIP,CN,国内,no-resolve', 'GEOIP,CN,国内', 'MATCH,主组']);
    expect(
      [for (final rule in afterModes(result.singBox).take(2)) rule['rule_set']],
      [
        ['geoip-cn'],
        ['geoip-cn', 'geosite-cn'],
      ],
    );
  });

  group('组合规则里的大范围条件', () {
    const combined = [
      'AND,((NETWORK,TCP),(RULE-SET,gfw)),主组',
      'OR,((DOMAIN,a.example.com),(RULE-SET,gfw)),主组',
      'NOT,((RULE-SET,cn)),主组',
      'AND,((RULE-SET,gfw(1)),(NETWORK,TCP)),主组',
      'AND,((NETWORK,TCP),(OR,((DOMAIN,a.example.com),(RULE-SET,gfw)))),主组',
      'AND,((NETWORK,TCP),(GEOSITE,gfw)),主组',
      'AND,((PROCESS-NAME,example.exe),(RULE-SET,gfw)),主组',
      'AND,((PROCESS-NAME,example.exe),(NOT,(( rule-set , cn , no-resolve )))),主组',
    ];

    test('走代理的没转、MATCH 又是直连：整份不用', () async {
      final without = await withoutRules();
      for (final rule in combined) {
        final result = await import([rule, 'MATCH,DIRECT']);
        expect(result.clashRules!.applied, isFalse, reason: '走代理的流量变成直连：$rule');
        expect(jsonEncode(result.singBox.toJson()), jsonEncode(without.toJson()), reason: rule);
      }
    });

    test('MATCH 走代理：规则照用，模板的国内外分流接在后面；记录原文和第一个转不了的原因', () async {
      for (final rule in combined) {
        final result = await import([rule, 'MATCH,主组']);
        expect(result.clashRules!.applied, isTrue, reason: rule);
        expect(
          afterModes(result.singBox).map((rule) => rule['rule_set']),
          contains(equals(['geoip-cn', 'geosite-cn'])),
          reason: '没有接上模板的国内外分流：$rule',
        );
        final skipped = result.clashRules!.skipped.single;
        expect(skipped.rule, rule);
        expect(
          skipped.reason,
          rule.contains('PROCESS-NAME') || rule.contains('GEOSITE')
              ? ClashRuleSkipReason.unsupportedType
              : ClashRuleSkipReason.ruleSet,
          reason: rule,
        );
      }
    });

    test('条件里没有大范围的类型：只跳过这一条', () async {
      final result = await import([
        'AND,((NETWORK,TCP),(PROCESS-NAME,example.exe)),主组',
        'MATCH,DIRECT',
      ]);
      expect(result.clashRules!.applied, isTrue);
      expect(result.clashRules!.skipped, hasLength(1));
      expect(afterModes(result.singBox), [matchRule('direct')]);
    });
  });

  test('规则不用、按没有规则再转换时失败：导入失败，不留第一次转换的配置', () async {
    const groups = '''
proxy-groups:
  - {name: 广告, type: select, proxies: [REJECT, DIRECT]}
  - {name: auto, type: url-test, proxies: [inner, node-a]}
  - {name: inner, type: url-test, proxies: [node-a, node-b]}
''';
    // 规则能用时这份订阅能导入：失败的是第二次转换
    expect((await import(['MATCH,DIRECT'], groups: groups)).clashRules!.applied, isTrue);
    final error = await importError(
      import(['RULE-SET,gfw,node-a', 'MATCH,DIRECT'], groups: groups),
    );
    expect(error, await importError(withoutRules(groups: groups)), reason: '用了第一次转换的配置');
    expect(error, contains('Bad state: No element'));
  });

  test('规则不用、再转换成功：跳过的节点只记一次', () async {
    final result = await import(
      ['RULE-SET,gfw,主组', 'MATCH,DIRECT'],
      nodes:
          '$nodes  - {name: node-c, type: ss, server: 192.0.2.3, port: 443, cipher: unknown, password: pw}\n',
    );
    expect(result.clashRules!.applied, isFalse);
    expect(result.skipped.map((node) => node.tag), ['node-c']);
  });

  group('分组互相引用', () {
    Future<Map<String, List<String>>> imported(String groups) async {
      final result = await import([
        'DOMAIN,a.example.com,A',
        'MATCH,主组',
      ], groups: 'proxy-groups:\n  - {name: 主组, type: select, proxies: [node-a, node-b]}\n$groups');
      expectValidGroups(result.singBox);
      expectDefaultOutbound(result, '主组', reason: groups);
      return membersOf(result.singBox)..remove('主组');
    }

    test('只有彼此、只有自己的组删掉', () async {
      expect(
        await imported('''
  - {name: A, type: select, proxies: [B]}
  - {name: B, type: select, proxies: [A]}
'''),
        isEmpty,
      );
      expect(await imported('  - {name: A, type: select, proxies: [A]}\n'), isEmpty);
    });

    test('还有别的成员的组留着那些成员', () async {
      expect(
        await imported('''
  - {name: A, type: select, proxies: [B]}
  - {name: B, type: select, proxies: [A, node-a]}
'''),
        {
          'A': ['B'],
          'B': ['node-a'],
        },
      );
      expect(
        await imported('''
  - {name: B, type: select, proxies: [A, node-a]}
  - {name: A, type: select, proxies: [B]}
'''),
        {
          'B': ['node-a'],
        },
      );
    });

    test('不是默认成员的引用、和测速组一起成环的引用也去掉', () async {
      expect(
        await imported('''
  - {name: A, type: select, proxies: [node-a, B]}
  - {name: B, type: select, proxies: [A, node-b]}
'''),
        {
          'A': ['node-a', 'B'],
          'B': ['node-b'],
        },
      );
      expect(
        await imported('''
  - {name: A, type: select, proxies: [自动, node-a]}
  - {name: 自动, type: url-test, proxies: [A, node-b]}
'''),
        {
          'A': ['自动', 'node-a'],
          '自动': ['node-b'],
        },
      );
    });

    test('经过没转换的组绕回自己：取它的下一个成员', () async {
      expect(
        await imported('''
  - {name: A, type: select, proxies: [备用]}
  - {name: 备用, type: relay, proxies: [A, node-a]}
'''),
        {
          'A': ['node-a'],
        },
        reason: '绕回自己的组没有留下能用的成员',
      );
      expect(
        await imported('''
  - {name: A, type: select, proxies: [备用, DIRECT]}
  - {name: 备用, type: relay, proxies: [B, node-a]}
  - {name: B, type: select, proxies: [A, node-b]}
'''),
        {
          'A': ['B', 'direct'],
          'B': ['node-b'],
        },
      );
    });

    test('两个组共用一个组不算：成员都留着', () async {
      expect(
        await imported('''
  - {name: A, type: select, proxies: [B, C]}
  - {name: B, type: select, proxies: [C, node-a]}
  - {name: C, type: select, proxies: [node-a, node-b]}
'''),
        {
          'A': ['B', 'C'],
          'B': ['C', 'node-a'],
          'C': ['node-a', 'node-b'],
        },
      );
    });
  });

  group('名字是 REJECT', () {
    final rejectNode = nodes.replaceAll('node-b', 'REJECT');

    test('节点：改名，仍能选；REJECT 是拦截', () async {
      for (final member in ['REJECT', 'REJECT-DROP']) {
        final result = await import(
          ['DOMAIN,a.example.com,REJECT', 'MATCH,主组'],
          nodes: rejectNode,
          groups:
              '''
proxy-groups:
  - {name: 主组, type: select, proxies: [node-a, $member]}
  - {name: 自动, type: url-test, proxies: [node-a, REJECT]}
''',
        );
        final tags = tagsOf(result.singBox);
        expect(tags.toSet().length, tags.length, reason: '出站标签重复：$tags');
        expect(tags, contains('REJECT 2'));
        expect(membersOf(result.singBox), {
          '主组': ['node-a', 'REJECT', if (member == 'REJECT') 'REJECT 2'],
          '自动': ['node-a', 'REJECT 2'],
        });
        expect(byTag(result.singBox)['REJECT']['type'], 'block');
        expect(afterModes(result.singBox).first, {
          'domain': ['a.example.com'],
          'action': 'reject',
        });
      }
    });

    test('分组：不补拦截出站', () async {
      final result = await import(
        ['DOMAIN,a.example.com,REJECT', 'MATCH,主组'],
        groups: '''
proxy-groups:
  - {name: 主组, type: select, proxies: [node-a, REJECT]}
  - {name: REJECT, type: select, proxies: [node-a, node-b]}
''',
      );
      final tags = tagsOf(result.singBox);
      expect(tags.toSet().length, tags.length, reason: '出站标签重复：$tags');
      expect(afterModes(result.singBox).first['action'], 'reject');
    });

    test('没写规则：节点保留原名', () async {
      final singBox = await withoutRules(
        nodes: rejectNode,
        groups: 'proxy-groups:\n  - {name: 主组, type: select, proxies: [node-a, REJECT]}\n',
      );
      expect(membersOf(singBox)['主组'], ['node-a', 'REJECT']);
      expect(byTag(singBox)['REJECT']['type'], 'trojan');
    });
  });

  group('去向字段的位置', () {
    test('MATCH 取第二段，后面的参数不看', () async {
      final result = await import([
        'DOMAIN,a.example.com,主组,no-resolve',
        'MATCH, DIRECT ,no-resolve',
      ]);
      expect(result.clashRules!.skipped, isEmpty, reason: 'MATCH 的参数被当成去向');
      expect(afterModes(result.singBox).first['outbound'], '主组');
      expect(afterModes(result.singBox).last, matchRule('direct'));
    });

    test('MATCH 没写去向：跳过，没匹配到的走默认出站', () async {
      for (final match in ['MATCH', 'MATCH,']) {
        final result = await import(['DOMAIN,a.example.com,DIRECT', match]);
        expect(result.clashRules!.skipped.single.rule, match);
        expect(afterModes(result.singBox).last, quicReject);
        expectDefaultOutbound(result, '主组', reason: match);
      }
    });

    test('组合规则的去向是最后一段，前面正好是一对括号；否则写法不对', () async {
      const malformed = [
        'AND,((NETWORK,TCP))junk,REJECT',
        'AND,((NETWORK,TCP)),junk,REJECT',
        'AND,((NETWORK,TCP)),主组,no-resolve',
        'AND,((NETWORK,TCP))',
        'AND,((NETWORK,TCP),(AND,((NETWORK,TCP))junk)),REJECT',
      ];
      final result = await import([...malformed, 'MATCH,主组']);
      expect(
        [for (final rule in result.clashRules!.skipped) '${rule.rule} ${rule.reason.name}'],
        [for (final rule in malformed) '$rule invalidValue'],
        reason: '格式错误的组合规则生效了',
      );
      expect(afterModes(result.singBox), [quicReject, matchRule('主组')]);
    });

    test('去向的名字里有括号、条件里有多余的空格：照常转换', () async {
      final result = await import([
        'AND, ( (NETWORK,TCP) , ( DST-PORT , 443 ) ) , 主组(备) ',
        'MATCH,DIRECT',
      ], groups: 'proxy-groups:\n  - {name: 主组(备), type: select, proxies: [node-a, node-b]}\n');
      expect(result.clashRules!.skipped, isEmpty);
      expect(afterModes(result.singBox).first, {
        'type': 'logical',
        'mode': 'and',
        'rules': [
          {
            'network': ['tcp'],
          },
          {
            'port': [443],
          },
        ],
        'action': 'route',
        'outbound': '主组(备)',
      });
    });
  });

  test('域名后缀以点开头：匹配不到任何域名，跳过；域名关键字照转', () async {
    const skipped = [
      'DOMAIN-SUFFIX,.example.com,DIRECT',
      'AND,((DOMAIN-SUFFIX,.example.com),(NETWORK,TCP)),DIRECT',
    ];
    final result = await import([
      ...skipped,
      'DOMAIN-SUFFIX,example.net,DIRECT',
      'DOMAIN-KEYWORD,.example.,DIRECT',
      'MATCH,主组',
    ]);
    expect(
      [for (final rule in result.clashRules!.skipped) '${rule.rule} ${rule.reason.name}'],
      [for (final rule in skipped) '$rule invalidValue'],
      reason: '以点开头的后缀生效了',
    );
    expect(afterModes(result.singBox).first, {
      'domain_suffix': ['example.net'],
      'domain_keyword': ['.example.'],
      'action': 'route',
      'outbound': 'direct',
    });
  });

  group('端口和网段前缀的写法', () {
    test('倒序的范围、方括号、空段按 mihomo 的读法', () async {
      for (final (value, port, range) in [
        ('8100-8000', null, ['8000:8100']),
        ('[443]', [443], null),
        ('[8000-8100]', null, ['8000:8100']),
        ('80//443', [80, 443], null),
        ('/0080/', [80], null),
        ('0-65535', null, ['0:65535']),
      ]) {
        final result = await import([
          'DST-PORT,$value,DIRECT',
          'AND,((NETWORK,TCP),(DST-PORT,$value)),DIRECT',
          'MATCH,主组',
        ]);
        expect(result.clashRules!.skipped, isEmpty, reason: '合法的端口写法被跳过：$value');
        final rules = afterModes(result.singBox);
        for (final rule in [rules[0], (rules[1]['rules'] as List).last as Map]) {
          expect(rule['port'], port, reason: value);
          expect(rule['port_range'], range, reason: value);
        }
      }
    });

    test('不是十进制数字、超出范围：跳过', () async {
      const conditions = [
        'DST-PORT,0x50',
        'DST-PORT,+80',
        'DST-PORT,80-0x1bb',
        'DST-PORT,0x50-443',
        'DST-PORT,65536',
        'DST-PORT,80-65536',
        'DST-PORT,80-',
        'DST-PORT,80-90-100',
        'DST-PORT,//',
        'DST-PORT,[]',
        'IP-CIDR,192.0.2.0/0x18',
        'IP-CIDR,192.0.2.0/+24',
        'IP-CIDR,192.0.2.0/024',
        'IP-CIDR,192.0.2.0/33',
        'IP-CIDR6,2001:db8::/0x20',
        'IP-CIDR6,2001:db8::/+32',
        'IP-CIDR6,2001:db8::/032',
        'IP-CIDR6,2001:db8::/129',
      ];
      final rules = [
        for (final condition in conditions) ...[
          '$condition,DIRECT',
          'AND,((NETWORK,TCP),($condition)),DIRECT',
        ],
      ];
      final result = await import([...rules, 'MATCH,主组']);
      expect(
        [for (final rule in result.clashRules!.skipped) '${rule.rule} ${rule.reason.name}'],
        [for (final rule in rules) '$rule invalidValue'],
        reason: '不合法的数字写法生效了',
      );
    });

    test('边界上的前缀照转', () async {
      final result = await import([
        'IP-CIDR,0.0.0.0/0,DIRECT',
        'IP-CIDR,192.0.2.1/32,DIRECT',
        'IP-CIDR6,2001:db8::1/128,DIRECT',
        'MATCH,主组',
      ]);
      expect(afterModes(result.singBox).first['ip_cidr'], [
        '0.0.0.0/0',
        '192.0.2.1/32',
        '2001:db8::1/128',
      ]);
    });
  });

  /// 用 [groups] 导入；节点另外有 node-t（不支持 UDP）和 node-x（类型导入不了）。
  Future<SingBoxImportResult> importGroups(
    List<String> rules,
    List<String> groups, {
    String extraNodes = '',
  }) => import(
    rules,
    nodes:
        '$nodes'
        '  - {name: node-t, type: trojan, server: 192.0.2.8, port: 443, password: pw, sni: example.com}\n'
        '  - {name: node-x, type: ssr, server: 192.0.2.9, port: 443, password: pw, cipher: aes-256-cfb, obfs: plain, protocol: origin}\n'
        '$extraNodes',
    groups: ['proxy-groups:', for (final group in groups) '  - {$group}', ''].join('\n'),
  );
  const mainGroup = 'name: 主组, type: select, proxies: [node-a, node-b]';

  group('前面的成员没能导入，后面是默认不走代理的组', () {
    const rule = 'DOMAIN,a.example.com,专线';

    test('去向是 select 分组或没转换的组：取默认走代理的成员，没有就当作没能导入', () async {
      for (final (type, members, outbound) in [
        ('select', '[node-x, 国内]', null),
        ('relay', '[node-x, 国内]', null),
        ('relay', '[node-x, 国内, node-b]', 'node-b'),
        ('relay', '[node-x, 内层]', 'node-b'),
        ('relay', '[国内, node-b]', '国内'),
      ]) {
        for (final builtin in ['DIRECT', 'REJECT']) {
          final result = await importGroups(
            [rule, 'MATCH,DIRECT'],
            [
              mainGroup,
              'name: 国内, type: select, proxies: [$builtin, node-a]',
              'name: 内层, type: relay, proxies: [没有的节点, 国内, node-b]',
              'name: 专线, type: $type, proxies: $members',
            ],
          );
          final reason = '顺延到了默认不走代理的组：$type $members $builtin';
          expect(result.clashRules!.applied, outbound != null, reason: reason);
          if (outbound == null) {
            expect(result.clashRules!.skipped.single.reason, ClashRuleSkipReason.targetNotFound);
          } else {
            expect(afterModes(result.singBox).first['outbound'], outbound, reason: reason);
          }
        }
      }
    });

    test('没转换的组作 select 分组的成员：换成默认走代理的成员，默认不顺延到直连', () async {
      for (final (first, china) in [
        ('[node-x, 国内, node-b]', '[DIRECT, node-a]'),
        ('[node-x, 国内]', '[DIRECT, node-a]'),
        // 子组自己的第一个成员也没能导入
        ('[node-x, 国内]', '[node-x, node-a]'),
      ]) {
        final result = await importGroups(
          ['MATCH,外层'],
          [
            'name: 外层, type: select, proxies: [专线, DIRECT, node-b]',
            'name: 专线, type: relay, proxies: $first',
            'name: 国内, type: select, proxies: $china',
          ],
        );
        expectDefaultOutbound(result, '外层', reason: '$first $china');
        expectValidGroups(result.singBox);
      }
    });
  });

  test('走代理的规则没能转换：MATCH 是拦截时其余的规则照用，直连时整份不用', () async {
    for (final (lost, target, applied) in [
      ('RULE-SET,gfw,主组', 'REJECT', true),
      ('RULE-SET,gfw,主组', 'REJECT-DROP', true),
      ('RULE-SET,gfw,主组', '广告', true),
      ('DOMAIN,b.example.com,没有的组', '只拦截', true),
      ('RULE-SET,gfw,主组', '国内', false),
      ('RULE-SET,gfw,主组', '自动', false),
    ]) {
      final result = await importGroups(
        [lost, 'DOMAIN,ads.example.com,REJECT', 'MATCH,$target'],
        [
          mainGroup,
          'name: 广告, type: select, proxies: [REJECT, DIRECT]',
          'name: 只拦截, type: select, proxies: [REJECT]',
          'name: 国内, type: select, proxies: [DIRECT, node-a]',
          'name: 自动, type: url-test, proxies: [node-a, 国内]',
        ],
      );
      expect(result.clashRules!.applied, applied, reason: '规则该不该用判断错了：$target');
      if (!applied) continue;
      final rules = afterModes(result.singBox);
      expect(rules.first['domain'], ['ads.example.com']);
      expect(rules.last['network'], ['tcp', 'udp']);
      expect(rules.last['outbound'], target == '广告' ? '广告' : null);
      expect(rules, isNot(contains(equals(quicReject))));
      // 订阅只放行写明的：不接回模板的国内直连
      expect(rules.where((rule) => rule['outbound'] == 'direct'), isEmpty, reason: target);
    }
  });

  group('组写了 disable-udp', () {
    test('指到它的规则只管 TCP，后面的规则不变', () async {
      for (final (type, members, outbound) in [
        ('select', '[node-a]', '游戏'),
        ('select', '[DIRECT, node-a]', '游戏'),
        ('url-test', '[node-a, node-b]', '游戏'),
        ('relay', '[node-a, node-b]', 'node-a'),
        ('select', '[DIRECT]', 'direct'),
      ]) {
        final result = await importGroups(
          ['DOMAIN,a.example.com,游戏', 'NETWORK,UDP,REJECT', 'MATCH,主组'],
          [mainGroup, 'name: 游戏, type: $type, disable-udp: true, proxies: $members'],
        );
        final rules = afterModes(result.singBox);
        expect(rules.first, {
          'domain': ['a.example.com'],
          'network': ['tcp'],
          'action': 'route',
          'outbound': outbound,
        }, reason: 'UDP 走了不让走 UDP 的组：$type $members');
        expect(rules[1]['network'], ['udp']);
        expect(rules.last, matchRule('主组'));
      }
    });

    test('只管 TCP 的规则互相合并，不和不限的合并；没写、写 false 的不限', () async {
      final result = await importGroups(
        [
          'DOMAIN,a.example.com,游戏',
          'DOMAIN-SUFFIX,b.example.com,游戏',
          'DOMAIN,c.example.com,node-a',
          'DOMAIN,d.example.com,视频',
          'DOMAIN,e.example.com,node-t',
          'DOMAIN,f.example.com,node-t',
          'NETWORK,TCP,游戏',
          'MATCH,主组',
        ],
        [
          mainGroup,
          'name: 游戏, type: relay, disable-udp: true, proxies: [node-a]',
          'name: 视频, type: select, disable-udp: false, proxies: [node-a]',
        ],
      );
      final rules = afterModes(result.singBox);
      expect(
        [for (final rule in rules.take(4)) '${rule['domain']} ${rule['network']}'],
        [
          '[a.example.com] [tcp]',
          '[c.example.com] null',
          '[d.example.com] null',
          '[e.example.com, f.example.com] [tcp]',
        ],
      );
      expect(rules.first['domain_suffix'], ['b.example.com']);
      const tcp = {
        'network': ['tcp'],
      };
      expect(rules[4]['rules'], [tcp, tcp]);
    });
  });

  test('MATCH 的去向收不了 UDP、默认出站支持：MATCH 只管 TCP；其余情况都管', () async {
    const others = [
      'name: 游戏, type: select, disable-udp: true, proxies: [node-a, node-b]',
      'name: 慢, type: select, proxies: [node-t, DIRECT]',
      'name: 国内, type: select, disable-udp: true, proxies: [DIRECT, node-a]',
    ];
    const slowMain = 'name: 主组, type: select, proxies: [node-t]';
    for (final (main, target, networks) in [
      (mainGroup, 'node-t', ['tcp']),
      (mainGroup, '慢', ['tcp']),
      (mainGroup, '游戏', ['tcp']),
      (slowMain, 'node-t', ['tcp', 'udp']),
      (mainGroup, 'DIRECT', ['tcp', 'udp']),
      (mainGroup, '国内', ['tcp', 'udp']),
      (mainGroup, 'REJECT', ['tcp', 'udp']),
    ]) {
      final result = await importGroups(['MATCH,$target'], [main, ...others]);
      expect(afterModes(result.singBox).last['network'], networks, reason: 'UDP 的去向不对：$target');
      expectDefaultOutbound(result, '主组', reason: target);
    }
  });

  test('select 分组写了 default-selected：默认选它；没能导入时改选走代理的成员', () async {
    for (final (type, selected, members, expected) in [
      ('select', 'node-a', '[DIRECT, node-a]', 'node-a'),
      ('select', 'DIRECT', '[node-a, DIRECT]', 'direct'),
      ('select', '备用', '[DIRECT, 备用, node-a]', 'node-b'),
      ('select', 'node-x', '[DIRECT, node-x, node-b]', 'node-b'),
      ('select', '没有的节点', '[DIRECT, node-a]', 'direct'),
      ('relay', 'node-a', '[node-b, node-a]', null),
    ]) {
      final result = await importGroups(
        ['DOMAIN,a.example.com,节点', 'MATCH,主组'],
        [
          mainGroup,
          'name: 节点, type: $type, default-selected: $selected, proxies: $members',
          'name: 备用, type: relay, proxies: [node-b]',
        ],
      );
      final group = byTag(result.singBox)['节点'];
      expect(
        group?['default'] ?? group?['outbounds'].first,
        expected,
        reason: '默认选中的不是订阅写的：$selected',
      );
      if (group == null) expect(afterModes(result.singBox).first['outbound'], 'node-b');
    }
  });

  test('组和组同名留第一个，组和节点同名留节点：标签不重复', () async {
    const node =
        '  - {name: 视频, type: trojan, server: 192.0.2.3, port: 443, password: pw, sni: example.com}\n';
    for (final (extraNodes, type, members) in [
      ('', 'selector', ['node-a']),
      (node, 'trojan', null),
    ]) {
      final result = await importGroups(
        ['DOMAIN,a.example.com,视频', 'MATCH,主组'],
        [
          'name: 主组, type: select, proxies: [node-a, 视频]',
          'name: 视频, type: select, proxies: [node-a]',
          if (extraNodes.isEmpty) 'name: 视频, type: select, proxies: [node-a, node-b]',
        ],
        extraNodes: extraNodes,
      );
      expectValidGroups(result.singBox);
      expect(byTag(result.singBox)['视频']['type'], type);
      expect(membersOf(result.singBox)['视频'], members);
      expect(afterModes(result.singBox).first['outbound'], '视频');
    }
  });

  test('名字是空的组和节点：不生成去向为空的规则', () async {
    for (final (extraNodes, groups) in [
      ('', ["name: '', type: select, proxies: [node-a]"]),
      (
        "  - {name: '', type: trojan, server: 192.0.2.3, port: 443, password: pw, sni: example.com}\n",
        <String>[],
      ),
    ]) {
      final result = await importGroups(
        ['DOMAIN,a.example.com,备用', 'MATCH,'],
        [mainGroup, "name: 备用, type: relay, proxies: ['', node-a]", ...groups],
        extraNodes: extraNodes,
      );
      final rules = afterModes(result.singBox);
      expect(rules.first['outbound'], 'node-a', reason: '规则的去向是空的');
      expect(rules.map((rule) => rule['outbound']), isNot(contains('')), reason: '规则的去向是空的');
    }
  });

  test('没有规则的订阅和 Base64 订阅：不给出规则结果，路由仍是模板的', () async {
    final clash = await SingBoxConfigProvider.provideDetailed('$nodes$groups');
    expect(clash.clashRules, isNull);
    expect(byTag(clash.singBox)['主组']['outbounds'], ['自动', 'node-a', 'node-b']);
    expect(byTag(clash.singBox).keys, isNot(contains('REJECT')));
    final links = base64Encode(
      utf8.encode(
        'trojan://pw@192.0.2.1:443?sni=example.com#node-a\n'
        'trojan://pw@192.0.2.2:443?sni=example.com#node-b',
      ),
    );
    expect((await SingBoxConfigProvider.provideDetailed(links)).clashRules, isNull);
  });

  test('转出的配置符合 sing-box 的配置规范', () async {
    final result = await import([
      'AND,((NETWORK,UDP),(DST-PORT,443)),REJECT',
      'OR,((DOMAIN,a.example.com),(GEOIP,CN)),REJECT-DROP',
      'DOMAIN-SUFFIX,example.com,广告',
      'DST-PORT,8000-8100,DIRECT',
      'GEOIP,CN,DIRECT',
      'MATCH,兜底',
    ]);
    final validator = await SingBoxSchemaValidator.instance();
    expect(validator.validateSync(result.singBox.toJson()).map((e) => e.toErrorString()), isEmpty);
  });
}
