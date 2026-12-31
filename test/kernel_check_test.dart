import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_sing_box/flutter_sing_box.dart';
import 'package:flutter_sing_box/flutter_sing_box_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';

/// 假的内核检查：记下每次收到的配置和时限，按 [answer] 回答。
class _FakePlatform extends FlutterSingBoxPlatform {
  _FakePlatform(this.answer);

  Future<ConfigCheckResult> Function(Map<String, dynamic> config) answer;
  final List<Map<String, dynamic>> configs = [];
  final List<Duration> timeouts = [];
  int running = 0;
  int maxRunning = 0;

  @override
  bool canCheckConfig = true;

  @override
  Future<ConfigCheckResult> checkConfig(Uint8List config, {required Duration timeout}) async {
    running++;
    if (running > maxRunning) maxRunning = running;
    final json = jsonDecode(utf8.decode(config)) as Map<String, dynamic>;
    configs.add(json);
    timeouts.add(timeout);
    try {
      return await answer(json);
    } finally {
      running--;
    }
  }
}

Map<String, dynamic> _same(Map<String, dynamic> config) => config;

/// App 改写的样子：不认识的出站原位换成拦截，末尾追加一个。
Map<String, dynamic> _appendBlock(Map<String, dynamic> config) => {
  ...config,
  'outbounds': [
    ...config['outbounds'] as List,
    {'type': 'block', 'tag': 'endpoint-0'},
  ],
};

Map<String, dynamic> _throws(Map<String, dynamic> config) => throw StateError('改写失败');

Map<String, dynamic> _drop(
  Map<String, dynamic> config,
  List<SkippedOutbound> skipped, {
  Map<String, String> refused = const {},
}) => {
  ...config,
  'outbounds': [
    for (final o in config['outbounds'] as List)
      if (!refused.containsKey((o as Map)['tag'])) o,
  ],
};

