// tool/src/core_version.dart —— 纯 Dart，禁止 Flutter import
//
// 以 android/build.gradle.kts 中的 libbox 依赖作为 schema、生成模型与 Windows 内核的版本来源，
// 并提供版本化 schema 文件路径推导与 Windows Go 二进制 BuildInfo 版本解析。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// 内置 sing-box JSON Schema 目录相对路径。
const String kSchemaDir = 'assets/schemas';

/// 版本化 schema 文件名前缀。
const String kSchemaFilePrefix = 'singbox-schema_';

/// 版本化 schema 文件名后缀。
const String kSchemaFileSuffix = '.json';

final RegExp _schemaFileNamePattern = RegExp(
  r'^singbox-schema_([0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.]+)?)\.json$',
);

final RegExp _libboxDependencyPattern = RegExp(
  r'com\.github\.(?:singbox-libbox:libbox-android|singbox-android:libbox):([0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.]+)?)',
);

final RegExp _swiftLibboxVersionPattern = RegExp(
  r'let\s+libboxVersion(?:\s*:\s*Version)?\s*=\s*"([0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.]+)?)"',
);

final RegExp _podspecLibboxVersionPattern = RegExp(
  r"libbox_version\s*=\s*'([0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.]+)?)'",
);

/// Go 标准 `runtime/debug.BuildInfo` 中主模块行前缀。
final Uint8List _goMainModuleMarker = Uint8List.fromList(
  ascii.encode('mod\tgithub.com/sagernet/sing-box\tv'),
);

/// 版本串允许的最大字节长度（防畸形数据向后越界扫描）。
const int _maxVersionBytes = 64;

/// 推导指定内核版本对应的 schema 仓库相对路径。
String schemaRelativePathForVersion(String version) =>
    '$kSchemaDir/$kSchemaFilePrefix$version$kSchemaFileSuffix';

/// 推导指定内核版本对应的 Flutter 插件打包资产键。
String schemaAssetKeyForVersion(String version) =>
    'packages/flutter_sing_box/${schemaRelativePathForVersion(version)}';

/// 从 schema 路径中提取版本化文件名携带的内核版本号；非版本化命名返回 `null`。
String? tryParseVersionFromSchemaPath(String schemaPath) {
  final fileName = schemaPath.split(RegExp(r'[/\\]')).last;
  return _schemaFileNamePattern.firstMatch(fileName)?.group(1);
}

/// 从 `android/build.gradle.kts` 文本中解析 `libbox` 版本号。
///
/// 未找到或存在多个不同版本号时抛 [FormatException]。
String parseLibboxVersionFromGradle(String gradleContent) {
  final versions = _libboxDependencyPattern
      .allMatches(gradleContent)
      .map((m) => m.group(1)!)
      .toSet();
  if (versions.isEmpty) {
    throw const FormatException(
      '未在 build.gradle.kts 中找到 com.github.singbox-libbox:libbox-android:<version> 依赖声明',
    );
  }
  if (versions.length > 1) {
    final sorted = versions.toList()..sort();
    throw FormatException('build.gradle.kts 中存在多个不同的 libbox 版本：${sorted.join(', ')}');
  }
  return versions.single;
}

/// 读取 `android/build.gradle.kts` 并解析当前 `libbox` 内核版本号。
String readLibboxVersion({String gradlePath = 'android/build.gradle.kts'}) {
  final content = File(gradlePath).readAsStringSync();
  return parseLibboxVersionFromGradle(content);
}

/// 从 `macos/flutter_sing_box/Package.swift` 中解析 `libboxVersion`。
String parseLibboxVersionFromSwiftPackage(String content) {
  final versions = _swiftLibboxVersionPattern.allMatches(content).map((m) => m.group(1)!).toSet();
  if (versions.isEmpty) {
    throw const FormatException('未在 Package.swift 中找到 let libboxVersion = "<version>" 声明');
  }
  if (versions.length > 1) {
    final sorted = versions.toList()..sort();
    throw FormatException('Package.swift 中存在多个不同的 libboxVersion：${sorted.join(', ')}');
  }
  return versions.single;
}

/// 从 `macos/flutter_sing_box.podspec` 中解析 `libbox_version`。
String parseLibboxVersionFromPodspec(String content) {
  final versions = _podspecLibboxVersionPattern.allMatches(content).map((m) => m.group(1)!).toSet();
  if (versions.isEmpty) {
    throw const FormatException("未在 podspec 中找到 libbox_version = '<version>' 声明");
  }
  if (versions.length > 1) {
    final sorted = versions.toList()..sort();
    throw FormatException('podspec 中存在多个不同的 libbox_version：${sorted.join(', ')}');
  }
  return versions.single;
}

/// 从 Go 编译的 `sing-box` 二进制原始字节中提取主模块版本号。
///
/// 匹配 Go 链接器嵌入的 `runtime/debug.BuildInfo` 主模块行：
/// `mod\tgithub.com/sagernet/sing-box\tv<ver>\t`，避免误命中依赖库或日志中的其它版本号。
/// 未命中或格式异常返回 `null`。
String? parseSingBoxVersionFromGoBinary(Uint8List bytes) {
  final markerLen = _goMainModuleMarker.length;
  final limit = bytes.length - markerLen;
  if (limit < 0) return null;

  final firstByte = _goMainModuleMarker[0];
  for (var i = 0; i <= limit; i++) {
    if (bytes[i] != firstByte) continue;
    var matched = true;
    for (var j = 1; j < markerLen; j++) {
      if (bytes[i + j] != _goMainModuleMarker[j]) {
        matched = false;
        break;
      }
    }
    if (!matched) continue;

    final start = i + markerLen;
    final maxEnd = (start + _maxVersionBytes) < bytes.length
        ? start + _maxVersionBytes
        : bytes.length;
    var end = start;
    var foundTerminator = false;
    while (end < maxEnd) {
      final b = bytes[end];
      if (b == 0x09 || b == 0x0A || b == 0x0D) {
        foundTerminator = true;
        break;
      }
      // 版本号仅含可见非空白 ASCII 字符
      if (b < 0x21 || b > 0x7E) {
        break;
      }
      end++;
    }
    if (foundTerminator && end > start) {
      return ascii.decode(bytes.sublist(start, end));
    }
  }
  return null;
}
