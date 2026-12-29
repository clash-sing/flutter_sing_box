// test/singbox_version_sync_test.dart —— sing-box 内核版本四方同步门禁：
// 锁定 Android libbox、macOS Libbox、assets/schemas/ 单文件版本化 schema 与
// lib/src/data/models/singbox/gen/ 生成模型严格同步；Windows 双架构 sing-box.exe 单独声明
// 版本（WindowsConstants.singBoxVersion），与 libbox 同一个次版本、不低于它。任一环节遗漏即在
// flutter test 与 CI 阶段直接拦截。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_sing_box/flutter_sing_box.dart';
import 'package:flutter_sing_box/src/constants/windows_constants.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart';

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
    test('Android libbox 版本与生成常量一致', () {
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
    });

    test('Windows 内核与 libbox 同一个次版本，补丁号不低于它', () async {
      const windowsVer = WindowsConstants.singBoxVersion;
      expect(await FlutterSingBoxWindows().getSingBoxVersion(), windowsVer);

      // 配置模型和 schema 按 libbox 的版本生成，次版本不同时格式可能对不上
      final libbox = Version.parse(libboxVer);
      final windows = Version.parse(windowsVer);
      const hint = 'Windows $windowsVer';
      expect(
        (windows.major, windows.minor),
        (libbox.major, libbox.minor),
        reason: '$hint，libbox $libboxVer',
      );
      expect(windows >= libbox, isTrue, reason: '$hint，libbox $libboxVer');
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

    test('Windows 双架构 sing-box.exe 内嵌版本与声明的版本一致', () {
      for (final arch in const ['amd64', 'arm64']) {
        final exePath = 'assets/windows/$arch/sing-box.exe';
        final exeFile = File(exePath);
        expect(exeFile.existsSync(), isTrue, reason: '缺少 Windows 打包内核：$exePath');

        final exeVer = parseSingBoxVersionFromGoBinary(exeFile.readAsBytesSync());
        expect(
          exeVer,
          WindowsConstants.singBoxVersion,
          reason:
              '$exePath 内嵌 Go 主模块版本 ($exeVer) 与 WindowsConstants.singBoxVersion '
              '(${WindowsConstants.singBoxVersion}) 不一致，请同步替换 Windows 双架构 sing-box.exe。',
        );
      }
    });

    test('macOS Package.swift 与 podspec 声明的 Libbox 版本与 Android libbox 一致', () {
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
        parseLibboxVersionFromPodspec(podspecFile.readAsStringSync()),
        libboxVer,
        reason: '$podspecPath 中的 libbox_version 与 Android libbox ($libboxVer) 不一致。',
      );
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
