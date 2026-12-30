@TestOn('!windows')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_sing_box/flutter_sing_box.dart';
import 'package:flutter_sing_box/src/constants/windows_constants.dart';
import 'package:flutter_test/flutter_test.dart';

/// Windows 初始化时要把内核和系统服务的程序写到磁盘。磁盘满、文件被占用、目录不可写时写不进去：
/// 同名的位置放一个目录，写它就会失败。
void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  final assets = {
    WindowsConstants.singBoxAsset: '#!/bin/sh\nexit 0\n',
    WindowsConstants.libcronetAsset: 'cronet',
    WindowsConstants.helperAsset: 'helper',
  };
  late Directory dir;
  late FlutterSingBoxWindows plugin;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('fsb_kernel_files');
    CoreStorage.mockInit();
    CsSettingsStorage.mockInit();
    CoreStorage().setStorageDirectoryOverride(dir.path);
    plugin = FlutterSingBoxWindows()..storageDirectoryOverride = dir;
    messenger.setMockMessageHandler('flutter/assets', (message) async {
      final key = utf8.decode(Uint8List.sublistView(message!));
      if (key == 'AssetManifest.bin') {
        return const StandardMessageCodec().encodeMessage(<String, Object>{
          for (final name in assets.keys)
            name: <Object>[
              <String, Object>{'asset': name},
            ],
        });
      }
      final content = assets[key];
      return content == null ? null : ByteData.sublistView(utf8.encode(content));
    });
  });

  tearDown(() async {
    messenger.setMockMessageHandler('flutter/assets', null);
    CoreStorage.mockInit();
    CsSettingsStorage.mockInit();
    await dir.delete(recursive: true);
  });

  Directory block(String name) => Directory('${dir.path}/$name')..createSync();

  test('都写好了：没有问题要报', () async {
    await plugin.init();
    expect(plugin.kernelFilesError, isNull);
    expect(await plugin.proxyStateStream.first, const ProxyStopped());
  });

  for (final name in [
    WindowsConstants.singBoxFileName,
    WindowsConstants.libcronetFileName,
    WindowsConstants.helperFileName,
  ]) {
    test('$name 写不进去：初始化照样走完，记下是哪个文件，状态流也带着原因', () async {
      block(name);
      await plugin.init();
      expect(plugin.kernelFilesError, contains(name));
      final state = await plugin.proxyStateStream.first;
      expect((state as ProxyStopped).errMessage, plugin.kernelFilesError);
      // 别的文件不受影响
      for (final other in [
        WindowsConstants.singBoxFileName,
        WindowsConstants.libcronetFileName,
        WindowsConstants.helperFileName,
      ]) {
        expect(File('${dir.path}/$other').existsSync(), other != name, reason: other);
      }
    });
  }

  test('还是写不进去时，再写一次仍然报；能写了以后，再写一次就好', () async {
    final blocked = block(WindowsConstants.singBoxFileName);
    await plugin.init();

    await plugin.retryKernelFiles();
    expect(plugin.kernelFilesError, contains(WindowsConstants.singBoxFileName));

    blocked.deleteSync();
    await plugin.retryKernelFiles();
    expect(plugin.kernelFilesError, isNull);
    expect(
      File('${dir.path}/${WindowsConstants.singBoxFileName}').readAsStringSync(),
      assets[WindowsConstants.singBoxAsset],
    );
  });

  test('上次只写了一半的文件，下次初始化时重写', () async {
    File('${dir.path}/${WindowsConstants.singBoxFileName}').writeAsStringSync('#!/bin');
    await plugin.init();
    expect(plugin.kernelFilesError, isNull);
    expect(
      File('${dir.path}/${WindowsConstants.singBoxFileName}').readAsStringSync(),
      assets[WindowsConstants.singBoxAsset],
    );
  });
}