void main() {
  late FlutterSingBoxPlatform original;
  late List<String> logs;
  late DebugPrintCallback originalPrint;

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

  setUp(() {
    original = FlutterSingBoxPlatform.instance;
    KernelCheck.resetForTest();
    logs = [];
    originalPrint = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) => logs.add(message ?? '');
  });

  tearDown(() {
    FlutterSingBoxPlatform.instance = original;
    debugPrint = originalPrint;
  });

  _FakePlatform use(Future<ConfigCheckResult> Function(Map<String, dynamic>) answer) {
    final fake = _FakePlatform(answer);
    FlutterSingBoxPlatform.instance = fake;
    return fake;
  }

  Map<String, dynamic> node(
    String tag, {
    Object? obfs,
    String? server,
    Map<String, dynamic>? more,
  }) => {
    'type': 'hysteria2',
    'tag': tag,
    'server': server ?? '$tag.example.com',
    'server_port': 443,
    'password': 'p',
    'obfs': ?obfs,
    'tls': {'enabled': true, 'server_name': '$tag.example.com'},
    ...?more,
  };

  final badObfs = {'type': 'foo', 'password': 'x'};

  Map<String, dynamic> native(
    List<Map<String, dynamic>> nodes, {
    Map<String, dynamic>? route,
    List<Map<String, dynamic>> extra = const [],
    Map<String, dynamic>? more,
  }) => {
    'dns': <String, dynamic>{},
    'inbounds': <dynamic>[],
    'outbounds': [
      {
        'type': 'selector',
        'tag': 'proxy',
        'outbounds': [for (final n in nodes) n['tag']],
      },
      ...nodes,
      {'type': 'direct', 'tag': 'direct'},
      ...extra,
    ],
    'route': route ?? {'final': 'proxy'},
    ...?more,
  };

  /// 像内核一样：报第一个 obfs 类型不认识的出站。
  Future<ConfigCheckResult> obfsKernel(Map<String, dynamic> config, {String prefix = ''}) async {
    final list = config['outbounds'] as List;
    for (final (i, o) in list.indexed) {
      if ((o as Map)['obfs'] case {'type': final String type} when type != 'salamander') {
        return ConfigCheckRefused(
          '${prefix}decode config at stdin: outbounds[$i].obfs: unknown obfs type: $type',
        );
      }
    }
    return const ConfigCheckPassed();
  }

  Future<ConfigCheckResult> pass(Map<String, dynamic> _) async => const ConfigCheckPassed();

  Future<({SingBox singBox, List<SkippedOutbound> skipped})> import(
    Object data, {
    KernelInput input = _same,
  }) => SingBoxConfigProvider.provideWithSkipped(
    data is Map ? jsonEncode(data) : data,
    kernelInput: input,
  );

  List<String> tags(SingBox config) => [for (final o in config.outbounds) o.tag];

  group('什么时候不检查', () {
    test('没有传 kernelInput：和现在一样，不检查', () async {
      final fake = use(pass);
      await SingBoxConfigProvider.provideWithSkipped(jsonEncode(native([node('a')])));
      expect(fake.configs, isEmpty);
    });

    test('这个平台不能检查：不检查，也不改写', () async {
      final fake = use(pass)..canCheckConfig = false;
      final result = await import(native([node('a')]), input: _throws);
      expect(fake.configs, isEmpty);
      expect(tags(result.singBox), ['proxy', 'a', 'direct']);
      expect(logs.where((l) => l.contains('内核检查')), isEmpty);
    });

    final paths = <String, Map<String, dynamic>>{
      '证书路径': {
        'tls': {'enabled': true, 'certificate_path': '/secret/a.pem'},
      },
      '证书路径（大写）': {
        'tls': {'enabled': true, 'Certificate_Path': '/secret/a.pem'},
      },
      '证书路径（写成列表）': {
        'tls': {
          'enabled': true,
          'client_certificate_path': ['/secret/a.pem'],
        },
      },
      '用 ſ 代替 s': {
        'maſquerade': {'type': 'file', 'directory': '/secret'},
      },
    };
    for (final MapEntry(key: name, value: more) in paths.entries) {
      test('$name：不启动检查，照常保存，日志里没有路径', () async {
        final fake = use(pass);
        // 未建模的出站原样保留，字段名的写法不变
        final result = await import(
          native(
            [node('a')],
            extra: [
              {'type': 'custom', 'tag': 'x', ...more},
            ],
          ),
        );
        expect(fake.configs, isEmpty);
        expect(tags(result.singBox), contains('a'));
        expect(logs.where((l) => l.contains('内核检查')), hasLength(1));
        expect(logs.join(), isNot(contains('secret')));
      });
    }

    test('本地规则集：不检查；远程规则集自带的 initial_path 照样检查', () async {
      final fake = use(pass);
      Map<String, dynamic> withRuleSet(Map<String, dynamic> ruleSet) => native(
        [node('a')],
        route: {
          'final': 'proxy',
          'rule_set': [ruleSet],
        },
      );
      await import(
        withRuleSet({'type': 'local', 'tag': 'r', 'format': 'binary', 'path': '/secret/a.srs'}),
      );
      expect(fake.configs, isEmpty);
      await import(
        withRuleSet({
          'type': 'remote',
          'tag': 'r',
          'format': 'binary',
          'url': 'https://example.com/a.srs',
          'initial_path': '/data/a.srs',
        }),
      );
      expect(fake.configs, hasLength(1));
    });

    test('不是路径的 tcp_multi_path、process_path：照样检查', () async {
      final fake = use(pass);
      await import(
        native(
          [
            node('a', more: {'tcp_multi_path': false}),
          ],
          route: {
            'final': 'proxy',
            'rules': [
              {
                'process_path': ['/usr/bin/x'],
                'outbound': 'direct',
              },
            ],
          },
        ),
      );
      expect(fake.configs, hasLength(1));
    });

    test('嵌套太深：不检查', () async {
      final fake = use(pass);
      Map<String, dynamic> rule = {
        'domain': ['example.com'],
      };
      for (var i = 0; i < 70; i++) {
        rule = {
          'type': 'logical',
          'mode': 'and',
          'rules': [rule],
        };
      }
      await import(
        native(
          [node('a')],
          route: {
            'final': 'proxy',
            'rules': [
              {...rule, 'outbound': 'direct'},
            ],
          },
        ),
      );
      expect(fake.configs, isEmpty);
    });

    test('配置太大：不检查', () async {
      final fake = use(pass);
      await import(
        native([
          node('a', more: {'password': 'p' * (KernelCheck.maxBytes + 1)}),
        ]),
      );
      expect(fake.configs, isEmpty);
    });

    test('正则太多：不检查，恶意订阅不能借它占满内存', () async {
      final fake = use(pass);
      Map<String, dynamic> withRegex(int count) => native(
        [node('a')],
        route: {
          'final': 'proxy',
          'rules': [
            for (var i = 0; i < 2; i++)
              {
                'domain_regex': [for (var j = 0; j < count ~/ 2; j++) '^r$i-$j\\.example\\.com'],
                'outbound': 'direct',
              },
          ],
        },
      );
      await import(withRegex(2000));
      expect(fake.configs, hasLength(1));
      await import(withRegex(2002));
      expect(fake.configs, hasLength(1));
    });

    test('WireGuard 端点太多：不检查', () async {
      final fake = use(pass);
      await import(native([node('a')]), input: _with100Endpoints);
      expect(fake.configs, hasLength(1));
      await import(native([node('b')]), input: _with101Endpoints);
      expect(fake.configs, hasLength(1));
      // 内核认键名不分大小写
      await import(
        native([node('c')]),
        input: (config) {
          final heavy = _with101Endpoints(config);
          return {...heavy, 'Endpoints': heavy['endpoints']}..remove('endpoints');
        },
      );
      expect(fake.configs, hasLength(1));
    });

    test('改写时出错：照常保存', () async {
      final fake = use(pass);
      final result = await import(native([node('a')]), input: _throws);
      expect(fake.configs, isEmpty);
      expect(tags(result.singBox), ['proxy', 'a', 'direct']);
    });
  });

  group('坏节点', () {
    test('报错指明某个节点：去掉它再查一次，其余不变', () async {
      final fake = use(obfsKernel);
      final result = await import(native([node('a'), node('bad', obfs: badObfs), node('b')]));
      expect(tags(result.singBox), ['proxy', 'a', 'b', 'direct']);
      expect((result.singBox.outbounds.first as SelectorOutbound).outbounds, ['a', 'b']);
      expect(result.skipped.map((s) => s.tag), ['bad']);
      expect(result.skipped.single.reason, isNot(contains('obfs')));
      expect(fake.configs, hasLength(2));
    });

    test('命令行版报错带 FATAL 前缀：同样认得出', () async {
      use((config) => obfsKernel(config, prefix: 'FATAL[0000] '));
      final result = await import(native([node('a'), node('bad', obfs: badObfs)]));
      expect(result.skipped.map((s) => s.tag), ['bad']);
    });

    test('initialize 类报错也认得出', () async {
      use((config) async {
        final i = (config['outbounds'] as List).indexWhere((o) => o['tag'] == 'bad');
        return i < 0
            ? const ConfigCheckPassed()
            : ConfigCheckRefused('initialize outbound[$i]: TLS required');
      });
      final result = await import(native([node('a'), node('bad')..remove('tls')]));
      expect(tags(result.singBox), ['proxy', 'a', 'direct']);
    });

    test('20 个字段写错得一样的节点：只查两次', () async {
      final fake = use(obfsKernel);
      final result = await import(
        native([node('a'), for (var i = 0; i < 20; i++) node('bad$i', obfs: badObfs)]),
      );
      expect(tags(result.singBox), ['proxy', 'a', 'direct']);
      expect(result.skipped, hasLength(20));
      expect(fake.configs, hasLength(2));
    });

    Map<String, dynamic> vless(String tag, String transport, {String path = '/'}) => {
      'type': 'vless',
      'tag': tag,
      'server': 'example.com',
      'server_port': 443,
      'uuid': 'bf000d23-0752-40b4-affe-68f7707a9661',
      'transport': {'type': transport, 'path': path},
    };

    // 一个字段写得对不对，要看它旁边的 type：transport.path 在 ws 里有，在 grpc 里没有
    test('报错的字段在别的传输方式里是对的：不连累用着它的好节点', () async {
      use((config) async {
        final i = (config['outbounds'] as List).indexWhere(
          (o) => ((o as Map)['transport'] as Map?)?['type'] == 'grpc',
        );
        return i < 0
            ? const ConfigCheckPassed()
            : ConfigCheckRefused(
                'decode config: outbounds[$i].transport.path: json: unknown field "path"',
              );
      });
      final result = await import(native([vless('a', 'ws'), vless('bad', 'grpc')]));
      expect(result.skipped.map((s) => s.tag), ['bad']);
    });

    test('内核不认识的传输方式：路径各不相同的节点也一次去掉', () async {
      final fake = use((config) async {
        final i = (config['outbounds'] as List).indexWhere((o) => (o as Map)['transport'] != null);
        return i < 0
            ? const ConfigCheckPassed()
            : ConfigCheckRefused(
                'decode config: outbounds[$i].transport: unknown transport type: xhttp',
              );
      });
      final result = await import(
        native([node('a'), for (var i = 0; i < 20; i++) vless('bad$i', 'xhttp', path: '/$i')]),
      );
      expect(result.skipped, hasLength(20));
      expect(fake.configs, hasLength(2));
    });

    test('不认识的类型写在大写的键名里：不连累类型写对的节点', () {
      final config = native([
        node('bad', obfs: {'Type': 'foo', 'password': 'x'}),
        node('a', obfs: {'Type': 'salamander', 'password': 'y'}),
      ]);
      expect(
        KernelCheck.badOutbounds(
          config,
          'decode config: outbounds[1].obfs: unknown obfs type: foo',
        ),
        {'bad'},
      );
    });

    test('spoof 和 server_name 相同：不连累两者不同的节点', () {
      Map<String, dynamic> trojan(String tag, String serverName) => {
        'type': 'trojan',
        'tag': tag,
        'server': 'example.com',
        'server_port': 443,
        'password': 'p',
        'tls': {'enabled': true, 'server_name': serverName, 'spoof': 'www.example.com'},
      };
      final config = native([trojan('bad', 'www.example.com'), trojan('a', 'a.example.com')]);
      expect(
        KernelCheck.badOutbounds(
          config,
          'initialize outbound[1]: `spoof` must differ from `server_name`',
        ),
        {'bad'},
      );
    });

    test('全局的 default_domain_resolver 写错：不是节点的错，不保存', () async {
      final fake = use(
        (_) async => const ConfigCheckRefused(
          'FATAL[0000] initialize outbound[1]: default domain resolver not found: x',
        ),
      );
      await expectLater(
        import(
          native([
            node('a'),
            node('b', more: {'server': '192.0.2.1'}),
          ]),
        ),
        throwsA(isA<ConfigRejectedException>()),
      );
      expect(fake.configs, hasLength(1));
    });

    test('内核加载不了 libcronet：不是节点的错，照常保存', () async {
      use(
        (_) async => const ConfigCheckRefused(
          'FATAL[0000] initialize outbound[1]: cronet: failed to load library libcronet.dll: Access is denied.',
        ),
      );
      final result = await import(native([node('a'), node('b')]));
      expect(tags(result.singBox), ['proxy', 'a', 'b', 'direct']);
      expect(result.skipped, isEmpty);
    });

    test('写成 Endpoints 的端点没有标签：去掉节点会让它换名字，不去', () {
      final config = {
        ...native([node('bad', obfs: badObfs)]),
        'Endpoints': [
          {'type': 'wireguard'},
        ],
      };
      expect(KernelCheck.badOutbounds(config, 'initialize outbound[1]: x'), isEmpty);
      (config['Endpoints'] as List).first['tag'] = 'wg';
      expect(KernelCheck.badOutbounds(config, 'initialize outbound[1]: x'), {'bad'});
    });

    test('initialize 类：只差标签和地址的一起去掉，有一处不同的留给内核判', () async {
      bool bad(Map o) => o['type'] == 'hysteria2' && !o.containsKey('tls');
      final fake = use((config) async {
        final i = (config['outbounds'] as List).indexWhere((o) => bad(o as Map));
        return i < 0
            ? const ConfigCheckPassed()
            : ConfigCheckRefused('initialize outbound[$i]: TLS required');
      });
      Map<String, dynamic> noTls(String tag) => node(tag)..remove('tls');
      final other = noTls('z')..['password'] = 'q';
      final result = await import(native([node('a'), noTls('x'), noTls('y'), other, node('b')]));
      expect(tags(result.singBox), ['proxy', 'a', 'b', 'direct']);
      expect(fake.configs.map((c) => [for (final o in c['outbounds'] as List) o['tag']]), [
        ['proxy', 'a', 'x', 'y', 'z', 'b', 'direct'],
        ['proxy', 'a', 'z', 'b', 'direct'],
        ['proxy', 'a', 'b', 'direct'],
      ]);
    });

    test('Clash 订阅里的坏节点同样去掉', () async {
      use(obfsKernel);
      final result = await import('''
port: 7890
proxies:
  - {name: a, type: hysteria2, server: a.example.com, port: 443, password: p}
  - {name: b, type: hysteria2, server: c.example.com, port: 443, password: p}
  - {name: bad, type: hysteria2, server: b.example.com, port: 443, password: p, obfs: foo, obfs-password: x}
proxy-groups:
  - {name: G, type: select, proxies: [a, b, bad]}
rules:
  - MATCH,G
''');
      expect(result.skipped.map((s) => s.tag), ['bad']);
      expect(tags(result.singBox), isNot(contains('bad')));
    });

    test('内容没变再更新一次：照样去掉坏节点，不再启动检查', () async {
      final fake = use(obfsKernel);
      final data = native([node('a'), node('bad', obfs: badObfs)]);
      await import(data);
      expect(fake.configs, hasLength(2));
      final again = await import(data);
      expect(fake.configs, hasLength(2));
      expect(tags(again.singBox), ['proxy', 'a', 'direct']);
      expect(again.skipped.map((s) => s.tag), ['bad']);
      await import(native([node('a'), node('c'), node('bad', obfs: badObfs)]));
      expect(fake.configs, hasLength(4));
    });

    test('不能跳过节点时：不用记住的坏节点，内核拒收就不保存', () async {
      final fake = use(obfsKernel);
      final singBox = SingBox.fromJson(native([node('a'), node('bad', obfs: badObfs)]));
      Future<({SingBox singBox, List<SkippedOutbound> skipped})> check({required bool canSkip}) =>
          KernelCheck.run(singBox, [], kernelInput: _same, drop: _drop, canSkip: canSkip);
      expect(tags((await check(canSkip: true)).singBox), ['proxy', 'a', 'direct']);
      expect(fake.configs, hasLength(2));
      await expectLater(check(canSkip: false), throwsA(isA<ConfigRejectedException>()));
      expect(fake.configs, hasLength(3));
    });

    test('全部通过的记录：能不能跳过节点都可以用', () async {
      final fake = use(pass);
      final singBox = SingBox.fromJson(native([node('a')]));
      for (final canSkip in [true, false]) {
        await KernelCheck.run(singBox, [], kernelInput: _same, drop: _drop, canSkip: canSkip);
      }
      expect(fake.configs, hasLength(1));
    });
  });

  group('整份配置有错：不保存', () {
    Future<void> rejected(Object data, {KernelInput input = _same}) async {
      await expectLater(import(data, input: input), throwsA(isA<ConfigRejectedException>()));
    }

    test('报错在出站以外', () async {
      use((_) async => const ConfigCheckRefused('default outbound not found: 没有'));
      await rejected(native([node('a')]));
    });

    test('后面的文字里才出现 outbounds[1]：不当成坏节点', () async {
      use(
        (_) async => const ConfigCheckRefused('initialize router: rule[1]: outbounds[1].obfs: x'),
      );
      await rejected(native([node('a'), node('b')]));
    });

    test('坏的是分组', () async {
      use((_) async => const ConfigCheckRefused('decode config: outbounds[0].interval: invalid'));
      await rejected(native([node('a'), node('b')]));
    });

    test('坏的是 App 追加的出站', () async {
      final fake = use((_) async => const ConfigCheckRefused('initialize outbound[3]: x'));
      await rejected(native([node('a')]), input: _appendBlock);
      expect((fake.configs.single['outbounds'] as List).length, 4);
    });

    test('坏节点的标签重复', () async {
      use(obfsKernel);
      final data = native([node('a'), node('bad', obfs: badObfs)]);
      (data['outbounds'] as List).add(node('bad'));
      await rejected(data);
    });

    test('留下的出站里有没标签的：去掉前面的会让它换名字', () async {
      use(obfsKernel);
      await rejected(
        native(
          [node('bad', obfs: badObfs), node('a')],
          route: {'final': '3'},
          extra: [
            {'type': 'direct', 'tag': ''},
          ],
        ),
      );
    });

    test('去掉以后默认出站会改走直连', () async {
      use(obfsKernel);
      await rejected(native([node('bad', obfs: badObfs)], route: {'final': 'bad'}));
    });

    test('异常和日志里没有节点名，也没有内核的原文', () async {
      const secret = 'https://example.com/?token=abc';
      use(obfsKernel);
      Object? error;
      try {
        await import(native([node(secret, obfs: badObfs)], route: {'final': secret}));
      } catch (e) {
        error = e;
      }
      expect(error, isA<ConfigRejectedException>());
      expect('$error${logs.join()}', isNot(contains('token')));
      expect('$error${logs.join()}', isNot(contains('unknown obfs')));
    });

    test('去掉节点时的日志只有个数，没有节点名', () async {
      use(obfsKernel);
      await import(native([node('a'), node('token-abc', obfs: badObfs)]));
      expect(logs.join(), isNot(contains('token-abc')));
      expect(logs.join(), isNot(contains('unknown obfs')));
    });
  });

  group('检查没有完成：照常保存，已经查出的坏节点去掉', () {
    test('第一次就没有完成', () async {
      use((_) async => const ConfigCheckIncomplete('timeout'));
      final result = await import(native([node('a'), node('bad', obfs: badObfs)]));
      expect(tags(result.singBox), ['proxy', 'a', 'bad', 'direct']);
      expect(result.skipped, isEmpty);
      expect(logs.where((l) => l.contains('内核检查')), hasLength(1));
    });

    for (final (how, stop) in [
      ('没有完成', (_) async => const ConfigCheckIncomplete('x')),
      ('平台抛出异常', (_) => throw StateError('没有这个方法')),
    ]) {
      test('去掉一个之后第二次$how：保存去掉它的那一份，下次更新重新检查', () async {
        var n = 0;
        final fake = use(
          (config) async => ++n == 1 ? await obfsKernel(config) : await stop(config),
        );
        final data = native([node('a'), node('bad', obfs: badObfs)]);
        final result = await import(data);
        expect(tags(result.singBox), ['proxy', 'a', 'direct']);
        expect(result.skipped.map((s) => s.tag), ['bad']);

        await import(data);
        expect(tags(SingBox.fromJson(fake.configs[2])), contains('bad'));
      });
    }

    test('没有完成的不记住：下次更新重新检查', () async {
      final fake = use((_) async => const ConfigCheckIncomplete('timeout'));
      final data = native([node('a')]);
      await import(data);
      await import(data);
      expect(fake.configs, hasLength(2));
    });

    test('平台抛出异常：照常保存', () async {
      use((_) => throw StateError('没有这个方法'));
      final result = await import(native([node('a')]));
      expect(tags(result.singBox), ['proxy', 'a', 'direct']);
    });

    test('最多启动 10 次，含最后确认的一次', () async {
      List<Map<String, dynamic>> nodes(int bad) => [
        node('a'),
        for (var i = 0; i < bad; i++) node('bad$i', obfs: {'type': 'foo$i'}),
      ];
      var fake = use(obfsKernel);
      final nine = await import(native(nodes(9)));
      expect(fake.configs, hasLength(10));
      expect(nine.skipped, hasLength(9));
      fake = use(obfsKernel);
      final ten = await import(native(nodes(10)));
      expect(fake.configs, hasLength(10));
      expect(ten.skipped, hasLength(10));
      expect(tags(ten.singBox), ['proxy', 'a', 'direct']);
    });

    test('时限是几次合起来算的：每次传剩下的', () async {
      final fake = use((config) async {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        return obfsKernel(config);
      });
      await import(native([node('a'), node('bad', obfs: badObfs)]));
      expect(fake.timeouts, hasLength(2));
      expect(fake.timeouts.first, lessThanOrEqualTo(KernelCheck.budget));
      expect(
        fake.timeouts.last,
        lessThanOrEqualTo(fake.timeouts.first - const Duration(milliseconds: 200)),
      );
    });
  });

  test('两个订阅同时更新：检查排队，前一个失败不影响后一个', () async {
    var first = true;
    final fake = use((config) async {
      await Future<void>.delayed(const Duration(milliseconds: 30));
      if (first) {
        first = false;
        return const ConfigCheckRefused('foo: json: unknown field "foo"');
      }
      return const ConfigCheckPassed();
    });
    final a = import(native([node('a')]));
    final b = import(native([node('b')]));
    await expectLater(a, throwsA(isA<ConfigRejectedException>()));
    expect(tags((await b).singBox), contains('b'));
    expect(fake.maxRunning, 1);
    expect(fake.configs, hasLength(2));
  });

  test('原生配置读不进模型、走回退路径时：节点有错也不保存', () async {
    use(obfsKernel);
    final data = native([node('a'), node('b'), node('bad', obfs: badObfs)]);
    // 端口写成字符串：模型读不进，整份走回退路径
    (data['dns'] as Map)['servers'] = <dynamic>[];
    (data['dns'] as Map)['rules'] = <dynamic>[];
    (data['outbounds'] as List).add({
      'type': 'trojan',
      'tag': 't',
      'server': 'example.com',
      'server_port': '443',
      'password': 'p',
    });
    await expectLater(import(data), throwsA(isA<ConfigRejectedException>()));
  });

  test('更新时分组选着的节点内核不认、接下来会用直连：不保存，内容没变再更新一次也一样', () async {
    use(obfsKernel);
    final config = native(
      [node('a'), node('bad', obfs: badObfs)],
      extra: [
        {
          'type': 'selector',
          'tag': 'pick',
          'outbounds': ['direct', 'bad', 'a'],
        },
      ],
    );
    final dir = await Directory.systemTemp.createTemp('fsb_check');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/a.json')..writeAsStringSync(jsonEncode(config));
    Future<SubscriptionFetchResult> update(Map<String, String> selected) => ProfileService()
        .fetchAndParse(link: Uri.file(file.path), kernelInput: _same, selected: selected);

    for (var i = 0; i < 2; i++) {
      await expectLater(update({'pick': 'bad'}), throwsA(isA<SelectedNodeRejectedException>()));
      for (final other in ['a', 'direct']) {
        expect((await update({'pick': other})).skippedOutbounds.map((s) => s.tag), ['bad']);
      }
    }
  });

  test('选着的节点先按本地规则去掉、默认节点再被内核指出，接下来会用直连：不保存', () async {
    use(obfsKernel);
    final config = native(
      [
        node('a'),
        node('b', obfs: badObfs),
        {
          'type': 'shadowsocks',
          'tag': 'bad',
          'server': 'bad.example.com',
          'server_port': 443,
          'method': '2022-blake3-aes-128-gcm',
          'password': 'bad-key',
        },
      ],
      extra: [
        {
          'type': 'selector',
          'tag': 'pick',
          'outbounds': ['b', 'inner', 'bad', 'a'],
        },
        {
          'type': 'selector',
          'tag': 'inner',
          'outbounds': ['a', 'direct'],
        },
      ],
    );
    final dir = await Directory.systemTemp.createTemp('fsb_check');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/a.json')..writeAsStringSync(jsonEncode(config));
    Future<SubscriptionFetchResult> update(Map<String, String> selected) => ProfileService()
        .fetchAndParse(link: Uri.file(file.path), kernelInput: _same, selected: selected);

    await expectLater(
      update({'pick': 'bad', 'inner': 'direct'}),
      throwsA(isA<SelectedNodeRejectedException>().having((e) => e.group, 'group', 'pick')),
    );
    final saved = await update({'pick': 'bad', 'inner': 'a'});
    expect(saved.skippedOutbounds.map((s) => s.tag), ['bad', 'b']);
  });

  test('fetchAndParse 把检查接上：节点数和跳过的节点按检查后的算', () async {
    use(obfsKernel);
    final dir = await Directory.systemTemp.createTemp('fsb_check');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/a.json')
      ..writeAsStringSync(jsonEncode(native([node('a'), node('bad', obfs: badObfs)])));
    final result = await ProfileService().fetchAndParse(
      link: Uri.file(file.path),
      kernelInput: _same,
    );
    expect(result.outboundsCount, 1);
    expect(result.skippedOutbounds.map((s) => s.tag), ['bad']);
  });
}

Map<String, dynamic> _with100Endpoints(Map<String, dynamic> config) => _withEndpoints(config, 100);
Map<String, dynamic> _with101Endpoints(Map<String, dynamic> config) => _withEndpoints(config, 101);
Map<String, dynamic> _withEndpoints(Map<String, dynamic> config, int count) => {
  ...config,
  'endpoints': [
    for (var i = 0; i < count; i++) {'type': 'wireguard', 'tag': 'wg$i'},
  ],
};
