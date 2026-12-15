import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_sing_box/flutter_sing_box.dart';
import 'package:flutter_sing_box/src/core/provider/sing_box_legacy_upgrader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yaml/yaml.dart';

/// 内核不认的节点：导入时跳过并记下原因，其余节点照常可用。
///
/// 期望值按 sing-box 1.14.9 `check` 的实际结果写：内核加载配置时遇到第一个
/// 出错的出站就拒收整份配置，报错只带出站下标，不带节点名。
void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler('flutter/assets', (ByteData? message) async {
      final key = utf8.decode(message!.buffer.asUint8List());
      final file = File(key.replaceFirst(RegExp(r'^packages/[^/]+/'), ''));
      if (!file.existsSync()) return null;
      return ByteData.view(Uint8List.fromList(file.readAsBytesSync()).buffer);
    });
  });

  const uuid = '2b6f3c2e-1d4a-4f6b-9c2d-0a1b2c3d4e5f';
  final key16 = base64.encode(List.filled(16, 97));
  final key32 = base64.encode(List.filled(32, 97));
  final realityKey = 'm' * 43;

  Map<String, dynamic> ss(String method, [String? password]) => {
    'type': 'shadowsocks',
    'tag': 'ss',
    'server': '192.0.2.1',
    'server_port': 443,
    'method': method,
    'password': ?password,
  };

  Map<String, dynamic> vless(Map<String, dynamic> tls, {String? flow}) => {
    'type': 'vless',
    'tag': 'vl',
    'server': '192.0.2.1',
    'server_port': 443,
    'uuid': uuid,
    'flow': ?flow,
    'tls': tls,
  };

  Map<String, dynamic> reality({String? publicKey, String shortId = 'ab', bool utls = true}) => {
    'enabled': true,
    'server_name': 'example.com',
    if (utls) 'utls': {'enabled': true, 'fingerprint': 'chrome'},
    'reality': {'enabled': true, 'public_key': publicKey ?? realityKey, 'short_id': shortId},
  };

  String? reason(Map<String, dynamic> outbound) => OutboundValidator.rejectReason(outbound);

  group('OutboundValidator.rejectReason：内核会拒收的写法', () {
    test('shadowsocks：内核认的 method 放行，认不出的（区分大小写）拒收', () {
      for (final method in [
        'none', 'aes-128-gcm', 'aes-256-gcm', 'chacha20-ietf-poly1305',
        'xchacha20-ietf-poly1305', 'aes-128-cfb', 'rc4-md5', 'chacha20-ietf', 'xchacha20',
      ]) {
        expect(reason(ss(method, 'pw')), isNull, reason: method);
      }
      for (final method in ['chacha20-poly1305', 'AES-128-GCM', 'plain', 'chacha20']) {
        expect(reason(ss(method, 'pw')), isNotNull, reason: method);
      }
    });

    test('shadowsocks：除 none 以外密码不能为空', () {
      expect(reason(ss('none')), isNull);
      expect(reason(ss('aes-128-gcm')), isNotNull);
      expect(reason(ss('aes-128-gcm', '')), isNotNull);
    });

    test('shadowsocks 2022：密钥要是带填充的标准 base64，长度与算法对应', () {
      expect(reason(ss('2022-blake3-aes-128-gcm', key16)), isNull);
      expect(reason(ss('2022-blake3-aes-256-gcm', key32)), isNull);
      expect(reason(ss('2022-blake3-chacha20-poly1305', key32)), isNull);
      expect(reason(ss('2022-blake3-aes-128-gcm', '$key16:$key16')), isNull,
          reason: 'AES 算法可以写多段密钥');

      expect(reason(ss('2022-blake3-aes-128-gcm', 'not-a-key')), isNotNull);
      expect(reason(ss('2022-blake3-aes-128-gcm', key32)), isNotNull, reason: '长度不对');
      expect(reason(ss('2022-blake3-aes-256-gcm', key16)), isNotNull, reason: '长度不对');
      expect(reason(ss('2022-blake3-aes-128-gcm', key16.replaceAll('=', ''))), isNotNull,
          reason: '不带填充');
      expect(reason(ss('2022-blake3-aes-256-gcm', base64Url.encode(List.filled(32, 255)))),
          isNotNull, reason: 'URL 字母表');
      expect(reason(ss('2022-blake3-chacha20-poly1305', '$key32:$key32')), isNotNull,
          reason: 'chacha20 只能有一段密钥');
      expect(reason(ss('2022-blake3-aes-128-gcm', '$key16:')), isNotNull, reason: '空的一段');
    });

    test('shadowsocks 2022：填充前的未使用位不为零时不抛异常，按字符数算解码长度', () {
      final key = '${'A' * 21}B==';
      String? Function() check(String method) => () => reason(ss(method, key));
      expect(check('2022-blake3-aes-128-gcm'), returnsNormally);
      expect(check('2022-blake3-aes-128-gcm')(), isNull, reason: '解码长度 16');
      expect(check('2022-blake3-aes-256-gcm')(), 'bad key length, required 32, got 16');
    });

    test('vless：flow 只能为空或 xtls-rprx-vision', () {
      final tls = {'enabled': true, 'server_name': 'example.com'};
      expect(reason(vless(tls)), isNull);
      expect(reason(vless(tls, flow: 'xtls-rprx-vision')), isNull);
      expect(reason(vless(tls, flow: 'xtls-rprx-direct')), isNotNull);
    });

    test('vmess：security 认不出（区分大小写）时拒收', () {
      Map<String, dynamic> vmess(String? security) => {
        'type': 'vmess', 'tag': 'vm', 'server': '192.0.2.1', 'server_port': 443,
        'uuid': uuid, 'security': ?security,
      };
      for (final security in [null, '', 'auto', 'none', 'zero', 'aes-128-cfb', 'aes-128-gcm', 'chacha20-poly1305']) {
        expect(reason(vmess(security)), isNull, reason: '$security');
      }
      expect(reason(vmess('AUTO')), isNotNull);
    });

    test('tuic：uuid 要是合法 UUID，拥塞控制算法区分大小写', () {
      Map<String, dynamic> tuic(String id, [String? congestion]) => {
        'type': 'tuic', 'tag': 'tu', 'server': '192.0.2.1', 'server_port': 443,
        'uuid': id, 'congestion_control': ?congestion,
        'tls': {'enabled': true, 'server_name': 'example.com'},
      };
      final hex = uuid.replaceAll('-', '');
      for (final id in [uuid, hex, '{$uuid}', '{$hex}', 'urn:uuid:$uuid', 'urn:uuid:$hex', uuid.toUpperCase()]) {
        expect(reason(tuic(id)), isNull, reason: id);
      }
      // urn:uuid: 前缀区分大小写
      for (final id in ['abc', 'URN:UUID:$uuid', 'urn:uuid:{$uuid}', '{urn:uuid:$uuid}']) {
        expect(reason(tuic(id)), isNotNull, reason: id);
      }
      expect(reason(tuic(uuid, 'bbr')), isNull);
      expect(reason(tuic(uuid, 'BBR')), isNotNull);
    });

    test('reality：要开 uTLS，public_key 是 32 字节的 RawURL base64，short_id 是不超过 16 位的偶数长度十六进制', () {
      expect(reason(vless(reality())), isNull);
      expect(reason(vless(reality(shortId: ''))), isNull);
      expect(reason(vless(reality(shortId: 'abcdef0123456789'))), isNull);

      expect(reason(vless(reality(utls: false))), isNotNull, reason: '没开 uTLS');
      expect(reason(vless(reality(publicKey: 'bad'))), isNotNull);
      expect(reason(vless(reality(publicKey: base64.encode(List.filled(32, 1))))), isNotNull,
          reason: '标准 base64 带填充');
      expect(reason(vless(reality(shortId: 'abc'))), isNotNull, reason: '奇数长度');
      expect(reason(vless(reality(shortId: 'xy'))), isNotNull, reason: '不是十六进制');
      expect(reason(vless(reality(shortId: 'abcdef0123456789ab'))), isNotNull,
          reason: '超过 16 位：sing-box 1.14.9 会直接崩溃');
    });

    test('reality 没启用、或 TLS 没启用时不检查 reality 字段', () {
      expect(reason(vless({'enabled': true, 'reality': {'enabled': false, 'public_key': 'bad'}})), isNull);
      expect(reason(vless({'enabled': false, 'reality': {'enabled': true, 'public_key': 'bad'}})), isNull);
    });

    test('uTLS 指纹认不出（区分大小写）时拒收；uTLS 没启用时不检查', () {
      Map<String, dynamic> trojan(Map<String, dynamic> utls) => {
        'type': 'trojan', 'tag': 'tj', 'server': '192.0.2.1', 'server_port': 443, 'password': 'pw',
        'tls': {'enabled': true, 'server_name': 'example.com', 'utls': utls},
      };
      for (final fingerprint in ['', 'chrome', 'firefox', 'safari', 'ios', 'android', 'edge', '360', 'qq', 'random', 'randomized', 'chrome_pq']) {
        expect(reason(trojan({'enabled': true, 'fingerprint': fingerprint})), isNull, reason: fingerprint);
      }
      expect(reason(trojan({'enabled': true, 'fingerprint': 'Chrome'})), isNotNull);
      expect(reason(trojan({'enabled': true, 'fingerprint': 'none'})), isNotNull);
      expect(reason(trojan({'enabled': false, 'fingerprint': 'bogus'})), isNull);
    });

    test('生成模型不输出 tls 的类型不检查 tls 字段，输出 tls 的类型照旧检查', () {
      const badTls = {'enabled': true, 'utls': {'enabled': true, 'fingerprint': 'none'}};
      expect(reason({...ss('aes-128-gcm', 'pw'), 'tls': badTls}), isNull,
          reason: 'shadowsocks 的 tls 字段不进最终配置');
      expect(
        reason({'type': 'trojan', 'tag': 'tj', 'server': '192.0.2.1', 'server_port': 443, 'password': 'pw', 'tls': badTls}),
        isNotNull,
      );
    });

    test('分组和其他类型不检查', () {
      expect(reason({'type': 'selector', 'tag': 'proxy', 'outbounds': ['a']}), isNull);
      expect(reason({'type': 'direct', 'tag': 'direct'}), isNull);
    });
  });

  group('导入订阅时跳过坏节点', () {
    String b64(List<String> lines) => base64.encode(utf8.encode(lines.join('\n')));
    final badSs = 'ss://${base64Url.encode(utf8.encode('2022-blake3-aes-128-gcm:bad-key'))}@192.0.2.3:443#node-bad';

    test('Base64 订阅：坏节点被跳过，分组里也不再引用它，跳过列表带名字和原因', () async {
      final result = await SingBoxConfigProvider.provideWithSkipped(b64([
        'trojan://pw@192.0.2.1:443?sni=example.com#node-a',
        badSs,
        'trojan://pw@192.0.2.2:443?sni=example.com#node-b',
      ]));

      final tags = result.singBox.outbounds.map((outbound) => outbound.tag).toList();
      expect(tags, containsAll(['node-a', 'node-b']));
      expect(tags, isNot(contains('node-bad')));
      final json = jsonEncode(result.singBox.toJson());
      expect(json, isNot(contains('node-bad')));
      expect(result.skipped.map((skipped) => skipped.tag), ['node-bad']);
      expect(result.skipped.single.type, 'shadowsocks');
      expect(result.skipped.single.reason, isNotEmpty);
    });

    test('Clash 订阅：坏节点被跳过，分组里也不再引用它', () async {
      final result = await SingBoxConfigProvider.provideWithSkipped('''
proxies:
  - {name: node-a, type: trojan, server: 192.0.2.1, port: 443, password: pw, sni: example.com}
  - {name: node-bad, type: ss, server: 192.0.2.3, port: 443, cipher: 2022-blake3-aes-128-gcm, password: bad-key}
  - {name: node-b, type: trojan, server: 192.0.2.2, port: 443, password: pw, sni: example.com}
proxy-groups:
  - {name: 节点选择, type: select, proxies: [node-a, node-bad, node-b]}
''');

      expect(jsonEncode(result.singBox.toJson()), isNot(contains('node-bad')));
      expect(result.singBox.outbounds.map((outbound) => outbound.tag), containsAll(['node-a', 'node-b']));
      expect(result.skipped.map((skipped) => skipped.tag), ['node-bad']);
    });

    test('没有坏节点时跳过列表为空，provide 的结果不变', () async {
      final data = b64([
        'trojan://pw@192.0.2.1:443?sni=example.com#node-a',
        'trojan://pw@192.0.2.2:443?sni=example.com#node-b',
      ]);
      final result = await SingBoxConfigProvider.provideWithSkipped(data);
      expect(result.skipped, isEmpty);
      final json = result.singBox.toJson();
      final outbounds = {for (final outbound in json['outbounds'] as List) outbound['tag']: outbound};
      expect(outbounds.keys, containsAll(['node-a', 'node-b']));
      expect(outbounds['proxy']['outbounds'], ['Auto', 'node-a', 'node-b']);
      expect(outbounds['Auto']['outbounds'], ['node-a', 'node-b']);
      expect(json['route']['final'], 'proxy');
      expect(jsonEncode(json), jsonEncode((await SingBoxConfigProvider.provide(data)).toJson()));
    });

    group('原生 sing-box 配置（主路径，不换成模板）', () {
      Map<String, dynamic> trojan(String tag, {String? detour}) => {
        'type': 'trojan', 'tag': tag, 'server': '192.0.2.1', 'server_port': 443, 'password': 'pw',
        'detour': ?detour,
        'tls': {'enabled': true, 'server_name': 'example.com'},
      };
      /// 以内置模板为底的完整配置（主路径要求 SingBox.fromJson 能直接解析）。
      Map<String, dynamic> config({String ssKey = 'bad-key'}) {
        final template = jsonDecode(
          File('assets/configs/singbox_config_template.json').readAsStringSync(),
        ) as Map<String, dynamic>;
        (template['dns']['servers'] as List)
            .add({'type': 'https', 'tag': 'remote-node', 'server': '1.1.1.1', 'detour': 'node-bad'});
        template['outbounds'] = [
          {'type': 'selector', 'tag': 'proxy', 'outbounds': ['auto', 'node-a', 'node-bad', 'only-bad'], 'default': 'node-bad'},
          {'type': 'urltest', 'tag': 'auto', 'outbounds': ['node-a', 'node-bad', 'node-b']},
          {'type': 'selector', 'tag': 'only-bad', 'outbounds': ['node-bad']},
          trojan('node-a'),
          {...ss('2022-blake3-aes-128-gcm', ssKey), 'tag': 'node-bad'},
          trojan('node-b'),
          trojan('node-chained', detour: 'node-bad'),
          {'type': 'direct', 'tag': 'direct'},
        ];
        (template['route']['rules'] as List).insert(0, {'domain_suffix': ['example.org'], 'outbound': 'node-bad'});
        template['route']['final'] = 'node-bad';
        return template;
      }

      test('坏节点和经它转发的节点被跳过，分组、默认项、路由、DNS 里的引用都清理掉，其余原样保留', () async {
        final result = await SingBoxConfigProvider.provideWithSkipped(config());
        final json = result.singBox.toJson();

        expect(result.skipped.map((skipped) => skipped.tag), ['node-bad', 'node-chained']);
        expect(jsonEncode(json), isNot(contains('node-bad')));
        expect(jsonEncode(json), isNot(contains('node-chained')));

        final outbounds = {for (final outbound in json['outbounds'] as List) outbound['tag']: outbound};
        expect(outbounds.keys, ['proxy', 'auto', 'node-a', 'node-b', 'direct'],
            reason: '只剩坏节点的分组一起去掉');
        expect(outbounds['proxy']['outbounds'], ['auto', 'node-a']);
        expect(outbounds['proxy'].containsKey('default'), isFalse);
        expect(outbounds['auto']['outbounds'], ['node-a', 'node-b']);

        final route = json['route'] as Map;
        final rules = route['rules'] as List;
        expect(rules.length, (config()['route']['rules'] as List).length, reason: '规则一条不少');
        expect(rules.first['outbound'], 'proxy', reason: '指向坏节点的规则改经第一个分组，不落到后面的规则或直连');
        expect(route['final'], 'proxy', reason: 'final 指向坏节点时改经第一个分组');

        final remote = (json['dns']['servers'] as List).firstWhere((server) => server['tag'] == 'remote-node');
        expect(remote['detour'], 'proxy', reason: '原来经坏节点查询的 DNS 改经第一个分组，不改成直连');
      });

      Map<String, dynamic> remoteServer(SingBox singBox) => (singBox.toJson()['dns']['servers'] as List)
          .firstWhere((server) => server['tag'] == 'remote-node') as Map<String, dynamic>;

      /// 去掉输入里指向 [tag] 的规则（换掉 outbounds 后，模板规则指向的 proxy 已不存在）。
      void dropRulesTo(Map<String, dynamic> input, String tag) =>
          (input['route']['rules'] as List).removeWhere((rule) => rule['outbound'] == tag);

      /// 输出里 route.final、规则的 outbound、DNS 服务器与出站的 detour、分组成员都指向存在的出站或 endpoint。
      void expectNoDanglingReference(Map<String, dynamic> json) {
        final tags = {
          for (final outbound in json['outbounds'] as List) outbound['tag'],
          for (final endpoint in (json['endpoints'] as List?) ?? const []) endpoint['tag'],
        };
        final route = json['route'] as Map;
        if (route.containsKey('final')) expect(tags, contains(route['final']), reason: 'route.final');
        for (final rule in route['rules'] as List) {
          if (rule['outbound'] != null) expect(tags, contains(rule['outbound']), reason: '$rule');
        }
        for (final server in json['dns']['servers'] as List) {
          if (server['detour'] != null) expect(tags, contains(server['detour']), reason: '$server');
        }
        for (final outbound in json['outbounds'] as List) {
          if (outbound['detour'] != null) expect(tags, contains(outbound['detour']), reason: '$outbound');
          for (final member in (outbound['outbounds'] as List?) ?? const []) {
            expect(tags, contains(member), reason: '$outbound');
          }
        }
      }

      test('DNS 改经的出站：route.final 是 direct（空的或带字段的）时不用它，改经第一个分组', () async {
        for (final direct in [
          {'type': 'direct', 'tag': 'direct'},
          {'type': 'direct', 'tag': 'direct', 'domain_strategy': 'prefer_ipv4'},
          {'type': 'direct', 'tag': 'direct', 'bind_interface': 'eth0'},
        ]) {
          final input = config();
          final outbounds = input['outbounds'] as List;
          outbounds[outbounds.length - 1] = direct;
          input['route']['final'] = 'direct';
          final result = await SingBoxConfigProvider.provideWithSkipped(input);
          expect(remoteServer(result.singBox)['detour'], 'proxy', reason: '$direct');
        }
      });

      test('DNS 改经的出站：final 被去掉且没有分组时改经存活的代理节点，不改成直连', () async {
        final input = config();
        input['outbounds'] = [
          {'type': 'direct', 'tag': 'direct'},
          {'type': 'block', 'tag': 'block'},
          {...ss('2022-blake3-aes-128-gcm', 'bad-key'), 'tag': 'node-bad'},
          trojan('node-a'),
        ];
        dropRulesTo(input, 'proxy');
        final result = await SingBoxConfigProvider.provideWithSkipped(input);
        expect(result.skipped.map((skipped) => skipped.tag), ['node-bad']);
        expect(remoteServer(result.singBox)['detour'], 'node-a');
        expectNoDanglingReference(result.singBox.toJson());
      });

      test('DNS 改经的出站：route.final 指向读不进模型的 direct 时导入不失败，DNS 不改经空 direct', () async {
        final input = config();
        final outbounds = input['outbounds'] as List;
        outbounds[outbounds.length - 1] = {'type': 'direct', 'tag': 'direct', 'connect_timeout': 5};
        input['route']['final'] = 'direct';
        final result = await SingBoxConfigProvider.provideWithSkipped(input);
        final json = result.singBox.toJson();
        final byTag = {for (final outbound in json['outbounds'] as List) outbound['tag']: outbound};
        final detour = remoteServer(result.singBox)['detour'];
        expect(detour == null || !SingBoxLegacyUpgrader.isEmptyDirect(byTag[detour]), isTrue, reason: '$detour');
      });

      test('DNS 改经的出站：route.final 有效时照用 final，指向坏节点的规则也改经 final', () async {
        final input = config();
        input['route']['final'] = 'node-a';
        final result = await SingBoxConfigProvider.provideWithSkipped(input);
        expect(remoteServer(result.singBox)['detour'], 'node-a');
        expect((result.singBox.toJson()['route']['rules'] as List).first['outbound'], 'node-a');
      });

      test('DNS 改经的出站：带 outbounds 字段的 direct 不当作分组', () async {
        final input = config();
        input['outbounds'] = [
          {'type': 'direct', 'tag': 'direct', 'outbounds': ['node-a']},
          {...ss('2022-blake3-aes-128-gcm', 'bad-key'), 'tag': 'node-bad'},
          trojan('node-a'),
        ];
        dropRulesTo(input, 'proxy');
        final result = await SingBoxConfigProvider.provideWithSkipped(input);
        expect(remoteServer(result.singBox)['detour'], 'node-a');
        expectNoDanglingReference(result.singBox.toJson());
      });

      test('代理节点全被跳过、只剩直连时导入失败，报错带跳过原因，不返回只能直连的配置', () async {
        final input = config();
        input['outbounds'] = [
          {...ss('2022-blake3-aes-128-gcm', 'bad-key'), 'tag': 'node-bad'},
          {'type': 'direct', 'tag': 'direct'},
        ];
        dropRulesTo(input, 'proxy');
        final badReason = reason(input['outbounds'][0])!;
        await expectLater(
          SingBoxConfigProvider.provideWithSkipped(input),
          throwsA(isA<Exception>()
              .having((e) => '$e', 'message', contains('node-bad'))
              .having((e) => '$e', 'message', contains(badReason))),
        );
      });

      group('默认出站不因跳过坏节点顺移到直连', () {
        Map<String, dynamic> withOutbounds(List<Map<String, dynamic>> outbounds) {
          final input = config();
          input['outbounds'] = outbounds;
          dropRulesTo(input, 'proxy');
          (input['route'] as Map).remove('final');
          return input;
        }
        final bad = {...ss('2022-blake3-aes-128-gcm', 'bad-key'), 'tag': 'node-bad'};
        const direct = {'type': 'direct', 'tag': 'direct'};

        test('没写 route.final、第一个出站被跳过、新的第一个出站是直连时，final 写成替代出站', () async {
          final result = await SingBoxConfigProvider.provideWithSkipped(withOutbounds([bad, direct, trojan('node-a')]));
          expect(result.singBox.toJson()['route']['final'], 'node-a');
        });

        test('没写 route.final、新的第一个出站能走代理时不写 final', () async {
          final result = await SingBoxConfigProvider.provideWithSkipped(withOutbounds([bad, trojan('node-a'), direct]));
          expect((result.singBox.toJson()['route'] as Map).containsKey('final'), isFalse);
        });

        test('selector 的默认项（没写 default 时为第一个成员）被跳过、剩下的第一个成员是直连时，default 设成第一个能走代理的成员', () async {
          for (final selector in [
            {'type': 'selector', 'tag': 'proxy', 'outbounds': ['node-bad', 'direct', 'node-a']},
            {'type': 'selector', 'tag': 'proxy', 'outbounds': ['direct', 'node-bad', 'node-a'], 'default': 'node-bad'},
          ]) {
            final input = withOutbounds([selector, bad, trojan('node-a'), direct]);
            final result = await SingBoxConfigProvider.provideWithSkipped(input);
            final proxy = (result.singBox.toJson()['outbounds'] as List).firstWhere((o) => o['tag'] == 'proxy');
            expect(proxy['default'], 'node-a', reason: '$selector');
          }
        });

        test('selector 剩下的第一个成员能走代理时不写 default', () async {
          final input = withOutbounds([
            {'type': 'selector', 'tag': 'proxy', 'outbounds': ['node-bad', 'node-a', 'direct']},
            bad, trojan('node-a'), direct,
          ]);
          final result = await SingBoxConfigProvider.provideWithSkipped(input);
          final proxy = (result.singBox.toJson()['outbounds'] as List).firstWhere((o) => o['tag'] == 'proxy');
          expect(proxy.containsKey('default'), isFalse);
        });
      });

      group('跳过坏节点后只剩没有标签的代理出站', () {
        /// tag 为空串的 trojan 节点、坏节点 node-bad、direct；没有 route.final，规则与 detour
        /// 都不指向 node-bad。
        Map<String, dynamic> untaggedOnly() {
          final input = config();
          input['outbounds'] = [
            trojan(''),
            {...ss('2022-blake3-aes-128-gcm', 'bad-key'), 'tag': 'node-bad'},
            {'type': 'direct', 'tag': 'direct'},
          ];
          dropRulesTo(input, 'proxy');
          dropRulesTo(input, 'node-bad');
          (input['route'] as Map).remove('final');
          (input['dns']['servers'] as List).removeWhere((server) => server['tag'] == 'remote-node');
          return input;
        }

        test('没有引用指向坏节点时导入不失败，坏节点去掉，没有标签的代理节点保留', () async {
          final result = await SingBoxConfigProvider.provideWithSkipped(untaggedOnly());
          final json = result.singBox.toJson();
          expect(result.skipped.map((skipped) => skipped.tag), ['node-bad']);
          expect(jsonEncode(json), isNot(contains('node-bad')));
          final outbounds = json['outbounds'] as List;
          expect(outbounds.where((outbound) => outbound['type'] == 'trojan').single['tag'], '');
        });

        test('只剩没有标签的 endpoint 时同样导入不失败', () async {
          final input = untaggedOnly();
          input['outbounds'] = [
            {...ss('2022-blake3-aes-128-gcm', 'bad-key'), 'tag': 'node-bad'},
            {'type': 'direct', 'tag': 'direct'},
          ];
          input['endpoints'] = [
            {
              'type': 'wireguard', 'address': ['10.0.0.2/32'], 'private_key': key32,
              'peers': [
                {'address': '192.0.2.1', 'port': 51820, 'public_key': key32, 'allowed_ips': ['0.0.0.0/0']},
              ],
            },
          ];
          final result = await SingBoxConfigProvider.provideWithSkipped(input);
          final json = result.singBox.toJson();
          expect(jsonEncode(json), isNot(contains('node-bad')));
          expect((json['endpoints'] as List).single['type'], 'wireguard');
        });

        test('没有 type 的空对象不算没有标签的代理：代理全被跳过时仍然导入失败', () async {
          final input = untaggedOnly();
          input['outbounds'] = [
            {...ss('2022-blake3-aes-128-gcm', 'bad-key'), 'tag': 'node-bad'},
            {'type': 'direct', 'tag': 'direct'},
          ];
          input['endpoints'] = [<String, dynamic>{}];
          await expectLater(SingBoxConfigProvider.provideWithSkipped(input), throwsA(isA<Exception>()));
        });

        test('有引用指向坏节点时导入失败（没有带标签的出站可以改经），报错带节点名和拒收原因', () async {
          final badReason = reason(ss('2022-blake3-aes-128-gcm', 'bad-key'))!;
          final cases = <String, void Function(Map<String, dynamic>)>{
            'route.final': (input) => input['route']['final'] = 'node-bad',
            '路由规则的 outbound': (input) =>
                (input['route']['rules'] as List).insert(0, {'domain_suffix': ['example.org'], 'outbound': 'node-bad'}),
            'DNS 服务器的 detour': (input) => (input['dns']['servers'] as List)
                .add({'type': 'https', 'tag': 'remote-node', 'server': '1.1.1.1', 'detour': 'node-bad'}),
            'http_clients 的 detour': (input) => input['http_clients'] = [
              {'tag': 'via-node', 'detour': 'node-bad'},
            ],
            '规则集 http_client 的 detour': (input) => (input['route']['rule_set'] as List).add({
              'type': 'remote', 'tag': 'rs-example', 'format': 'binary', 'url': 'https://example.com/a.srs',
              'http_client': {'detour': 'node-bad'},
            }),
            'ntp 的 detour': (input) =>
                input['ntp'] = {'enabled': true, 'server': 'time.example.com', 'detour': 'node-bad'},
            'clash_api 的 external_ui_download_detour': (input) =>
                input['experimental']['clash_api']['external_ui_download_detour'] = 'node-bad',
          };
          for (final MapEntry(key: name, value: addReference) in cases.entries) {
            final input = untaggedOnly();
            addReference(input);
            await expectLater(
              SingBoxConfigProvider.provideWithSkipped(input),
              throwsA(isA<Exception>()
                  .having((e) => '$e', 'message', contains('node-bad'))
                  .having((e) => '$e', 'message', contains(badReason))),
              reason: name,
            );
          }
        });
      });

      test('替代出站：route.final 是清理后只剩直连的分组时不用它，改经有代理成员的分组', () async {
        final input = config();
        input['outbounds'] = [
          {'type': 'selector', 'tag': 'final-group', 'outbounds': ['direct', 'node-bad']},
          {'type': 'urltest', 'tag': 'auto', 'outbounds': ['node-a']},
          {...ss('2022-blake3-aes-128-gcm', 'bad-key'), 'tag': 'node-bad'},
          trojan('node-a'),
          {'type': 'direct', 'tag': 'direct'},
        ];
        dropRulesTo(input, 'proxy');
        input['route']['final'] = 'final-group';
        final result = await SingBoxConfigProvider.provideWithSkipped(input);
        expect(remoteServer(result.singBox)['detour'], 'auto');
        expect((result.singBox.toJson()['route']['rules'] as List).first['outbound'], 'auto');
      });

      test('替代出站：只剩 endpoint 能走代理时改经 endpoint', () async {
        final input = config();
        input['outbounds'] = [
          {...ss('2022-blake3-aes-128-gcm', 'bad-key'), 'tag': 'node-bad'},
          {'type': 'direct', 'tag': 'direct'},
        ];
        input['endpoints'] = [
          {
            'type': 'wireguard', 'tag': 'wg-a', 'address': ['10.0.0.2/32'], 'private_key': key32,
            'peers': [
              {'address': '192.0.2.1', 'port': 51820, 'public_key': key32, 'allowed_ips': ['0.0.0.0/0']},
            ],
          },
        ];
        dropRulesTo(input, 'proxy');
        final result = await SingBoxConfigProvider.provideWithSkipped(input);
        expect(remoteServer(result.singBox)['detour'], 'wg-a');
        expect(result.singBox.toJson()['route']['final'], 'wg-a');
      });

      test('其他位置的 detour（http_clients、规则集的 http_client、ntp）也改经第一个分组', () async {
        final input = config();
        input['http_clients'] = [
          {'tag': 'default'},
          {'tag': 'via-node', 'detour': 'node-bad'},
        ];
        (input['route']['rule_set'] as List).add({
          'type': 'remote', 'tag': 'rs-example', 'format': 'binary', 'url': 'https://example.com/a.srs',
          'http_client': {'detour': 'node-bad'},
        });
        input['ntp'] = {'enabled': true, 'server': 'time.example.com', 'detour': 'node-bad'};
        final result = await SingBoxConfigProvider.provideWithSkipped(input);
        final json = result.singBox.toJson();
        expect(jsonEncode(json), isNot(contains('node-bad')));
        expect((json['http_clients'] as List).last['detour'], 'proxy');
        expect((json['route']['rule_set'] as List).last['http_client']['detour'], 'proxy');
        expect(json['ntp']['detour'], 'proxy');
      });

      test('经坏节点转发的 endpoint 一起跳过，分组里也不再引用它', () async {
        Map<String, dynamic> wireguard(String tag, {String? detour}) => {
          'type': 'wireguard', 'tag': tag, 'address': ['10.0.0.2/32'], 'private_key': key32,
          'peers': [
            {'address': '192.0.2.1', 'port': 51820, 'public_key': key32, 'allowed_ips': ['0.0.0.0/0']},
          ],
          'detour': ?detour,
        };
        final input = config();
        input['endpoints'] = [wireguard('wg-chained', detour: 'node-bad'), wireguard('wg-a')];
        input['outbounds'][0]['outbounds'] = [...input['outbounds'][0]['outbounds'], 'wg-chained', 'wg-a'];
        final result = await SingBoxConfigProvider.provideWithSkipped(input);
        final json = result.singBox.toJson();
        expect(result.skipped.map((skipped) => skipped.tag), containsAll(['node-bad', 'wg-chained']));
        expect((json['endpoints'] as List).map((endpoint) => endpoint['tag']), ['wg-a']);
        expect(json['outbounds'][0]['outbounds'], ['auto', 'node-a', 'wg-a']);
      });

      group('替代出站的分组要有能走代理的成员', () {
        /// 只含给定分组、node-bad、node-a 与 direct / block / dns 的配置；route.final、
        /// 第一条规则、remote-node 的 detour 都指向 node-bad。
        Map<String, dynamic> withGroups(List<Map<String, dynamic>> groups) {
          final input = config();
          input['outbounds'] = [
            ...groups,
            {...ss('2022-blake3-aes-128-gcm', 'bad-key'), 'tag': 'node-bad'},
            trojan('node-a'),
            {'type': 'direct', 'tag': 'direct'},
            {'type': 'block', 'tag': 'block'},
            {'type': 'dns', 'tag': 'dns-out'},
          ];
          dropRulesTo(input, 'proxy');
          return input;
        }

        /// route.final、原来指向 node-bad 的规则、DNS detour 三处都改经 [expected]。
        Future<void> expectReplacement(Map<String, dynamic> input, String expected) async {
          final result = await SingBoxConfigProvider.provideWithSkipped(input);
          final json = result.singBox.toJson();
          expect(json['route']['final'], expected, reason: 'route.final');
          expect((json['route']['rules'] as List).first['outbound'], expected, reason: '原来指向坏节点的规则');
          expect(remoteServer(result.singBox)['detour'], expected, reason: 'DNS detour');
          expectNoDanglingReference(json);
        }

        test('清理后只剩 direct 的分组不选，改经代理节点', () async {
          await expectReplacement(withGroups([
            {'type': 'selector', 'tag': 'proxy', 'outbounds': ['node-bad', 'direct']},
          ]), 'node-a');
        });

        test('只含 direct / block / dns、成员列表为空、只含不能走代理的内层分组的分组都不选', () async {
          await expectReplacement(withGroups([
            {'type': 'selector', 'tag': 'g-non-proxy', 'outbounds': ['node-bad', 'direct', 'block', 'dns-out']},
            {'type': 'urltest', 'tag': 'g-empty', 'outbounds': []},
            {'type': 'selector', 'tag': 'g-outer', 'outbounds': ['g-inner']},
            {'type': 'selector', 'tag': 'g-inner', 'outbounds': ['node-bad', 'direct']},
          ]), 'node-a');
        });

        test('分组互相引用时不死循环', () async {
          await expectReplacement(withGroups([
            {'type': 'selector', 'tag': 'g-a', 'outbounds': ['g-b', 'node-bad', 'direct']},
            {'type': 'selector', 'tag': 'g-b', 'outbounds': ['g-a', 'direct']},
          ]), 'node-a');
        });

        test('外层分组含有代理成员的内层分组时选外层分组', () async {
          await expectReplacement(withGroups([
            {'type': 'selector', 'tag': 'g-outer', 'outbounds': ['node-bad', 'g-inner']},
            {'type': 'urltest', 'tag': 'g-inner', 'outbounds': ['direct', 'node-a']},
          ]), 'g-outer');
        });

        test('成员是 endpoint 或找不到的标签时算能走代理', () async {
          final viaEndpoint = withGroups([
            {'type': 'selector', 'tag': 'g-endpoint', 'outbounds': ['node-bad', 'direct', 'wg-a']},
          ]);
          viaEndpoint['endpoints'] = [
            {
              'type': 'wireguard', 'tag': 'wg-a', 'address': ['10.0.0.2/32'], 'private_key': key32,
              'peers': [
                {'address': '192.0.2.1', 'port': 51820, 'public_key': key32, 'allowed_ips': ['0.0.0.0/0']},
              ],
            },
          ];
          await expectReplacement(viaEndpoint, 'g-endpoint');

          final result = await SingBoxConfigProvider.provideWithSkipped(withGroups([
            {'type': 'selector', 'tag': 'g-unknown', 'outbounds': ['node-bad', 'direct', 'node-elsewhere']},
          ]));
          expect(result.singBox.toJson()['route']['final'], 'g-unknown');
        });
      });

      test('route.final 缺失或为空串时不当作可用 final，导入不抛异常、替代出站不是空串', () async {
        Map<String, dynamic> wireguard(Object? tag) => {
          'type': 'wireguard', 'tag': ?tag, 'address': ['10.0.0.2/32'], 'private_key': key32,
          'peers': [
            {'address': '192.0.2.1', 'port': 51820, 'public_key': key32, 'allowed_ips': ['0.0.0.0/0']},
          ],
        };
        final withoutFinal = config();
        (withoutFinal['route'] as Map).remove('final');
        withoutFinal['endpoints'] = [wireguard(null), wireguard(5)];
        final result = await SingBoxConfigProvider.provideWithSkipped(withoutFinal);
        expect(remoteServer(result.singBox)['detour'], 'proxy');
        expect((result.singBox.toJson()['route']['rules'] as List).first['outbound'], 'proxy');

        final emptyFinal = config();
        emptyFinal['route']['final'] = '';
        emptyFinal['endpoints'] = [wireguard('')];
        final emptyResult = await SingBoxConfigProvider.provideWithSkipped(emptyFinal);
        expect(remoteServer(emptyResult.singBox)['detour'], 'proxy');
        expect((emptyResult.singBox.toJson()['route']['rules'] as List).first['outbound'], 'proxy');
      });

      test('只改客户端配置里指向出站的 detour：入站、服务里的 detour 原样保留', () async {
        final input = config();
        (input['inbounds'] as List).addAll([
          {'type': 'socks', 'tag': 'in-socks', 'listen': '127.0.0.1', 'listen_port': 1082, 'detour': 'node-bad'},
          {
            'type': 'shadowtls', 'tag': 'in-shadowtls', 'listen': '127.0.0.1', 'listen_port': 1444, 'version': 3,
            'users': [{'name': 'u', 'password': 'pw'}],
            'handshake': {'server': 'example.com', 'server_port': 443, 'detour': 'node-bad'},
          },
        ]);
        input['services'] = [
          {
            'type': 'derp', 'tag': 'svc-derp', 'detour': 'node-bad',
            'verify_client_url': [{'url': 'https://example.com/verify', 'detour': 'node-bad'}],
            'mesh_with': [{'server': 'example.com', 'server_port': 443, 'detour': 'node-bad'}],
          },
        ];
        final json = (await SingBoxConfigProvider.provideWithSkipped(input)).singBox.toJson();
        final inbounds = {for (final inbound in json['inbounds'] as List) inbound['tag']: inbound};
        expect(inbounds['in-socks']['detour'], 'node-bad');
        expect(inbounds['in-shadowtls']['handshake']['detour'], 'node-bad');
        final derp = (json['services'] as List).single;
        expect(derp['detour'], 'node-bad');
        expect((derp['verify_client_url'] as List).single['detour'], 'node-bad');
        expect((derp['mesh_with'] as List).single['detour'], 'node-bad');
      });

      test('clash_api 的 external_ui_download_detour 改经替代出站', () async {
        final input = config();
        input['experimental']['clash_api']['external_ui_download_detour'] = 'node-bad';
        final json = (await SingBoxConfigProvider.provideWithSkipped(input)).singBox.toJson();
        expect(json['experimental']['clash_api']['external_ui_download_detour'], 'proxy');
      });

      test('请求头映射（headers、extra_headers）里名为 detour 的项原样保留', () async {
        final input = config();
        input['outbounds'] = [
          ...input['outbounds'],
          {
            'type': 'http', 'tag': 'node-http', 'server': '192.0.2.4', 'server_port': 8080,
            'headers': {'detour': 'node-bad'},
          },
          {
            'type': 'naive', 'tag': 'node-naive', 'server': '192.0.2.5', 'server_port': 443,
            'username': 'u', 'password': 'pw', 'extra_headers': {'detour': 'node-bad'},
            'tls': {'enabled': true, 'server_name': 'example.com'},
          },
        ];
        (input['dns']['servers'] as List).add({
          'type': 'https', 'tag': 'doh-header', 'server': '1.1.1.1', 'headers': {'detour': 'node-bad'},
        });
        final json = (await SingBoxConfigProvider.provideWithSkipped(input)).singBox.toJson();
        final outbounds = {for (final outbound in json['outbounds'] as List) outbound['tag']: outbound};
        expect(outbounds['node-http']['headers'], {'detour': 'node-bad'});
        expect(outbounds['node-naive']['extra_headers'], {'detour': 'node-bad'});
        final server = (json['dns']['servers'] as List).firstWhere((server) => server['tag'] == 'doh-header');
        expect(server['headers'], {'detour': 'node-bad'});
      });

      test('JSON 字符串与 Map 两种输入结果相同', () async {
        final fromMap = await SingBoxConfigProvider.provideWithSkipped(config());
        final fromString = await SingBoxConfigProvider.provideWithSkipped(jsonEncode(config()));
        expect(jsonEncode(fromString.singBox.toJson()), jsonEncode(fromMap.singBox.toJson()));
        expect(fromString.skipped.map((skipped) => skipped.tag), fromMap.skipped.map((skipped) => skipped.tag));
      });

      test('没有坏节点时配置不变', () async {
        final clean = config(ssKey: key16);
        final result = await SingBoxConfigProvider.provideWithSkipped(clean);
        expect(result.skipped, isEmpty);
        final json = result.singBox.toJson();
        expect((json['outbounds'] as List).map((outbound) => outbound['tag']),
            (clean['outbounds'] as List).map((outbound) => outbound['tag']));
        expect(json['route']['final'], 'node-bad');
        expect(jsonEncode(json),
            jsonEncode(SingBox.fromJson(SingBoxLegacyUpgrader.upgrade(config(ssKey: key16))).toJson()),
            reason: '与只经升级器、不经跳过逻辑的结果相同');
        expect(jsonEncode(json), jsonEncode((await SingBoxConfigProvider.provide(config(ssKey: key16))).toJson()));
      });
    });
  });

  group('能转换的写法不跳过', () {
    test('Base64 的 vless reality 链接没带 fp=：按 Xray 的做法用 chrome 指纹，节点保留', () {
      final outbound = Base64Provider.provide(base64.encode(utf8.encode(
        'vless://$uuid@192.0.2.1:443?security=reality&sni=example.com&pbk=$realityKey&sid=ab#node-r',
      ))).single;
      final json = outbound.toJson();
      expect(json['tls']['utls'], {'enabled': true, 'fingerprint': 'chrome'});
      expect(OutboundValidator.rejectReason(json), isNull);
    });

    test('Clash 的 client-fingerprint: none 按 mihomo 的语义不开 uTLS，普通 TLS 节点保留', () {
      final (outbounds, _) = ClashProvider.provide(loadYaml('''
proxies:
  - {name: node-t, type: trojan, server: 192.0.2.1, port: 443, password: pw, sni: example.com, client-fingerprint: none}
proxy-groups:
  - {name: 节点选择, type: select, proxies: [node-t]}
''') as YamlMap);
      final json = outbounds.firstWhere((outbound) => outbound.tag == 'node-t').toJson();
      expect((json['tls'] as Map).containsKey('utls'), isFalse);
      expect(OutboundValidator.rejectReason(json), isNull);
    });
  });

  test('fetchAndParse：导入结果带上跳过的节点', () async {
    final dir = await Directory.systemTemp.createTemp('skip_invalid_');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}${Platform.pathSeparator}sub.txt')
      ..writeAsStringSync(base64.encode(utf8.encode([
        'trojan://pw@192.0.2.1:443?sni=example.com#node-a',
        'ss://${base64Url.encode(utf8.encode('2022-blake3-aes-128-gcm:bad-key'))}@192.0.2.3:443#node-bad',
        'trojan://pw@192.0.2.2:443?sni=example.com#node-b',
      ].join('\n'))));

    final result = await ProfileService().fetchAndParse(link: file.uri);
    expect(result.skippedOutbounds.map((skipped) => skipped.tag), ['node-bad']);
    expect(result.outboundsCount, 2);
  });
}
