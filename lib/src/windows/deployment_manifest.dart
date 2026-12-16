import 'dart:convert';
import 'dart:io' as io;

/// 部署清单中的单个文件摘要。
class DeployedFile {
  /// 构造文件摘要。
  const DeployedFile({required this.sha256, required this.size});

  /// 文件 sha256（小写十六进制）。
  final String sha256;

  /// 文件字节数。
  final int size;

  /// 从 JSON 反序列化；字段缺失或类型不符抛 [FormatException]。
  factory DeployedFile.fromJson(Map<String, dynamic> json) {
    final sha = json['sha256'];
    final size = json['size'];
    if (sha is! String || size is! int) {
      throw const FormatException('deployment file 字段无效');
    }
    return DeployedFile(sha256: sha, size: size);
  }
}

/// Windows ProgramData 部署清单（与 Go 侧 DeploymentManifest JSON 对应）。
class DeploymentManifest {
  /// 构造清单。
  const DeploymentManifest({
    required this.schema,
    required this.helperVersion,
    required this.files,
  });

  /// 清单 schema 版本。
  final int schema;

  /// 部署时 helper 版本。
  final String helperVersion;

  /// 文件名 → 摘要。
  final Map<String, DeployedFile> files;

  /// 参与部署的三个文件名。
  static const List<String> knownFiles = <String>[
    'clash_sing_helper.exe',
    'sing-box.exe',
    'libcronet.dll',
  ];

  /// 从 JSON 反序列化；字段缺失或类型不符抛 [FormatException]。
  factory DeploymentManifest.fromJson(Map<String, dynamic> json) {
    final schema = json['schema'];
    final helperVersion = json['helperVersion'];
    final rawFiles = json['files'];
    if (schema is! int || helperVersion is! String || rawFiles is! Map) {
      throw const FormatException('deployment.json 字段无效');
    }
    final files = <String, DeployedFile>{};
    rawFiles.forEach((key, value) {
      if (key is! String || value is! Map) {
        throw const FormatException('deployment.json files 字段无效');
      }
      files[key] = DeployedFile.fromJson(Map<String, dynamic>.from(value));
    });
    return DeploymentManifest(
      schema: schema,
      helperVersion: helperVersion,
      files: files,
    );
  }

  /// 读取清单；文件不存在或内容损坏返回 null。
  static Future<DeploymentManifest?> read(String path) async {
    final file = io.File(path);
    if (!await file.exists()) return null;
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, dynamic>) return null;
      return DeploymentManifest.fromJson(decoded);
    } catch (_) {
      return null;
    }
  }

  /// 三个 bundled 摘要必须都在清单中且一致；缺项直接 false。
  bool matches(Map<String, String> bundledDigests) {
    if (bundledDigests.length != knownFiles.length) return false;
    for (final name in knownFiles) {
      final digest = bundledDigests[name];
      if (digest == null || files[name]?.sha256 != digest) return false;
    }
    return true;
  }
}
