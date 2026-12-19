import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_sing_box/flutter_sing_box.dart' hide Inbound, Outbound, RuleSet, SingBox;
import 'package:flutter_sing_box/src/data/models/singbox/gen/index.dart';
import 'package:flutter_test/flutter_test.dart';

/// 订阅里没有 select 分组、或节点全被跳过时的导入结果。
///
/// 回退路径（Clash、Base64）用模板的路由，默认出站要落到一个 selector 上。
/// 订阅没有 select 分组时补一个，成员是订阅的分组和节点；补出的分组内核会
/// 拒收时不补，照旧报错。有节点被跳过、又没有能走代理的节点剩下时导入失败
/// （不论有没有 select 分组），报错与原生配置一致，写明跳过的节点和原因。
void main() {
  setUpAll(() {
    // _fixSingBoxConfig 经 rootBundle 加载内置模板；按 asset key 读仓库内真实文件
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
  - {name: node-a, type: trojan, server: 192.0.2.1, port: 443, password: pw, sni: example.com}
  - {name: node-b, type: trojan, server: 192.0.2.2, port: 443, password: pw, sni: example.com}
''';

  Map<String, dynamic> byTag(SingBox singBox) => {
    for (final outbound in singBox.toJson()['outbounds'] as List)
      outbound['tag'] as String: outbound,
  };

  Future<String> errorOf(Object data) async {
    try {
      await SingBoxConfigProvider.provide(data);
    } catch (e) {
      return e.toString();
    }
    fail('应当导入失败');
  }

  /// 默认出站和路由规则指向的出站都存在。
  void expectRouteResolves(SingBox singBox) {
    final tags = byTag(singBox).keys.toSet();
    expect(tags, contains(singBox.route.final_));
    for (final rule in singBox.route.rules ?? []) {
      if (rule.outbound case final String outbound) expect(tags, contains(outbound));
    }
  }

  group('Clash 订阅没有 select 分组', () {
    test('只有 url-test 分组：补一个 selector 当默认出站，url-test 分组排第一（默认选中），节点也能手动选', () async {
      final singBox = await SingBoxConfigProvider.provide('''$nodes
proxy-groups:
  - {name: auto, type: url-test, proxies: [node-a, node-b], url: 'https://www.gstatic.com/generate_204', interval: 300}
''');
      final outbounds = byTag(singBox);
      expect(singBox.route.final_, FlutterSingBoxConstants.defaultGroup);
      expect(outbounds[FlutterSingBoxConstants.defaultGroup]['type'], 'selector');
      expect(outbounds[FlutterSingBoxConstants.defaultGroup]['outbounds'], [
        'auto',
        'node-a',
        'node-b',
      ]);
      expect(outbounds['auto']['outbounds'], ['node-a', 'node-b']);
      expectRouteResolves(singBox);
    });

    test('只有 load-balance 分组（没有对应的出站类型，不转换）：补的 selector 成员是节点', () async {
      final singBox = await SingBoxConfigProvider.provide('''$nodes
proxy-groups:
  - {name: balance, type: load-balance, proxies: [node-a, node-b], url: 'https://www.gstatic.com/generate_204', interval: 300}
''');
      final outbounds = byTag(singBox);
      expect(singBox.route.final_, FlutterSingBoxConstants.defaultGroup);
      expect(outbounds[FlutterSingBoxConstants.defaultGroup]['outbounds'], ['node-a', 'node-b']);
      expect(outbounds.keys, isNot(contains('balance')));
      expectRouteResolves(singBox);
    });

    test('url-test 分组没有成员：去掉这个组，补的 selector 成员是节点', () async {
      final singBox = await SingBoxConfigProvider.provide('''$nodes
proxy-groups:
  - {name: auto, type: url-test, proxies: [], url: 'https://www.gstatic.com/generate_204', interval: 300}
''');
      final outbounds = byTag(singBox);
      expect(singBox.route.final_, FlutterSingBoxConstants.defaultGroup);
      expect(outbounds[FlutterSingBoxConstants.defaultGroup]['outbounds'], ['node-a', 'node-b']);
      expect(outbounds.keys, isNot(contains('auto')));
      expectRouteResolves(singBox);
    });

    test('没写 proxy-groups：按没有分组处理，补的 selector 成员是节点', () async {
      final singBox = await SingBoxConfigProvider.provide(nodes);
      expect(singBox.route.final_, FlutterSingBoxConstants.defaultGroup);
      expect(byTag(singBox)[FlutterSingBoxConstants.defaultGroup]['outbounds'], [
        'node-a',
        'node-b',
      ]);
      expectRouteResolves(singBox);
    });

    test('有 select 分组时不补：默认出站仍是订阅自己的 select 分组', () async {
      final singBox = await SingBoxConfigProvider.provide('''$nodes
proxy-groups:
  - {name: 节点选择, type: select, proxies: [auto, node-a, node-b]}
  - {name: auto, type: url-test, proxies: [node-a, node-b], url: 'https://www.gstatic.com/generate_204', interval: 300}
''');
      expect(singBox.route.final_, '节点选择');
      expect(byTag(singBox).keys, isNot(contains(FlutterSingBoxConstants.defaultGroup)));
    });

    test('节点与没有成员的 url-test 分组同名、另有 select 分组：不补分组，照常导入', () async {
      final singBox = await SingBoxConfigProvider.provide('''
proxies:
  - {name: auto, type: trojan, server: 192.0.2.1, port: 443, password: pw, sni: example.com}
  - {name: node-b, type: trojan, server: 192.0.2.2, port: 443, password: pw, sni: example.com}
proxy-groups:
  - {name: auto, type: url-test, proxies: [missing], url: 'https://www.gstatic.com/generate_204', interval: 300}
  - {name: choice, type: select, proxies: [auto, node-b]}
''');
      expect(singBox.route.final_, 'choice');
      expect(byTag(singBox).keys, isNot(contains(FlutterSingBoxConstants.defaultGroup)));
      expectRouteResolves(singBox);
    });
  });

  group('节点全被跳过', () {
    final badSs =
        'ss://${base64Url.encode(utf8.encode('2022-blake3-aes-128-gcm:bad-key'))}@192.0.2.3:443';
    const prefix = 'Invalid nodes cannot be skipped: no usable proxy outbound left (skipped: ';

    test('Clash 订阅：报错写明没有能用的节点，以及每个跳过的节点、类型和原因', () async {
      final message = await errorOf('''
proxies:
  - {name: node-bad-1, type: ss, server: 192.0.2.3, port: 443, cipher: 2022-blake3-aes-128-gcm, password: bad-key}
  - {name: node-bad-2, type: ss, server: 192.0.2.4, port: 443, cipher: 2022-blake3-aes-128-gcm, password: bad-key}
proxy-groups:
  - {name: 节点选择, type: select, proxies: [node-bad-1, node-bad-2]}
''');
      expect(message, contains(prefix));
      expect(message, contains('node-bad-1 (shadowsocks): '));
      expect(message, contains('node-bad-2 (shadowsocks): '));
    });

    test('Base64 订阅：同样的报错', () async {
      final message = await errorOf(
        base64.encode(utf8.encode(['$badSs#node-bad-1', '$badSs#node-bad-2'].join('\n'))),
      );
      expect(message, contains(prefix));
      expect(message, contains('node-bad-1 (shadowsocks): '));
      expect(message, contains('node-bad-2 (shadowsocks): '));
    });
  });

  group('补不出可用的默认分组时导入失败，报错与不补分组时一致', () {
    const noElement = 'Bad state: No element';

    /// 读不进模型的原生配置（tun 入站没写 tag），走回退路径。
    Map<String, dynamic> nativeFallback(List<Map<String, dynamic>> outbounds) => {
      'inbounds': [
        {
          'type': 'tun',
          'address': ['172.19.0.1/30'],
        },
      ],
      'outbounds': outbounds,
    };
    const trojan = {
      'type': 'trojan',
      'tag': 'node-a',
      'server': '192.0.2.1',
      'server_port': 443,
      'password': 'pw',
    };

    test('原生配置回退：没有 selector 时不补分组（url-test 的成员都是直连）', () async {
      final message = await errorOf(
        nativeFallback([
          {
            'type': 'urltest',
            'tag': 'auto',
            'outbounds': ['direct', 'local'],
          },
          {'type': 'direct', 'tag': 'direct'},
          {'type': 'direct', 'tag': 'local'},
          trojan,
        ]),
      );
      expect(message, contains(noElement));
    });

    test('原生配置回退（JSON 字符串）：没有 selector 时不补分组（直连出站的标签不是 direct）', () async {
      final message = await errorOf(
        jsonEncode(
          nativeFallback([
            {'type': 'direct', 'tag': 'bypass'},
            trojan,
          ]),
        ),
      );
      expect(message, contains(noElement));
    });

    test('节点与分组同名：出站标签会重复，不补分组', () async {
      final message = await errorOf('''
proxies:
  - {name: auto, type: trojan, server: 192.0.2.1, port: 443, password: pw, sni: example.com}
  - {name: node-b, type: trojan, server: 192.0.2.2, port: 443, password: pw, sni: example.com}
proxy-groups:
  - {name: auto, type: url-test, proxies: [node-b], url: 'https://www.gstatic.com/generate_204', interval: 300}
''');
      expect(message, contains(noElement));
    });

    test('节点与分组同名、分组因没有成员被删：删组前标签已重复，不补分组', () async {
      final message = await errorOf('''
proxies:
  - {name: auto, type: trojan, server: 192.0.2.1, port: 443, password: pw, sni: example.com}
  - {name: node-b, type: trojan, server: 192.0.2.2, port: 443, password: pw, sni: example.com}
proxy-groups:
  - {name: auto, type: url-test, proxies: [missing], url: 'https://www.gstatic.com/generate_204', interval: 300}
''');
      expect(message, contains(noElement));
    });

    test('两个同名 url-test 分组、其中一个因没有成员被删：删组前标签已重复，不补分组', () async {
      final message = await errorOf('''$nodes
proxy-groups:
  - {name: auto, type: url-test, proxies: [missing], url: 'https://www.gstatic.com/generate_204', interval: 300}
  - {name: auto, type: url-test, proxies: [node-b], url: 'https://www.gstatic.com/generate_204', interval: 300}
''');
      expect(message, contains(noElement));
    });

    test('分组的成员被删后变空、递归删组带走同名节点：删组前标签已重复，不补分组', () async {
      final message = await errorOf('''
proxies:
  - {name: auto, type: trojan, server: 192.0.2.1, port: 443, password: pw, sni: example.com}
  - {name: node-b, type: trojan, server: 192.0.2.2, port: 443, password: pw, sni: example.com}
proxy-groups:
  - {name: child, type: url-test, proxies: [missing], url: 'https://www.gstatic.com/generate_204', interval: 300}
  - {name: auto, type: url-test, proxies: [child], url: 'https://www.gstatic.com/generate_204', interval: 300}
''');
      expect(message, contains(noElement));
    });

    test('分组名是 direct：与补入的 direct 出站重复，不补分组', () async {
      final message = await errorOf('''$nodes
proxy-groups:
  - {name: direct, type: url-test, proxies: [node-a, node-b], url: 'https://www.gstatic.com/generate_204', interval: 300}
''');
      expect(message, contains(noElement));
    });

    test('url-test 分组的成员是另一个 url-test 分组：不补分组', () async {
      final message = await errorOf('''$nodes
proxy-groups:
  - {name: auto, type: url-test, proxies: [inner, node-a], url: 'https://www.gstatic.com/generate_204', interval: 300}
  - {name: inner, type: url-test, proxies: [node-a, node-b], url: 'https://www.gstatic.com/generate_204', interval: 300}
''');
      expect(message, contains(noElement));
    });

    test('节点名是空字符串：不补分组', () async {
      final message = await errorOf('''
proxies:
  - {name: "", type: trojan, server: 192.0.2.1, port: 443, password: pw}
proxy-groups: []
''');
      expect(message, contains(noElement));
    });
  });

  test('节点全被跳过、只剩没有成员的 select 分组：同样报没有能用的节点（这样的配置内核拒收）', () async {
    final message = await errorOf('''
proxies:
  - {name: node-bad, type: ss, server: 192.0.2.3, port: 443, cipher: 2022-blake3-aes-128-gcm, password: bad-key}
proxy-groups:
  - {name: choice, type: select, proxies: []}
''');
    expect(
      message,
      contains(
        'Invalid nodes cannot be skipped: no usable proxy outbound left (skipped: node-bad (shadowsocks): ',
      ),
    );
  });
}
