import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_sing_box/src/utils/asset_util.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// AssetUtil.writeBytesWithRenameFallback 单测。
///
/// 该方法负责把 asset 字节落到目标位置，并对「目标被运行中进程锁定」
/// （Windows 上作为系统服务宿主的 helper.exe）做重命名降级。这里用注入的
/// writer / renamer 模拟文件锁定，避免依赖平台特定的文件占用行为。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AssetUtil.writeBytesWithRenameFallback', () {
    late Directory tmp;
    late File dest;
    final newBytes = Uint8List.fromList([1, 2, 3, 4, 5]);

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('asset_write_test_');
      dest = File(p.join(tmp.path, 'helper.exe'));
    });

    tearDown(() async {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });

    test('dest 不存在 → 直接写入成功', () async {
      final ok = await AssetUtil.writeBytesWithRenameFallback(newBytes, dest);

      expect(ok, isTrue);
      expect(await dest.readAsBytes(), newBytes);
      // 无降级残留
      expect(await File('${dest.path}.old').exists(), isFalse);
    });

    test('dest 存在内容不同 → 覆盖成功，不产生 .old', () async {
      await dest.writeAsBytes([9, 9, 9]);

      final ok = await AssetUtil.writeBytesWithRenameFallback(newBytes, dest);

      expect(ok, isTrue);
      expect(await dest.readAsBytes(), newBytes);
      expect(await File('${dest.path}.old').exists(), isFalse);
    });

    test('writer 首次失败（模拟锁定）→ rename dest 为 .old 后重试成功', () async {
      await dest.writeAsBytes([9, 9, 9]);
      var call = 0;

      // 注入 writer：第一次抛异常模拟「目标被占用」，第二次正常写入。
      Future<void> fakeWriter(Uint8List b, File f) async {
        call += 1;
        if (call == 1) {
          throw const FileSystemException(
            'sharing violation',
            'locked',
            OSError('sharing violation', 32),
          );
        }
        await f.writeAsBytes(b);
      }

      final ok = await AssetUtil.writeBytesWithRenameFallback(newBytes, dest, writer: fakeWriter);

      expect(ok, isTrue);
      expect(call, 2); // 首次失败 + 降级后重试一次
      expect(await dest.readAsBytes(), newBytes); // dest 已是新版
      // 旧 dest 被重命名保留为 .old（运行中进程仍持有其句柄）
      final oldFile = File('${dest.path}.old');
      expect(await oldFile.exists(), isTrue);
      expect(await oldFile.readAsBytes(), [9, 9, 9]);
    });

    test('writer 失败但 dest 不存在 → false（无可重命名的目标）', () async {
      Future<void> failingWriter(Uint8List b, File f) async {
        throw const FileSystemException('denied');
      }

      final ok = await AssetUtil.writeBytesWithRenameFallback(
        newBytes,
        dest,
        writer: failingWriter,
      );

      expect(ok, isFalse);
      expect(await dest.exists(), isFalse);
    });

    test('writer 失败且 rename 也失败 → false', () async {
      await dest.writeAsBytes([9, 9, 9]);

      Future<void> failingWriter(Uint8List b, File f) async {
        throw const FileSystemException(
          'sharing violation',
          'locked',
          OSError('sharing violation', 32),
        );
      }

      Future<File> failingRenamer(File s, String newPath) async {
        throw const FileSystemException('rename denied');
      }

      final ok = await AssetUtil.writeBytesWithRenameFallback(
        newBytes,
        dest,
        writer: failingWriter,
        renamer: failingRenamer,
      );

      expect(ok, isFalse);
    });

    test('降级前清理更早遗留的 .old 残留，再重命名当前旧 dest', () async {
      await dest.writeAsBytes([9, 9, 9]);
      // 预置更早一轮更新残留的 .old（无进程占用，可删）
      final staleOld = File('${dest.path}.old');
      await staleOld.writeAsBytes([7, 7, 7]);

      var call = 0;
      Future<void> fakeWriter(Uint8List b, File f) async {
        call += 1;
        if (call == 1) {
          throw const FileSystemException(
            'sharing violation',
            'locked',
            OSError('sharing violation', 32),
          );
        }
        await f.writeAsBytes(b);
      }

      final ok = await AssetUtil.writeBytesWithRenameFallback(newBytes, dest, writer: fakeWriter);

      expect(ok, isTrue);
      // .old 现在应是本次重命名的旧 dest，而非已被清理的残留
      expect(await File('${dest.path}.old').readAsBytes(), [9, 9, 9]);
    });
  });

  group('AssetUtil.copyBytesToDirectoryWithDigest', () {
    late Directory tmp;
    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('asset_digest_test_');
    });
    tearDown(() async {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });

    test('返回 sha256 且写入目标', () async {
      final bytes = Uint8List.fromList([1, 2, 3]);
      final target = p.join(tmp.path, 'sing-box.exe');
      final res = await AssetUtil.copyBytesToDirectoryWithDigest(bytes, target);
      expect(res.ok, isTrue);
      expect(res.sha256, sha256.convert(bytes).toString());
      expect(await File(target).readAsBytes(), bytes);
    });

    test('目标已存在内容不同 → 覆盖且摘要不变', () async {
      final target = p.join(tmp.path, 'sing-box.exe');
      await File(target).writeAsBytes([9, 9, 9]);
      final bytes = Uint8List.fromList([1, 2, 3]);
      final res = await AssetUtil.copyBytesToDirectoryWithDigest(bytes, target);
      expect(res.ok, isTrue);
      expect(res.sha256, sha256.convert(bytes).toString());
      expect(await File(target).readAsBytes(), bytes);
    });
  });

  group('AssetUtil.copyAssetToDirectoryWithDigest（目标传目录，和 Windows init 的调用一致）', () {
    const assetPath = 'assets/windows/amd64/sing-box.exe';
    final assetBytes = Uint8List.fromList(List<int>.generate(4096, (i) => i % 251));
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late Directory tmp;
    late File target;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('asset_copy_test_');
      target = File(p.join(tmp.path, 'sing-box.exe'));
      messenger.setMockMessageHandler('flutter/assets', (ByteData? message) async {
        final key = utf8.decode(
          message!.buffer.asUint8List(message.offsetInBytes, message.lengthInBytes),
        );
        if (key == 'AssetManifest.bin') {
          return const StandardMessageCodec().encodeMessage(<String, Object>{
            assetPath: <Object>[
              <String, Object>{'asset': assetPath},
            ],
          });
        }
        if (key == assetPath) return ByteData.sublistView(assetBytes);
        return null;
      });
    });

    tearDown(() async {
      messenger.setMockMessageHandler('flutter/assets', null);
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });

    test('目标不存在 → 写入并返回资产的 sha256', () async {
      final res = await AssetUtil.copyAssetToDirectoryWithDigest(assetPath, tmp.path);
      expect(res.ok, isTrue);
      expect(res.sha256, sha256.convert(assetBytes).toString());
      expect(await target.readAsBytes(), assetBytes);
    });

    test('目标内容已一致 → 不重写文件，照样返回 sha256', () async {
      await target.writeAsBytes(assetBytes);
      // 改成一个很早的时间：重写会把它刷新成现在，和文件系统的时间精度无关
      final before = DateTime(2000);
      await target.setLastModified(before);
      final res = await AssetUtil.copyAssetToDirectoryWithDigest(assetPath, tmp.path);
      expect(res.ok, isTrue);
      expect(res.sha256, sha256.convert(assetBytes).toString());
      expect(await target.lastModified(), before);
    });

    test('目标内容不同 → 覆盖为资产内容', () async {
      await target.writeAsBytes([9, 9, 9]);
      final res = await AssetUtil.copyAssetToDirectoryWithDigest(assetPath, tmp.path);
      expect(res.ok, isTrue);
      expect(res.sha256, sha256.convert(assetBytes).toString());
      expect(await target.readAsBytes(), assetBytes);
    });
  });
}
