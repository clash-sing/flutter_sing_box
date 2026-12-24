// test/tool/core_version_test.dart —— 内核版本与版本化 schema 路径解析单测
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/src/core_version.dart';

void main() {
  group('schema 路径推导与文件名解析', () {
    test('schemaRelativePathForVersion 与 schemaAssetKeyForVersion 拼接正确', () {
      expect(schemaRelativePathForVersion('1.14.9'), 'assets/schemas/singbox-schema_1.14.9.json');
      expect(
        schemaAssetKeyForVersion('1.14.9'),
        'packages/flutter_sing_box/assets/schemas/singbox-schema_1.14.9.json',
      );
    });

    test('tryParseVersionFromSchemaPath 识别版本化文件名并忽略非版本化路径', () {
      expect(tryParseVersionFromSchemaPath('assets/schemas/singbox-schema_1.14.9.json'), '1.14.9');
      expect(
        tryParseVersionFromSchemaPath(r'assets\schemas\singbox-schema_1.15.0-beta.1.json'),
        '1.15.0-beta.1',
      );
      expect(tryParseVersionFromSchemaPath('test/tool/fixtures/mini_schema.json'), isNull);
    });
  });

  group('parseLibboxVersionFromGradle', () {
    test('正常提取正式版、预发布版及历史坐标的 libbox 版本号', () {
      const stableGradle = '''
dependencies {
    implementation("com.github.singbox-libbox:libbox-android:1.14.10")
}
''';
      expect(parseLibboxVersionFromGradle(stableGradle), '1.14.10');

      const preReleaseGradle = '''
dependencies {
    implementation("com.github.singbox-libbox:libbox-android:1.15.0-beta.1")
}
''';
      expect(parseLibboxVersionFromGradle(preReleaseGradle), '1.15.0-beta.1');

      const legacyGradle = '''
dependencies {
    implementation("com.github.singbox-android:libbox:1.14.9")
}
''';
      expect(parseLibboxVersionFromGradle(legacyGradle), '1.14.9');
    });

    test('缺少 libbox 声明时抛出 FormatException', () {
      expect(
        () => parseLibboxVersionFromGradle('dependencies { implementation("foo:bar:1.0.0") }'),
        throwsFormatException,
      );
    });

    test('存在多个不同 libbox 版本时抛出 FormatException', () {
      const conflictGradle = '''
dependencies {
    implementation("com.github.singbox-libbox:libbox-android:1.14.4")
    implementation("com.github.singbox-libbox:libbox-android:1.14.10")
}
''';
      expect(() => parseLibboxVersionFromGradle(conflictGradle), throwsFormatException);
    });
  });

  group('parseLibboxVersionFromSwiftPackage 与 parseLibboxVersionFromPodspec', () {
    test('正常提取 Package.swift 中的 libboxVersion，缺失或冲突时抛 FormatException', () {
      expect(
        parseLibboxVersionFromSwiftPackage('let libboxVersion: Version = "1.14.10"'),
        '1.14.10',
      );
      expect(
        parseLibboxVersionFromSwiftPackage('let libboxVersion = "1.15.0-beta.1"'),
        '1.15.0-beta.1',
      );
      expect(
        () => parseLibboxVersionFromSwiftPackage('let other = "1.0.0"'),
        throwsFormatException,
      );
      expect(
        () => parseLibboxVersionFromSwiftPackage(
          'let libboxVersion = "1.14.9"\nlet libboxVersion = "1.14.10"',
        ),
        throwsFormatException,
      );
    });

    test('正常提取 podspec 中的 libbox_version，缺失或冲突时抛 FormatException', () {
      expect(parseLibboxVersionFromPodspec("libbox_version = '1.14.10'"), '1.14.10');
      expect(parseLibboxVersionFromPodspec("libbox_version = '1.15.0-beta.1'"), '1.15.0-beta.1');
      expect(() => parseLibboxVersionFromPodspec("s.version = '4.2.3'"), throwsFormatException);
      expect(
        () =>
            parseLibboxVersionFromPodspec("libbox_version = '1.14.9'\nlibbox_version = '1.14.10'"),
        throwsFormatException,
      );
    });
  });

  group('parseSingBoxVersionFromGoBinary', () {
    test('从 Go BuildInfo 主模块行提取 sing-box 版本，不受前后其它版本号干扰', () {
      final payload = Uint8List.fromList([
        0x00,
        0xFF,
        0x01,
        ...utf8.encode(
          'deprecated in 1.14.0\n'
          'path\tgithub.com/sagernet/sing-box/cmd/sing-box\n'
          'mod\tgithub.com/sagernet/sing-box\tv1.14.9\t\n'
          'dep\tgithub.com/sagernet/sing-quic\tv1.14.27\th1:abc\n',
        ),
        0x00,
        0xFE,
      ]);

      expect(parseSingBoxVersionFromGoBinary(payload), '1.14.9');
    });

    test('缺少主模块标记时返回 null', () {
      final payload = Uint8List.fromList(
        utf8.encode('dep\tgithub.com/sagernet/sing-quic\tv1.14.9\t\n'),
      );

      expect(parseSingBoxVersionFromGoBinary(payload), isNull);
    });
  });
}
