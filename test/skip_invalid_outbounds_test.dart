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
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMessageHandler(
      'flutter/assets',
      (ByteData? message) async {
        final key = utf8.decode(message!.buffer.asUint8List());
        final file = File(key.replaceFirst(RegExp(r'^packages/[^/]+/'), ''));
        if (!file.existsSync()) return null;
        return ByteData.view(Uint8List.fromList(file.readAsBytesSync()).buffer);
      },
    );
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
        'none',
        'aes-128-gcm',
        'aes-256-gcm',
        'chacha20-ietf-poly1305',
        'xchacha20-ietf-poly1305',
        'aes-128-cfb',
        'rc4-md5',
        'chacha20-ietf',
        'xchacha20',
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
      expect(
        reason(ss('2022-blake3-aes-128-gcm', '$key16:$key16')),
        isNull,
        reason: 'AES 算法可以写多段密钥',
      );

      expect(reason(ss('2022-blake3-aes-128-gcm', 'not-a-key')), isNotNull);
      expect(reason(ss('2022-blake3-aes-128-gcm', key32)), isNotNull, reason: '长度不对');
      expect(reason(ss('2022-blake3-aes-256-gcm', key16)), isNotNull, reason: '长度不对');
      expect(
        reason(ss('2022-blake3-aes-128-gcm', key16.replaceAll('=', ''))),
        isNotNull,
        reason: '不带填充',
      );
      expect(
        reason(ss('2022-blake3-aes-256-gcm', base64Url.encode(List.filled(32, 255)))),
        isNotNull,
        reason: 'URL 字母表',
      );
      expect(
        reason(ss('2022-blake3-chacha20-poly1305', '$key32:$key32')),
        isNotNull,
        reason: 'chacha20 只能有一段密钥',
      );
      expect(reason(ss('2022-blake3-aes-128-gcm', '$key16:')), isNotNull, reason: '空的一段');
      expect(
        reason(ss('2022-blake3-aes-128-gcm', '$key16\n')),
        isNull,
        reason: '内核按 Go 的 base64 解码，忽略换行',
      );
      expect(
        reason(ss('2022-blake3-aes-128-gcm', '${key16.substring(0, 8)}\r\n${key16.substring(8)}')),
        isNull,
        reason: '中间的换行同样忽略',
      );
    });

    test('shadowsocks 2022：填充前的未使用位不为零时不抛异常，按字符数算解码长度', () {
      final key = '${'A' * 21}B==';
      String? Function() check(String method) =>
          () => reason(ss(method, key));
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
        'type': 'vmess',
        'tag': 'vm',
        'server': '192.0.2.1',
        'server_port': 443,
        'uuid': uuid,
        'security': ?security,
      };
      for (final security in [
        null,
        '',
        'auto',
        'none',
        'zero',
        'aes-128-cfb',
        'aes-128-gcm',
        'chacha20-poly1305',
      ]) {
        expect(reason(vmess(security)), isNull, reason: '$security');
      }
      expect(reason(vmess('AUTO')), isNotNull);
    });

    test('tuic：uuid 要是合法 UUID，拥塞控制算法区分大小写', () {
      Map<String, dynamic> tuic(String id, [String? congestion]) => {
        'type': 'tuic',
        'tag': 'tu',
        'server': '192.0.2.1',
        'server_port': 443,
        'uuid': id,
        'congestion_control': ?congestion,
        'tls': {'enabled': true, 'server_name': 'example.com'},
      };
      final hex = uuid.replaceAll('-', '');
      for (final id in [
        uuid,
        hex,
        '{$uuid}',
        '{$hex}',
        'urn:uuid:$uuid',
        'urn:uuid:$hex',
        uuid.toUpperCase(),
      ]) {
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
      expect(
        reason(vless(reality(publicKey: base64.encode(List.filled(32, 1))))),
        isNotNull,
        reason: '标准 base64 带填充',
      );
      expect(reason(vless(reality(shortId: 'abc'))), isNotNull, reason: '奇数长度');
      expect(reason(vless(reality(shortId: 'xy'))), isNotNull, reason: '不是十六进制');
      expect(
        reason(vless(reality(shortId: 'abcdef0123456789ab'))),
        isNotNull,
        reason: '超过 16 位：sing-box 1.14.9 会直接崩溃',
      );
    });

    test('reality：public_key 里的 \\r、\\n 按内核的做法忽略；short_id 里的换行仍拒收', () {
      // 内核用 Go 的 base64.RawURLEncoding 解码 public_key，会忽略 \r 与 \n
      expect(reason(vless(reality(publicKey: '$realityKey\n'))), isNull, reason: '末尾带 \\n');
      expect(
        reason(vless(reality(publicKey: '${'m' * 20}\r\n${'m' * 23}'))),
        isNull,
        reason: '中间带 \\r\\n',
      );

      expect(reason(vless(reality(publicKey: '\n'))), isNotNull, reason: '只有换行');
      expect(reason(vless(reality(publicKey: '$realityKey '))), isNotNull, reason: '末尾带空格');
      expect(reason(vless(reality(publicKey: '${'m' * 42}=\n'))), isNotNull, reason: '带填充');
      // short_id 按十六进制解码，换行不被忽略
      expect(reason(vless(reality(shortId: 'ab\n'))), isNotNull, reason: 'short_id 带换行');
    });

    test('reality 没启用、或 TLS 没启用时不检查 reality 字段', () {
      expect(
        reason(
          vless({
            'enabled': true,
            'reality': {'enabled': false, 'public_key': 'bad'},
          }),
        ),
        isNull,
      );
      expect(
        reason(
          vless({
            'enabled': false,
            'reality': {'enabled': true, 'public_key': 'bad'},
          }),
        ),
        isNull,
      );
    });

    test('uTLS 指纹认不出（区分大小写）时拒收；uTLS 没启用时不检查', () {
      Map<String, dynamic> trojan(Map<String, dynamic> utls) => {
        'type': 'trojan',
        'tag': 'tj',
        'server': '192.0.2.1',
        'server_port': 443,
        'password': 'pw',
        'tls': {'enabled': true, 'server_name': 'example.com', 'utls': utls},
      };
      for (final fingerprint in [
        '',
        'chrome',
        'firefox',
        'safari',
        'ios',
        'android',
        'edge',
        '360',
        'qq',
        'random',
        'randomized',
        'chrome_pq',
      ]) {
        expect(
          reason(trojan({'enabled': true, 'fingerprint': fingerprint})),
          isNull,
          reason: fingerprint,
        );
      }
      expect(reason(trojan({'enabled': true, 'fingerprint': 'Chrome'})), isNotNull);
      expect(reason(trojan({'enabled': true, 'fingerprint': 'none'})), isNotNull);
      expect(reason(trojan({'enabled': false, 'fingerprint': 'bogus'})), isNull);
    });

    test('生成模型不输出 tls 的类型不检查 tls 字段，输出 tls 的类型照旧检查', () {
      const badTls = {
        'enabled': true,
        'utls': {'enabled': true, 'fingerprint': 'none'},
      };
      expect(
        reason({...ss('aes-128-gcm', 'pw'), 'tls': badTls}),
        isNull,
        reason: 'shadowsocks 的 tls 字段不进最终配置',
      );
      expect(
        reason({
          'type': 'trojan',
          'tag': 'tj',
          'server': '192.0.2.1',
          'server_port': 443,
          'password': 'pw',
          'tls': badTls,
        }),
        isNotNull,
      );
    });

    test('分组和其他类型不检查', () {
      expect(
        reason({
          'type': 'selector',
          'tag': 'proxy',
          'outbounds': ['a'],
        }),
        isNull,
      );
      expect(reason({'type': 'direct', 'tag': 'direct'}), isNull);
    });
  });

  group('导入订阅时跳过坏节点', () {
    String b64(List<String> lines) => base64.encode(utf8.encode(lines.join('\n')));
    final badSs =
        'ss://${base64Url.encode(utf8.encode('2022-blake3-aes-128-gcm:bad-key'))}@192.0.2.3:443#node-bad';

    test('Base64 订阅：坏节点被跳过，分组里也不再引用它，跳过列表带名字和原因', () async {
      final result = await SingBoxConfigProvider.provideWithSkipped(
        b64([
          'trojan://pw@192.0.2.1:443?sni=example.com#node-a',
          badSs,
          'trojan://pw@192.0.2.2:443?sni=example.com#node-b',
        ]),
      );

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
      expect(
        result.singBox.outbounds.map((outbound) => outbound.tag),
        containsAll(['node-a', 'node-b']),
      );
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
      final outbounds = {
        for (final outbound in json['outbounds'] as List) outbound['tag']: outbound,
      };
      expect(outbounds.keys, containsAll(['node-a', 'node-b']));
      expect(outbounds['proxy']['outbounds'], ['Auto', 'node-a', 'node-b']);
      expect(outbounds['Auto']['outbounds'], ['node-a', 'node-b']);
      expect(json['route']['final'], 'proxy');
      expect(jsonEncode(json), jsonEncode((await SingBoxConfigProvider.provide(data)).toJson()));
    });

    group('原生 sing-box 配置（主路径，不换成模板）', () {
      Map<String, dynamic> trojan(String tag, {String? detour}) => {
        'type': 'trojan',
        'tag': tag,
        'server': '192.0.2.1',
        'server_port': 443,
        'password': 'pw',
        'detour': ?detour,
        'tls': {'enabled': true, 'server_name': 'example.com'},
      };
      Map<String, dynamic> wireguard(String tag, {String? detour}) => {
        'type': 'wireguard',
        'tag': tag,
        'address': ['10.0.0.2/32'],
        'private_key': key32,
        'peers': [
          {
            'address': '192.0.2.1',
            'port': 51820,
            'public_key': key32,
            'allowed_ips': ['0.0.0.0/0'],
          },
        ],
        'detour': ?detour,
      };
      Map<String, dynamic> bad([String tag = 'node-bad']) => {
        ...ss('2022-blake3-aes-128-gcm', 'bad-key'),
        'tag': tag,
      };
      final badReason = reason(bad())!;

      /// 以内置模板为底的完整配置（主路径要求 SingBox.fromJson 能直接解析）。坏节点只出现在
      /// 分组成员里和 node-chained 的 detour 里；路由与 DNS 都指向分组 proxy。
      Map<String, dynamic> config({String ssKey = 'bad-key'}) {
        final template =
            jsonDecode(File('assets/configs/singbox_config_template.json').readAsStringSync())
                as Map<String, dynamic>;
        (template['dns']['servers'] as List).add({
          'type': 'https',
          'tag': 'remote-node',
          'server': '1.1.1.1',
          'detour': 'proxy',
        });
        template['outbounds'] = [
          {
            'type': 'selector',
            'tag': 'proxy',
            'outbounds': ['auto', 'node-a', 'node-bad', 'only-bad'],
          },
          {
            'type': 'urltest',
            'tag': 'auto',
            'outbounds': ['node-a', 'node-bad', 'node-b'],
          },
          {
            'type': 'selector',
            'tag': 'only-bad',
            'outbounds': ['node-bad'],
          },
          trojan('node-a'),
          {...ss('2022-blake3-aes-128-gcm', ssKey), 'tag': 'node-bad'},
          trojan('node-b'),
          trojan('node-chained', detour: 'node-bad'),
          {'type': 'direct', 'tag': 'direct'},
        ];
        return template;
      }

      Future<void> expectRejected(Map<String, dynamic> input, List<String> mentions) => expectLater(
        SingBoxConfigProvider.provideWithSkipped(input),
        throwsA(
          isA<Exception>().having(
            (e) => '$e',
            'message',
            allOf([for (final text in mentions) contains(text)]),
          ),
        ),
      );

      /// 去掉 config() 里指向分组 proxy 的路由规则与 DNS 服务器（换掉出站列表、不再有 proxy 时用）。
      void dropProxyRefs(Map<String, dynamic> input) {
        input['dns']['servers'] = [...input['dns']['servers']]
          ..removeWhere((s) => s['tag'] == 'remote-node');
        input['route']['rules'] = (input['route']['rules'] as List)
            .where((r) => r['outbound'] != 'proxy')
            .toList();
      }

      test('坏节点只在分组成员里：它和经它转发的节点被跳过，分组里去掉，只剩它的分组一起去掉，其余原样', () async {
        final result = await SingBoxConfigProvider.provideWithSkipped(config());
        final json = result.singBox.toJson();
        expect(result.skipped.map((skipped) => skipped.tag), ['node-bad', 'node-chained']);
        expect(result.skipped.first.reason, badReason);
        expect(jsonEncode(json), isNot(contains('node-bad')));
        expect(jsonEncode(json), isNot(contains('only-bad')));
        final outbounds = {
          for (final outbound in json['outbounds'] as List) outbound['tag']: outbound,
        };
        expect(outbounds.keys, ['proxy', 'auto', 'node-a', 'node-b', 'direct']);
        expect(outbounds['proxy']['outbounds'], ['auto', 'node-a']);
        expect(outbounds['auto']['outbounds'], ['node-a', 'node-b']);
        final clean = SingBox.fromJson(
          SingBoxLegacyUpgrader.upgrade(config(ssKey: key16)),
        ).toJson();
        expect(json['route'], clean['route'], reason: '路由原样保留');
        expect(json['dns'], clean['dns'], reason: 'DNS 原样保留');
      });

      test('经坏节点转发的 endpoint 一起跳过，分组里也去掉', () async {
        final input = config();
        input['endpoints'] = [wireguard('wg-chained', detour: 'node-bad'), wireguard('wg-a')];
        input['outbounds'][0]['outbounds'] = [
          ...input['outbounds'][0]['outbounds'],
          'wg-chained',
          'wg-a',
        ];
        final result = await SingBoxConfigProvider.provideWithSkipped(input);
        final json = result.singBox.toJson();
        expect(result.skipped.map((skipped) => skipped.tag), [
          'node-bad',
          'node-chained',
          'wg-chained',
        ]);
        expect((json['endpoints'] as List).map((endpoint) => endpoint['tag']), ['wg-a']);
        expect(json['outbounds'][0]['outbounds'], ['auto', 'node-a', 'wg-a']);
      });

      test('坏节点（或只剩它的分组）被分组成员以外的地方引用时导入失败，报错写明节点、原因和引用位置', () async {
        final cases = <String, void Function(Map<String, dynamic>)>{
          'route.final': (c) => c['route']['final'] = 'node-bad',
          'route.rules': (c) => (c['route']['rules'] as List).insert(0, {
            'domain_suffix': ['example.org'],
            'outbound': 'node-bad',
          }),
          'dns.servers': (c) => (c['dns']['servers'] as List).add({
            'type': 'udp',
            'tag': 'via-bad',
            'server': '192.0.2.53',
            'detour': 'node-bad',
          }),
          'http_clients': (c) => c['http_clients'] = [
            {'tag': 'default'},
            {'tag': 'via-bad', 'detour': 'node-bad'},
          ],
          'route.rule_set': (c) => (c['route']['rule_set'] as List).add({
            'type': 'remote',
            'tag': 'rs-example',
            'format': 'binary',
            'url': 'https://example.com/a.srs',
            'http_client': {'detour': 'node-bad'},
          }),
          'ntp': (c) =>
              c['ntp'] = {'enabled': true, 'server': 'time.example.com', 'detour': 'node-bad'},
          'clash_api': (c) =>
              c['experimental']['clash_api']['external_ui_download_detour'] = 'node-bad',
          'services[0].detour': (c) => c['services'] = [
            {'type': 'ccm', 'tag': 'svc-ccm', 'detour': 'node-bad'},
          ],
          'certificate_providers[0].http_client.detour': (c) => c['certificate_providers'] = [
            {
              'type': 'acme',
              'tag': 'cert',
              'domain': ['example.com'],
              'http_client': {'detour': 'node-bad'},
            },
          ],
          'handshake.detour': (c) => (c['inbounds'] as List).add({
            'type': 'shadowtls',
            'tag': 'in-stls',
            'listen': '127.0.0.1',
            'listen_port': 1443,
            'version': 3,
            'users': [
              {'name': 'u', 'password': 'pw'},
            ],
            'handshake': {'server': 'example.com', 'server_port': 443, 'detour': 'node-bad'},
          }),
        };
        for (final MapEntry(key: where, value: apply) in cases.entries) {
          final input = config();
          apply(input);
          await expectRejected(input, ['node-bad', badReason, where]);
        }
        final viaGroup = config();
        viaGroup['route']['final'] = 'only-bad';
        await expectRejected(viaGroup, ['only-bad', 'node-bad', 'route.final']);
      });

      test('被引用的分组去掉坏节点后只剩直连时导入失败；原本就只有直连的分组不受影响', () async {
        final input = config();
        input['outbounds'].insert(0, {
          'type': 'selector',
          'tag': 'final-group',
          'outbounds': ['direct', 'node-bad'],
        });
        input['route']['final'] = 'final-group';
        await expectRejected(input, ['final-group', 'node-bad', 'route.final']);

        final directOnly = config();
        directOnly['outbounds'].insert(0, {
          'type': 'selector',
          'tag': 'local',
          'outbounds': ['direct'],
        });
        (directOnly['route']['rules'] as List).insert(0, {
          'domain_suffix': ['example.org'],
          'outbound': 'local',
        });
        final result = await SingBoxConfigProvider.provideWithSkipped(directOnly);
        final json = result.singBox.toJson();
        expect((json['route']['rules'] as List).first['outbound'], 'local');
        expect((json['outbounds'] as List).firstWhere((o) => o['tag'] == 'local')['outbounds'], [
          'direct',
        ]);
      });

      test('selector 的默认选中项（default，没写或为空时是第一个成员）被跳过：剩下的第一个成员能走代理时去掉 default，否则导入失败', () async {
        for (final selector in [
          {
            'type': 'selector',
            'tag': 'pick',
            'outbounds': ['node-bad', 'node-a', 'direct'],
            'default': 'node-bad',
          },
          {
            'type': 'selector',
            'tag': 'pick',
            'outbounds': ['node-bad', 'node-a', 'direct'],
          },
          {
            'type': 'selector',
            'tag': 'pick',
            'outbounds': ['node-bad', 'node-a', 'direct'],
            'default': '',
          },
        ]) {
          final input = config();
          input['outbounds'].insert(0, selector);
          final result = await SingBoxConfigProvider.provideWithSkipped(input);
          final pick = (result.singBox.toJson()['outbounds'] as List).firstWhere(
            (o) => o['tag'] == 'pick',
          );
          expect(pick['outbounds'], ['node-a', 'direct'], reason: '$selector');
          expect(pick['default'] ?? '', '', reason: '$selector');
        }
        for (final selector in [
          {
            'type': 'selector',
            'tag': 'pick',
            'outbounds': ['direct', 'node-bad', 'node-a'],
            'default': 'node-bad',
          },
          {
            'type': 'selector',
            'tag': 'pick',
            'outbounds': ['node-bad', 'direct', 'node-a'],
          },
          {
            'type': 'selector',
            'tag': 'pick',
            'outbounds': ['node-bad', 'direct', 'node-a'],
            'default': '',
          },
        ]) {
          final input = config();
          input['outbounds'].insert(0, selector);
          await expectRejected(input, ['pick', 'node-bad']);
        }
      });

      test('更新时分组选着的节点要被跳过、接下来会用直连：抛 SelectedNodeRejectedException', () async {
        Map<String, dynamic> input(
          List<String> members, {
          List<Map<String, dynamic>> more = const [],
        }) {
          final input = config();
          (input['outbounds'] as List).insertAll(0, <Map<String, dynamic>>[
            {'type': 'selector', 'tag': 'pick', 'outbounds': members},
            ...more,
          ]);
          return input;
        }

        Future<List<String>> skippedWith(
          Map<String, dynamic> input,
          Map<String, String> selected,
        ) async {
          final result = await SingBoxConfigProvider.provideWithSkipped(input, selected: selected);
          return [for (final skipped in result.skipped) skipped.tag];
        }

        final directFirst = input(['direct', 'node-bad', 'node-a']);
        final rejected = throwsA(
          isA<SelectedNodeRejectedException>().having((e) => e.group, 'group', 'pick'),
        );
        await expectLater(skippedWith(directFirst, {'pick': 'node-bad'}), rejected);
        // 选着的是一个分组，它的节点全被跳过，跟着去掉
        await expectLater(
          skippedWith(input(['direct', 'only-bad', 'node-a']), {'pick': 'only-bad'}),
          rejected,
        );
        // 接下来用的是一个默认走直连的分组
        await expectLater(
          skippedWith(
            input(
              ['inner', 'node-bad'],
              more: [
                {
                  'type': 'selector',
                  'tag': 'inner',
                  'outbounds': ['direct', 'node-a'],
                },
              ],
            ),
            {'pick': 'node-bad'},
          ),
          rejected,
        );

        // 接下来用的是另一个手动选择的分组：看用户在那里选着哪个，不看它的默认项
        Map<String, dynamic> through(List<String> inner) => input(
          ['inner', 'node-bad'],
          more: [
            {'type': 'selector', 'tag': 'inner', 'outbounds': inner},
          ],
        );
        await expectLater(
          skippedWith(through(['node-a', 'direct']), {'pick': 'node-bad', 'inner': 'direct'}),
          rejected,
        );
        expect(
          await skippedWith(through(['direct', 'node-a']), {'pick': 'node-bad', 'inner': 'node-a'}),
          ['node-bad', 'node-chained'],
        );

        // 不受影响的：不知道选了哪个、本来就选着直连、选着别的节点、选的节点订阅里本来就没有、
        // 接下来用的是别的节点
        const saved = ['node-bad', 'node-chained'];
        for (final selected in [
          <String, String>{},
          {'pick': 'direct'},
          {'pick': 'node-a'},
          {'pick': 'gone'},
        ]) {
          expect(await skippedWith(directFirst, selected), saved, reason: '$selected');
        }
        expect(
          await skippedWith(input(['node-a', 'direct', 'node-bad']), {'pick': 'node-bad'}),
          saved,
        );
      });

      test('更新时选着的内层分组被去掉：原本经它走直连的照常保存，经它走代理的不保存', () async {
        Future<List<String>> skippedWith(Map<String, String> selected) async {
          final input = config();
          (input['outbounds'] as List).insertAll(0, <Map<String, dynamic>>[
            {
              'type': 'selector',
              'tag': 'pick',
              'outbounds': ['direct', 'inner', 'node-a'],
            },
            {
              'type': 'selector',
              'tag': 'inner',
              'outbounds': ['direct', 'node-bad'],
            },
          ]);
          final result = await SingBoxConfigProvider.provideWithSkipped(input, selected: selected);
          return [for (final skipped in result.skipped) skipped.tag];
        }

        // 内层没有记录选择时用它的默认项，也是直连
        for (final selected in [
          {'pick': 'inner', 'inner': 'direct'},
          {'pick': 'inner'},
        ]) {
          expect(await skippedWith(selected), ['node-bad', 'node-chained'], reason: '$selected');
        }
        await expectLater(
          skippedWith({'pick': 'inner', 'inner': 'node-bad'}),
          throwsA(isA<SelectedNodeRejectedException>().having((e) => e.group, 'group', 'pick')),
        );
      });

      test('没写 route.final 时第一个出站是默认出站：它被跳过、新的第一个出站不能走代理时导入失败', () async {
        final input = config();
        (input['route'] as Map).remove('final');
        input['outbounds'] = [
          bad(),
          {'type': 'direct', 'tag': 'direct'},
          trojan('node-a'),
        ];
        input['dns']['servers'] = [...input['dns']['servers']]
          ..removeWhere((s) => s['tag'] == 'remote-node');
        input['route']['rules'] = (input['route']['rules'] as List)
            .where((r) => r['outbound'] != 'proxy')
            .toList();
        await expectRejected(input, ['node-bad', 'route.final']);

        input['outbounds'] = [
          bad(),
          trojan('node-a'),
          {'type': 'direct', 'tag': 'direct'},
        ];
        final result = await SingBoxConfigProvider.provideWithSkipped(input);
        final json = result.singBox.toJson();
        expect(json['outbounds'][0]['tag'], 'node-a');
        expect((json['route'] as Map).containsKey('final'), isFalse, reason: '不替订阅补写 route.final');
      });

      test('能走代理的出站全被跳过时导入失败，报错带跳过原因', () async {
        final input = config();
        input['outbounds'] = [
          {
            'type': 'selector',
            'tag': 'proxy',
            'outbounds': ['node-bad'],
          },
          bad(),
          {'type': 'direct', 'tag': 'direct'},
        ];
        // 不让引用检查先报错：route.final 指向留下来的 direct，去掉指向 proxy 的引用
        input['route']['final'] = 'direct';
        dropProxyRefs(input);
        await expectRejected(input, ['no usable proxy outbound left', 'node-bad', badReason]);
      });

      test('没有标签（tag 缺失或为空串）的坏节点不处理，交给内核', () async {
        final input = config(ssKey: key16);
        input['outbounds'].add(bad(''));
        final result = await SingBoxConfigProvider.provideWithSkipped(input);
        expect(result.skipped, isEmpty);
        bool isUntaggedBad(dynamic o) =>
            o['type'] == 'shadowsocks' && o['password'] == 'bad-key' && (o['tag'] ?? '') == '';
        expect((result.singBox.toJson()['outbounds'] as List).where(isUntaggedBad), hasLength(1));

        // 同时有带标签的坏节点：只跳过带标签的，没有标签的照样保留
        final mixed = config()..['outbounds'].add(bad(''));
        final mixedResult = await SingBoxConfigProvider.provideWithSkipped(mixed);
        expect(mixedResult.skipped.map((skipped) => skipped.tag), ['node-bad', 'node-chained']);
        expect(
          (mixedResult.singBox.toJson()['outbounds'] as List).where(isUntaggedBad),
          hasLength(1),
        );
      });

      test('selector 默认链：剩下的第一个成员是 selector 时沿它的默认项往下看，落到不能走代理的出站或成环时导入失败', () async {
        Map<String, dynamic> selector(String tag, List<String> members, [String? defaultTag]) => {
          'type': 'selector',
          'tag': tag,
          'outbounds': members,
          'default': ?defaultTag,
        };
        // route.final = proxy，proxy 的默认项是 node-bad，剩下的第一个成员是 inner
        Map<String, dynamic> viaFinal(List<Map<String, dynamic>> inners) =>
            config()
              ..['outbounds'] = [
                selector('proxy', ['node-bad', 'inner'], 'node-bad'),
                ...inners,
                trojan('node-a'),
                bad(),
                {'type': 'direct', 'tag': 'direct'},
              ];
        // 没写 route.final：第一个出站 node-bad 被跳过，新的第一个出站是 inner
        Map<String, dynamic> viaFirst(Map<String, dynamic> inner) {
          final input = config();
          (input['route'] as Map).remove('final');
          input['outbounds'] = [
            bad(),
            inner,
            {'type': 'direct', 'tag': 'direct'},
            trojan('node-a'),
          ];
          dropProxyRefs(input);
          return input;
        }

        for (final inner in [
          selector('inner', ['direct', 'node-a']),
          selector('inner', ['direct', 'node-a'], ''),
          selector('inner', ['node-a', 'direct'], 'direct'),
        ]) {
          await expectRejected(viaFinal([inner]), ['proxy', 'inner', 'node-bad']);
          await expectRejected(viaFirst(inner), ['route.final', 'inner', 'node-bad']);
        }
        // 成环：proxy → inner → proxy
        await expectRejected(
          viaFinal([
            selector('inner', ['proxy', 'node-a']),
          ]),
          ['proxy', 'inner', 'node-bad'],
        );
        await expectRejected(
          viaFinal([
            selector('inner', ['node-a', 'proxy'], 'proxy'),
          ]),
          ['proxy', 'inner', 'node-bad'],
        );
        await expectRejected(
          viaFinal([
            selector('inner', ['inner-2', 'node-a']),
            selector('inner-2', ['inner', 'node-a']),
          ]),
          ['proxy', 'inner', 'node-bad'],
        );

        for (final inner in [
          selector('inner', ['direct', 'node-a'], 'node-a'),
          // inner 自己的默认项也被跳过，剩下的第一个成员 node-a 能走代理
          selector('inner', ['node-a', 'direct', 'node-bad'], 'node-bad'),
          // urltest 按测速选，不看默认项
          {
            'type': 'urltest',
            'tag': 'inner',
            'outbounds': ['direct', 'node-a'],
          },
        ]) {
          final outbounds =
              (await SingBoxConfigProvider.provideWithSkipped(
                    viaFinal([inner]),
                  )).singBox.toJson()['outbounds']
                  as List;
          final proxy = outbounds.firstWhere((o) => o['tag'] == 'proxy');
          expect(proxy['outbounds'], ['inner'], reason: '$inner');
          expect(proxy['default'] ?? '', '', reason: '$inner');
          final first =
              (await SingBoxConfigProvider.provideWithSkipped(
                    viaFirst(inner),
                  )).singBox.toJson()['outbounds']
                  as List;
          expect(first.first['tag'], 'inner', reason: '$inner');
        }
      });

      // tag 缺失的出站生成模型读不进，整份配置走回退路径；主路径上没有标签的项只有 tag 为空串一种
      test('没有标签的分组：默认项被跳过、或去掉成员后不再能走代理时导入失败，报错写明下标', () async {
        // 没写 route.final，第一个出站是没有标签的 selector：跳过 node-bad 后默认会选 direct
        final first = config();
        (first['route'] as Map).remove('final');
        first['outbounds'].insert(0, <String, dynamic>{
          'type': 'selector',
          'tag': '',
          'outbounds': ['node-bad', 'direct', 'node-a'],
        });
        await expectRejected(first, ['outbounds[0]', 'node-bad']);

        // 原本能走代理，去掉 node-bad 后只剩直连
        final lost = config();
        lost['outbounds'].add(<String, dynamic>{
          'type': 'urltest',
          'tag': '',
          'outbounds': ['node-bad', 'direct'],
        });
        await expectRejected(lost, ['outbounds[8]', 'node-bad']);

        // 剩下的第一个成员能走代理：照常导入，成员里去掉 node-bad
        final ok = config();
        ok['outbounds'].add({
          'type': 'selector',
          'tag': '',
          'outbounds': ['node-bad', 'node-a', 'direct'],
        });
        final outbounds =
            (await SingBoxConfigProvider.provideWithSkipped(ok)).singBox.toJson()['outbounds']
                as List;
        expect(outbounds.last['outbounds'], ['node-a', 'direct']);
      });

      test('没有标签的节点或 endpoint 经被跳过的出站转发时导入失败，报错写明下标和转发的出站', () async {
        for (final detour in ['node-bad', 'node-chained']) {
          final outbound = config();
          outbound['outbounds'].add(trojan('', detour: detour));
          await expectRejected(outbound, ['outbounds[8]', detour, badReason]);

          final endpoint = config();
          endpoint['endpoints'] = [wireguard('wg-a'), wireguard('', detour: detour)];
          await expectRejected(endpoint, ['endpoints[1]', detour, badReason]);

          // endpoint 没有 tag 键（不是空串）时同样导入失败
          final noTagKey = config();
          noTagKey['endpoints'] = [wireguard('wg-a'), wireguard('', detour: detour)..remove('tag')];
          await expectRejected(noTagKey, ['endpoints[1]', detour, badReason]);
        }
      });

      test('type 为空串的出站或 endpoint 不算能走代理', () async {
        final endpoint = config();
        endpoint['outbounds'] = [
          bad(),
          {'type': 'direct', 'tag': 'direct'},
        ];
        endpoint['endpoints'] = [
          {'type': ''},
        ];
        endpoint['route']['final'] = 'direct';
        dropProxyRefs(endpoint);
        await expectRejected(endpoint, ['no usable proxy outbound left', 'node-bad']);

        // 没写 route.final：新的第一个出站 type 为空串
        final first = config();
        (first['route'] as Map).remove('final');
        first['outbounds'] = [
          bad(),
          {'type': '', 'tag': 'empty-type'},
          {'type': 'direct', 'tag': 'direct'},
          trojan('node-a'),
        ];
        dropProxyRefs(first);
        await expectRejected(first, ['route.final', 'empty-type', 'node-bad']);

        // 分组去掉 node-bad 后只剩 type 为空串的成员
        final group = config();
        group['outbounds'].insert(0, {
          'type': 'selector',
          'tag': 'final-group',
          'outbounds': ['empty-type', 'node-bad'],
        });
        group['outbounds'].add({'type': '', 'tag': 'empty-type'});
        group['route']['final'] = 'final-group';
        await expectRejected(group, ['route.final', 'final-group', 'node-bad']);
      });

      test('分组排在它的成员分组前面时，报错仍写明成员分组', () async {
        final input = config();
        input['outbounds'].insertAll(0, [
          {
            'type': 'selector',
            'tag': 'outer',
            'outbounds': ['inner'],
          },
          {
            'type': 'selector',
            'tag': 'inner',
            'outbounds': ['node-bad', 'direct'],
          },
        ]);
        input['route']['final'] = 'outer';
        await expectRejected(input, ['outer', 'inner', 'node-bad', 'route.final']);
      });

      test('原本只有直连的分组，成员全被一并去掉时分组也去掉', () async {
        for (final type in ['urltest', 'selector']) {
          Map<String, dynamic> withLocal() {
            final input = config();
            input['outbounds'].addAll([
              {'type': 'direct', 'tag': 'via-bad', 'detour': 'node-bad'},
              {
                'type': type,
                'tag': 'local',
                'outbounds': ['via-bad'],
              },
            ]);
            return input;
          }

          final referenced = withLocal();
          (referenced['route']['rules'] as List).insert(0, {
            'domain_suffix': ['example.org'],
            'outbound': 'local',
          });
          await expectRejected(referenced, ['local', 'route.rules', 'node-bad']);

          final json = (await SingBoxConfigProvider.provideWithSkipped(
            withLocal(),
          )).singBox.toJson();
          final tags = (json['outbounds'] as List).map((o) => o['tag']);
          expect(tags, isNot(contains('local')), reason: type);
          expect(tags, isNot(contains('via-bad')), reason: type);
        }
      });

      test('入站自己的 detour、指向同名入站的服务 detour 不当作引用', () async {
        final input = config();
        (input['inbounds'] as List).addAll([
          {
            'type': 'socks',
            'tag': 'in-socks',
            'listen': '127.0.0.1',
            'listen_port': 1082,
            'detour': 'node-bad',
          },
          {'type': 'socks', 'tag': 'node-bad', 'listen': '127.0.0.1', 'listen_port': 1083},
        ]);
        input['services'] = [
          {'type': 'derp', 'tag': 'svc-derp', 'detour': 'node-bad'},
        ];
        final json = (await SingBoxConfigProvider.provideWithSkipped(input)).singBox.toJson();

        // 同名入站只在 services 里可能是被引用的对象：DNS 服务器的 detour 指向出站，照样导入失败
        final dns = config();
        (dns['inbounds'] as List).add({
          'type': 'socks',
          'tag': 'node-bad',
          'listen': '127.0.0.1',
          'listen_port': 1083,
        });
        (dns['dns']['servers'] as List).add({
          'type': 'udp',
          'tag': 'via-bad',
          'server': '192.0.2.53',
          'detour': 'node-bad',
        });
        await expectRejected(dns, ['dns.servers', 'node-bad', badReason]);

        final inbound = (json['inbounds'] as List).firstWhere(
          (inbound) => inbound['tag'] == 'in-socks',
        );
        expect(inbound['detour'], 'node-bad');
        expect((json['services'] as List).single['detour'], 'node-bad');
      });

      test('services 里的 external_ui_download_detour 指向被跳过的出站时导入失败，即使有同名入站', () async {
        final input = config();
        (input['inbounds'] as List).add({
          'type': 'socks',
          'tag': 'node-bad',
          'listen': '127.0.0.1',
          'listen_port': 1083,
        });
        input['services'] = [
          {'type': 'derp', 'tag': 'svc-derp', 'external_ui_download_detour': 'node-bad'},
        ];
        await expectRejected(input, [
          'services[0].external_ui_download_detour',
          'node-bad',
          badReason,
        ]);
      });

      test('模型读不进的配置照旧交给回退路径，不跳过节点（与改动前一致，交给内核判定）', () async {
        final input = config();
        // tun 入站缺 tag → SingBox.fromJson 失败 → 回退路径换用模板的路由与 DNS
        (input['inbounds'] as List).add({
          'type': 'tun',
          'address': ['172.19.0.1/30'],
          'auto_route': true,
        });
        input['route']['final'] = 'node-bad';
        final result = await SingBoxConfigProvider.provideWithSkipped(input);
        expect(result.skipped, isEmpty);
        final tags = (result.singBox.toJson()['outbounds'] as List).map(
          (outbound) => outbound['tag'],
        );
        expect(tags, containsAll(['node-bad', 'node-chained']));
      });

      test('JSON 字符串与 Map 两种输入结果相同', () async {
        final fromMap = await SingBoxConfigProvider.provideWithSkipped(config());
        final fromString = await SingBoxConfigProvider.provideWithSkipped(jsonEncode(config()));
        expect(jsonEncode(fromString.singBox.toJson()), jsonEncode(fromMap.singBox.toJson()));
        expect(
          fromString.skipped.map((skipped) => skipped.tag),
          fromMap.skipped.map((skipped) => skipped.tag),
        );
      });

      test('没有坏节点时配置不变', () async {
        final clean = config(ssKey: key16);
        final result = await SingBoxConfigProvider.provideWithSkipped(clean);
        expect(result.skipped, isEmpty);
        expect(
          jsonEncode(result.singBox.toJson()),
          jsonEncode(
            SingBox.fromJson(SingBoxLegacyUpgrader.upgrade(config(ssKey: key16))).toJson(),
          ),
          reason: '与只经升级器、不经跳过逻辑的结果相同',
        );
      });
    });
  });

  group('能转换的写法不跳过', () {
    test('Base64 的 vless reality 链接没带 fp=：按 Xray 的做法用 chrome 指纹，节点保留', () {
      final outbound = Base64Provider.provide(
        base64.encode(
          utf8.encode(
            'vless://$uuid@192.0.2.1:443?security=reality&sni=example.com&pbk=$realityKey&sid=ab#node-r',
          ),
        ),
      ).single;
      final json = outbound.toJson();
      expect(json['tls']['utls'], {'enabled': true, 'fingerprint': 'chrome'});
      expect(OutboundValidator.rejectReason(json), isNull);
    });

    test('Clash 的 client-fingerprint: none 按 mihomo 的语义不开 uTLS，普通 TLS 节点保留', () {
      final (outbounds, _) = ClashProvider.provide(
        loadYaml('''
proxies:
  - {name: node-t, type: trojan, server: 192.0.2.1, port: 443, password: pw, sni: example.com, client-fingerprint: none}
proxy-groups:
  - {name: 节点选择, type: select, proxies: [node-t]}
''')
            as YamlMap,
      );
      final json = outbounds.firstWhere((outbound) => outbound.tag == 'node-t').toJson();
      expect((json['tls'] as Map).containsKey('utls'), isFalse);
      expect(OutboundValidator.rejectReason(json), isNull);
    });
  });

  test('fetchAndParse：导入结果带上跳过的节点', () async {
    final dir = await Directory.systemTemp.createTemp('skip_invalid_');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}${Platform.pathSeparator}sub.txt')
      ..writeAsStringSync(
        base64.encode(
          utf8.encode(
            [
              'trojan://pw@192.0.2.1:443?sni=example.com#node-a',
              'ss://${base64Url.encode(utf8.encode('2022-blake3-aes-128-gcm:bad-key'))}@192.0.2.3:443#node-bad',
              'trojan://pw@192.0.2.2:443?sni=example.com#node-b',
            ].join('\n'),
          ),
        ),
      );

    final result = await ProfileService().fetchAndParse(link: file.uri);
    expect(result.skippedOutbounds.map((skipped) => skipped.tag), ['node-bad']);
    expect(result.outboundsCount, 2);
  });
}
