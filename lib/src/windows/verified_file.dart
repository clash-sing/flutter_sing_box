import 'dart:io';

import 'package:flutter_sing_box/src/utils/asset_util.dart';

/// 核对一个大文件的摘要，文件的大小和修改时间没变就不再读一遍。
///
/// 只记相符的那一次。大小和修改时间可以伪造，所以只用在和本程序同一权限的地方：
/// 能这样改文件的程序，本来就能做同样的事。
class VerifiedFile {
  VerifiedFile({this.hasDigest = AssetUtil.fileHasDigest});

  /// 读整个文件核对摘要（测试用它数读了几次）。
  final Future<bool> Function(File file, String digest) hasDigest;

  (String path, String digest, int size, DateTime modified)? _known;

  /// 记下 [file] 刚核对过，或刚按 [digest] 写出。
  Future<void> remember(File file, String digest) async => _known = await _stateOf(file, digest);

  /// [file] 的摘要是不是 [digest]。文件不在时返回 false。
  Future<bool> matches(File file, String digest) async {
    // 先看状态再读内容：读的时候文件又变了，下一次会重新核对
    final state = await _stateOf(file, digest);
    if (state == null) return false;
    if (state == _known) return true;
    if (!await hasDigest(file, digest)) return false;
    _known = state;
    return true;
  }

  static Future<(String, String, int, DateTime)?> _stateOf(File file, String digest) async {
    final stat = await file.stat();
    if (stat.type != FileSystemEntityType.file) return null;
    return (file.path, digest, stat.size, stat.modified);
  }
}
