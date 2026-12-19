import 'package:flutter_sing_box/flutter_sing_box.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yaml/yaml.dart';

/// Clash 订阅里 `dns.nameserver-policy` 的常见写法，以及 url-test 分组的转换。
void main() {
  const proxies = '''
proxies:
  - {name: node-a, type: trojan, server: a.example.com, port: 443, password: pw, sni: a.example.com}
  - {name: node-b, type: trojan, server: b.example.com, port: 443, password: pw, sni: b.example.com}
''';
  const groups = '''
proxy-groups:
  - {name: 节点选择, type: select, proxies: [node-a, node-b]}
''';

  (List<Outbound>, DNS?) provide(String yaml) => ClashProvider.provide(loadYaml(yaml) as YamlMap);

  List<Map<String, dynamic>> serversOf(DNS? dns) => [
    for (final server in dns?.servers ?? <DNSServer>[]) server.toJson(),
  ];

  /// 策略生成的 route 规则：按服务器 tag 找到对应的匹配条件。
  Map<String, dynamic> routeRuleFor(DNS? dns, String serverTag) => dns!.rules!
      .map((rule) => rule.toJson())
      .firstWhere((rule) => rule['action'] == 'route' && rule['server'] == serverTag);

  group('nameserver-policy 的值', () {
    test('值是单个字符串（mihomo 文档的写法）：导入成功，按 UDP 服务器处理', () {
      final (_, dns) = provide('''
dns:
  nameserver-policy:
    '+.corp.example.com': '192.0.2.53'
$proxies$groups''');

      final servers = serversOf(dns);
      expect(servers, hasLength(1));
      expect(servers.single['type'], 'udp');
      expect(servers.single['server'], '192.0.2.53');
      expect(routeRuleFor(dns, servers.single['tag'] as String)['domain_suffix'], [
        'corp.example.com',
      ]);
    });

    test('不带协议前缀的地址按 UDP 处理，带端口时端口保留', () {
      final (_, dns) = provide('''
dns:
  nameserver-policy:
    'a.example.com': ['192.0.2.53']
    'b.example.com': ['192.0.2.54:5353']
$proxies$groups''');

      final servers = serversOf(dns);
      expect(servers.map((server) => server['type']), everyElement('udp'));
      expect(servers.map((server) => server['server']), ['192.0.2.53', '192.0.2.54']);
      expect(servers.last['server_port'], 5353);
      expect(
        servers.first.containsKey('server_port'),
        isFalse,
        reason: '没写端口时不写 server_port，用内核默认的 53',
      );
    });

    test('带协议前缀的写法不变', () {
      final (_, dns) = provide('''
dns:
  nameserver-policy:
    'a.example.com': 'https://dns.example.com/dns-query'
    'b.example.com': ['tls://192.0.2.53']
$proxies$groups''');

      expect(serversOf(dns).map((server) => server['type']), ['https', 'tls']);
    });

    test('没有对应转换的写法（如 dhcp、system）：这一条策略跳过，其余照常', () {
      final (outbounds, dns) = provide('''
dns:
  nameserver-policy:
    'a.example.com': 'dhcp://en0'
    'b.example.com': 'system'
    'c.example.com': '192.0.2.53'
$proxies$groups''');

      final servers = serversOf(dns);
      expect(servers, hasLength(1));
      expect(servers.single['server'], '192.0.2.53');
      expect(outbounds.map((outbound) => outbound.tag), ['节点选择', 'node-a', 'node-b']);
    });
  });

  group('nameserver-policy 的值（续）', () {
    test('列表里第一个服务器没有对应转换时用后面第一个能转换的', () {
      final (_, dns) = provide('''
dns:
  nameserver-policy:
    '+.corp.example.com': ['system', 'dhcp://en0', '192.0.2.53', '192.0.2.54']
$proxies$groups''');

      final servers = serversOf(dns);
      expect(servers, hasLength(1));
      expect(servers.single['server'], '192.0.2.53');
    });

    test('带协议前缀但没有主机的写法跳过，不写出空地址的服务器', () {
      final (_, dns) = provide('''
dns:
  nameserver-policy:
    'a.example.com': 'tls://:853'
    'b.example.com': 'https:///dns-query'
    'c.example.com': '192.0.2.53'
$proxies$groups''');

      final servers = serversOf(dns);
      expect(servers, hasLength(1));
      expect(servers.single['server'], '192.0.2.53');
    });
  });

  group('nameserver-policy 的键', () {
    test('geosite: / rule-set: 开头的键跳过，不会变成匹配不到任何域名的关键字', () {
      final (_, dns) = provide('''
dns:
  nameserver-policy:
    'geosite:cn': '192.0.2.53'
    'rule-set:corp': '192.0.2.54'
    '+.corp.example.com': '192.0.2.55'
$proxies$groups''');

      final servers = serversOf(dns);
      expect(servers.map((server) => server['server']), ['192.0.2.55']);
      final rules = dns!.rules!.map((rule) => rule.toJson()).toList();
      expect(rules.where((rule) => rule.containsKey('domain_keyword')), isEmpty);
    });

    test('含前缀的逗号键整条跳过：后面的分类名不会变成域名关键字', () {
      final (_, dns) = provide('''
dns:
  nameserver-policy:
    'geosite:cn,private,apple': '192.0.2.53'
    'geosite:private,cn': '192.0.2.54'
    'rule-set:corp,internal': '192.0.2.55'
    '+.a.example.com,b.example.com,geosite:private': '192.0.2.56'
    '+.corp.example.com': '192.0.2.57'
$proxies$groups''');

      expect(serversOf(dns).map((server) => server['server']).toList(), [
        '192.0.2.57',
      ], reason: '含前缀的键整条跳过，不生成这些策略的服务器');
      final rules = dns!.rules!.map((rule) => rule.toJson()).toList();
      expect(rules.where((rule) => rule.containsKey('domain_keyword')), isEmpty);
    });

    test('不含前缀的逗号键仍按逗号拆成多个域名', () {
      final (_, dns) = provide('''
dns:
  nameserver-policy:
    '+.a.example.com,b.example.com': '192.0.2.53'
$proxies$groups''');

      final rule = routeRuleFor(dns, serversOf(dns).single['tag'] as String);
      expect(rule['domain_suffix'], ['a.example.com']);
      expect(rule['domain'], ['b.example.com']);
      expect(rule.containsKey('domain_keyword'), isFalse);
    });

    test('以 ^ 开头的正则键整条写进 domain_regex，含逗号或冒号也不拆开', () {
      const withComma = r'^node[0-9]{1,3}\.example\.com$';
      const withColon = r'^(?:a|b)\.example\.com$';
      const withBoth = r'^(?:c|d)[0-9]{1,2}\.example\.com$';
      final (_, dns) = provide('''
dns:
  nameserver-policy:
    '$withComma': '192.0.2.53'
    '$withColon': '192.0.2.54'
    '$withBoth': '192.0.2.55'
$proxies$groups''');

      final servers = {
        for (final server in serversOf(dns)) server['server']: server['tag'] as String,
      };
      final regexOf = {
        for (final entry in servers.entries)
          entry.key: routeRuleFor(dns, entry.value)['domain_regex'],
      };
      expect(regexOf, {
        '192.0.2.53': [withComma],
        '192.0.2.54': [withColon],
        '192.0.2.55': [withBoth],
      });
      final rules = dns!.rules!.map((rule) => rule.toJson()).toList();
      expect(rules.where((rule) => rule.containsKey('domain_keyword')), isEmpty);
    });

    test('所有策略都跳过时不生成 DNS 段', () {
      final (_, dns) = provide('''
dns:
  nameserver-policy:
    'geosite:cn': '192.0.2.53'
$proxies$groups''');

      expect(dns, isNull);
    });
  });

  group('nameserver-policy 的键（末尾的点）', () {
    test('只有点或通配前缀的段跳过，不会变成空的 domain_suffix（内核拒收空项）', () {
      final (_, dns) = provide('''
dns:
  nameserver-policy:
    '..': '192.0.2.53'
    '+..,*..': '192.0.2.54'
    'example.com.': '192.0.2.55'
    'a.example.com,+.': '192.0.2.56'
    'b.example.com, *.': '192.0.2.57'
    'c.example.com,.': '192.0.2.58'
    ' +. ': '192.0.2.59'
$proxies$groups''');

      final rules = dns!.rules!.map((rule) => rule.toJson()).toList();
      for (final rule in rules) {
        for (final field in ['domain', 'domain_suffix', 'domain_keyword']) {
          expect((rule[field] as List?) ?? [], isNot(contains('')), reason: '$field 里有空项：$rule');
        }
      }
      List<Object?> domainsOf(String field) => [
        for (final rule in rules) ...?(rule[field] as List?),
      ];
      expect(
        domainsOf('domain'),
        containsAll(['example.com', 'a.example.com', 'b.example.com', 'c.example.com']),
      );
      expect(serversOf(dns).map((server) => server['server']).toList(), [
        '192.0.2.55',
        '192.0.2.56',
        '192.0.2.57',
        '192.0.2.58',
      ], reason: '没有域名字符的键整条跳过，不生成这些策略的服务器');
    });

    test('所有键都没有域名字符时不生成 DNS 段', () {
      final (_, dns) = provide('''
dns:
  nameserver-policy:
    '..': '192.0.2.53'
    '+..,*..': '192.0.2.54'
    ' +. ': '192.0.2.59'
$proxies$groups''');

      expect(dns, isNull);
    });
  });

  group('节点地址用策略 DNS 解析', () {
    test('只有节点域名等于策略域名、或是它的子域时才用策略 DNS，不按子串匹配', () {
      final (outbounds, dns) = provide('''
dns:
  nameserver-policy:
    '+.cn': '192.0.2.53'
proxies:
  - {name: node-a, type: trojan, server: a.example.cn, port: 443, password: pw, sni: a.example.cn}
  - {name: node-b, type: trojan, server: node.cn-hk.example.org, port: 443, password: pw, sni: b.example.com}
$groups''');

      Object? resolverOf(String tag) =>
          (outbounds.firstWhere((outbound) => outbound.tag == tag) as DialerFields).domainResolver;
      final policyServer = serversOf(dns).single['tag'];
      expect(resolverOf('node-a'), policyServer);
      expect(resolverOf('node-b'), isNull);
    });

    test('节点地址或策略域名末尾带根域的点时照样匹配', () {
      final (outbounds, dns) = provide('''
dns:
  nameserver-policy:
    '+.example.cn': '192.0.2.53'
    '+.example.org.': '192.0.2.54'
proxies:
  - {name: node-a, type: trojan, server: a.example.cn., port: 443, password: pw, sni: a.example.cn}
  - {name: node-b, type: trojan, server: b.example.org, port: 443, password: pw, sni: b.example.org}
$groups''');

      Object? resolverOf(String tag) =>
          (outbounds.firstWhere((outbound) => outbound.tag == tag) as DialerFields).domainResolver;
      expect(resolverOf('node-a'), isNotNull);
      expect(resolverOf('node-b'), isNotNull);
      // 策略键末尾的点也不写进规则：内核按不带点的域名匹配
      expect(routeRuleFor(dns, resolverOf('node-b') as String)['domain_suffix'], ['example.org']);
    });
  });

  group('url-test 分组', () {
    UrltestOutbound urltest(String group) {
      final (outbounds, _) = provide('''
$proxies
proxy-groups:
  - $group
''');
      return outbounds.whereType<UrltestOutbound>().single;
    }

    test('换节点时不断开已有连接（sing-box 的默认值）', () {
      final group = urltest(
        '{name: 自动选择, type: url-test, url: "https://www.gstatic.com/generate_204", interval: 300, proxies: [node-a, node-b]}',
      );

      expect(group.interruptExistConnections, isNot(isTrue));
    });

    test('订阅写的 tolerance 透传；没写时用 50', () {
      expect(
        urltest(
          '{name: 自动选择, type: url-test, url: "https://www.gstatic.com/generate_204", interval: 300, tolerance: 150, proxies: [node-a, node-b]}',
        ).tolerance,
        150,
      );
      expect(
        urltest(
          '{name: 自动选择, type: url-test, url: "https://www.gstatic.com/generate_204", interval: 300, proxies: [node-a, node-b]}',
        ).tolerance,
        50,
      );
    });

    test('interval 不足一分钟时按秒写，不会变成 0', () {
      expect(
        urltest(
          '{name: 自动选择, type: url-test, url: "https://www.gstatic.com/generate_204", interval: 30, proxies: [node-a, node-b]}',
        ).interval,
        '30s',
      );
      expect(
        urltest(
          '{name: 自动选择, type: url-test, url: "https://www.gstatic.com/generate_204", interval: 300, proxies: [node-a, node-b]}',
        ).interval,
        '5m',
      );
    });

    int? toleranceOf(String value) => urltest(
      '{name: 自动选择, type: url-test, url: "https://www.gstatic.com/generate_204", tolerance: $value, proxies: [node-a, node-b]}',
    ).tolerance;

    test('tolerance 写成字符串或布尔值时照常导入：数字字符串按数值，其余按没写（50）', () {
      expect(toleranceOf('"150"'), 150);
      expect(toleranceOf(' " 120 " '), 120);
      expect(toleranceOf('false'), 50);
      expect(toleranceOf('"fast"'), 50);
      expect(toleranceOf('~'), 50);
      expect(toleranceOf('150'), 150);
      expect(toleranceOf('150.0'), 150);
      expect(toleranceOf('.inf'), 50);
      expect(toleranceOf('.nan'), 50);
    });

    test('tolerance 超出 0..65535 时按没写（50），边界值原样', () {
      expect(toleranceOf('-1'), 50);
      expect(toleranceOf('65536'), 50);
      expect(toleranceOf('"70000"'), 50);
      expect(toleranceOf('-0.5'), 50);
      expect(toleranceOf('65535.9'), 50);
      expect(toleranceOf('0'), 0);
      expect(toleranceOf('65535'), 65535);
    });

    UrltestOutbound withInterval(String interval) => urltest(
      '{name: 自动选择, type: url-test, url: "https://www.gstatic.com/generate_204", $interval proxies: [node-a, node-b]}',
    );

    test('interval 超过 1800 秒时 idle_timeout 与 interval 相同，不超过时不写', () {
      final cases = {
        'interval: 1801,': ('1801s', '1801s'),
        'interval: 3600,': ('60m', '60m'),
        'interval: 1800,': ('30m', null),
        'interval: 90,': ('90s', null),
        '': ('3m', null),
      };
      for (final MapEntry(key: interval, value: (expectedInterval, expectedIdle))
          in cases.entries) {
        final group = withInterval(interval);
        expect(
          (group.interval, group.idleTimeout),
          (expectedInterval, expectedIdle),
          reason: '订阅写 "$interval"',
        );
      }
    });

    test('interval 写成带引号的数字时照常导入，其他写法按没写（3m）', () {
      expect(withInterval('interval: "300",').interval, '5m');
      expect(withInterval('interval: " 90 ",').interval, '90s');
      expect(withInterval('interval: "fast",').interval, '3m');
      expect(withInterval('interval: .inf,').interval, '3m');
    });

    test('interval 为 0 或负数时按没写（3m），也不写 idle_timeout', () {
      for (final interval in ['interval: -30,', 'interval: 0,', 'interval: -3600,']) {
        final group = withInterval(interval);
        expect((group.interval, group.idleTimeout), ('3m', null), reason: '订阅写 "$interval"');
      }
    });
  });
}
