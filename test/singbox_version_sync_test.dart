// test/singbox_version_sync_test.dart —— sing-box 内核版本四方同步门禁：
// 锁定 Android libbox、Windows 双架构 sing-box.exe、assets/schemas/ 单文件版本化
// schema 与 lib/src/data/models/singbox/gen/ 生成模型严格同步，任一环节遗漏即在
// flutter test 与 CI 阶段直接拦截。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_sing_box/flutter_sing_box.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../tool/src/core_version.dart';
import '../tool/src/dart_emitter.dart';
import '../tool/src/names.dart';
import '../tool/src/schema_ir.dart';

void main() {
  late final String libboxVer;

  setUpAll(() {
    libboxVer = readLibboxVersion();
  });

  group('sing-box 内核版本四方同步门禁', () {
    test('Android libbox 版本与生成常量及 Windows getSingBoxVersion 一致', () async {
      const fixHint =
          '请放置对应版本 schema 文件并删旧文件后运行：'
          'dart run tool/gen_models.dart && dart run build_runner build';
      expect(
        kSingBoxVersion,
        libboxVer,
        reason:
            'android/build.gradle.kts 的 libbox 版本 ($libboxVer) 与生成常量 '
            'kSingBoxVersion ($kSingBoxVersion) 不一致。$fixHint',
      );
      expect(
        kSingBoxSchemaAsset,
        schemaAssetKeyForVersion(libboxVer),
        reason:
            'kSingBoxSchemaAsset 未指向当前 libbox 版本 '
            '($libboxVer) 对应的 schema 资产路径。$fixHint',
      );
      expect(
        await FlutterSingBoxWindows().getSingBoxVersion(),
        libboxVer,
        reason: 'FlutterSingBoxWindows.getSingBoxVersion() 与 libbox ($libboxVer) 不一致。',
      );
    });

    test('assets/schemas/ 下有且仅有当前 libbox 版本对应的唯一 schema 文件', () {
      final schemaDir = Directory(kSchemaDir);
      expect(schemaDir.existsSync(), isTrue, reason: '缺少 $kSchemaDir 目录');

      final entries =
          schemaDir
              .listSync()
              .map((e) => p.basename(e.path))
              // 忽略 macOS/Linux 系统隐藏文件（如 .DS_Store）
              .where((name) => !name.startsWith('.'))
              .toList()
            ..sort();

      final expectedName = '$kSchemaFilePrefix$libboxVer$kSchemaFileSuffix';
      expect(
        entries,
        [expectedName],
        reason:
            '$kSchemaDir 下必须有且仅有唯一当前版本 schema 文件 [$expectedName]'
            '（实际为 $entries）。升级内核请放入新版本文件并删除旧版本文件，'
            '避免多份 schema 打进宿主 App 安装包。',
      );
    });

    test('Windows 双架构 sing-box.exe 内嵌版本与 Android libbox 一致', () {
      for (final arch in const ['amd64', 'arm64']) {
        final exePath = 'assets/windows/$arch/sing-box.exe';
        final exeFile = File(exePath);
        expect(exeFile.existsSync(), isTrue, reason: '缺少 Windows 打包内核：$exePath');

        final exeVer = parseSingBoxVersionFromGoBinary(exeFile.readAsBytesSync());
        expect(
          exeVer,
          libboxVer,
          reason:
              '$exePath 内嵌 Go 主模块版本 ($exeVer) 与 android/build.gradle.kts '
              'libbox 版本 ($libboxVer) 不一致，请同步替换 Windows 双架构 sing-box.exe。',
        );
      }
    });

    test('macOS Package.swift 声明的 Libbox 版本与 Android libbox 一致', () {
      const packagePath = 'macos/flutter_sing_box/Package.swift';
      final packageFile = File(packagePath);
      expect(packageFile.existsSync(), isTrue, reason: '缺少 $packagePath');
      expect(
        parseLibboxVersionFromSwiftPackage(packageFile.readAsStringSync()),
        libboxVer,
        reason: '$packagePath 中的 libboxVersion 与 Android libbox ($libboxVer) 不一致。',
      );

      const podspecPath = 'macos/flutter_sing_box.podspec';
      final podspecFile = File(podspecPath);
      expect(podspecFile.existsSync(), isTrue, reason: '缺少 $podspecPath');
      expect(
        podspecFile.readAsStringSync(),
        contains('flutter_sing_box/Package.swift'),
        reason: '$podspecPath 应从 Package.swift 动态读取版本号，避免重复维护。',
      );
    });

    test('iOS / macOS podspec 版本号与 pubspec.yaml 一致', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      final pubspecVer = RegExp(
        r'^version:\s*(\S+)',
        multiLine: true,
      ).firstMatch(pubspec)?.group(1);
      expect(pubspecVer, isNotNull, reason: 'pubspec.yaml 中未找到 version 字段');

      for (final podspecPath in const [
        'macos/flutter_sing_box.podspec',
        'ios/flutter_sing_box.podspec',
      ]) {
        final content = File(podspecPath).readAsStringSync();
        final podVer = RegExp(r"s\.version\s*=\s*'([^']+)'").firstMatch(content)?.group(1);
        expect(
          podVer,
          pubspecVer,
          reason: '$podspecPath 的 s.version ($podVer) 与 pubspec.yaml ($pubspecVer) 不一致。',
        );
      }
    });

    test('gen/ 已提交模型代码与当前版本 schema 生成结果完全一致', () {
      const fixHint = '请运行 dart run tool/gen_models.dart && dart run build_runner build';
      final schemaPath = schemaRelativePathForVersion(libboxVer);
      final schema = jsonDecode(File(schemaPath).readAsStringSync()) as Map<String, dynamic>;
      final ir = buildIr(
        schema,
        outboundWhitelist: outboundWhitelist,
        inboundWhitelist: inboundWhitelist,
      );
      final expected = emitDart(ir, coreVersion: libboxVer);

      const genRoot = 'lib/src/data/models/singbox/gen';
      final genDir = Directory(genRoot);
      expect(genDir.existsSync(), isTrue, reason: '缺少生成目录 $genRoot');

      final actual = <String, String>{};
      final rootAbs = genDir.absolute.path;
      final prefix = rootAbs.endsWith(Platform.pathSeparator)
          ? rootAbs
          : '$rootAbs${Platform.pathSeparator}';
      for (final entity in genDir.listSync(recursive: true)) {
        if (entity is! File) continue;
        final path = entity.path;
        if (!path.endsWith('.dart') || path.endsWith('.g.dart')) continue;
        final rel = entity.absolute.path.substring(prefix.length).replaceAll('\\', '/');
        actual[rel] = entity.readAsStringSync().replaceAll('\r\n', '\n');
      }

      final actualKeys = actual.keys.toList()..sort();
      final expectedKeys = expected.keys.toList()..sort();
      expect(
        actualKeys,
        expectedKeys,
        reason: '$genRoot 文件清单与 $schemaPath 生成结果不一致（存在缺失或残留旧文件）。$fixHint',
      );

      for (final key in expectedKeys) {
        expect(
          actual[key],
          expected[key]!.replaceAll('\r\n', '\n'),
          reason: '$genRoot/$key 内容与 $schemaPath 生成结果不一致。$fixHint',
        );
      }
    });
  });
}
