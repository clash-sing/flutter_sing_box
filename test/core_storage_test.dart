import 'dart:io' as io;

import 'package:flutter_sing_box/flutter_sing_box.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  setUp(CoreStorage.mockInit); // 注入 MemoryStorage,隔离 MMKV

  group('setSelectedProfileName', () {
    test('写入交接键 selected_profile_name', () {
      CoreStorage().setSelectedProfileName('x');

      expect(CoreStorage.storage.getString('selected_profile_name'), 'x');
    });
  });

  test('setDefaultGroup 写入交接键 default_group', () {
    CoreStorage().setDefaultGroup('proxy');

    expect(CoreStorage.storage.getString('default_group'), 'proxy');
  });

  group('usingConfig', () {
    test('setUsingConfig 后 getUsingConfig 路径含 using_config.json', () async {
      CoreStorage().setUsingConfig('/tmp');

      final file = await CoreStorage().getUsingConfig();

      expect(file.path, contains('using_config.json'));
    });
  });

  group('storageDirectoryOverride', () {
    test('设置覆写目录后 getStorageDirectory / getProfilePath / getUsingConfig 均指向该目录', () async {
      final tempDir = await io.Directory.systemTemp.createTemp('core_storage_override_');
      addTearDown(() => tempDir.delete(recursive: true));

      CoreStorage().setStorageDirectoryOverride(tempDir.path);

      final storageDir = await CoreStorage().getStorageDirectory();
      final profilePath = await CoreStorage().getProfilePath(7);
      final usingConfig = await CoreStorage().getUsingConfig();

      expect(storageDir.path, tempDir.path);
      expect(profilePath, p.join(tempDir.path, 'profiles', 'profile_7.json'));
      expect(usingConfig.path, p.join(tempDir.path, 'using_config.json'));
    });

    test('migrateProfilesIfNeeded 仅在目标无 profiles 目录时迁移 profile_*.json', () async {
      final fromDir = await io.Directory.systemTemp.createTemp('core_storage_from_');
      final toDir = await io.Directory.systemTemp.createTemp('core_storage_to_');
      addTearDown(() async {
        await fromDir.delete(recursive: true);
        await toDir.delete(recursive: true);
      });

      final fromProfiles = io.Directory(p.join(fromDir.path, 'profiles'))..createSync();
      io.File(p.join(fromProfiles.path, 'profile_1.json')).writeAsStringSync('{"a":1}');
      io.File(p.join(fromProfiles.path, 'ignore.txt')).writeAsStringSync('skip');

      await CoreStorage().migrateProfilesIfNeeded(fromDir: fromDir, toDir: toDir);

      final migrated = io.File(p.join(toDir.path, 'profiles', 'profile_1.json'));
      expect(migrated.existsSync(), isTrue);
      expect(migrated.readAsStringSync(), '{"a":1}');
      expect(io.File(p.join(toDir.path, 'profiles', 'ignore.txt')).existsSync(), isFalse);

      // 目标 profiles 已存在时不再覆盖已有档案，但仍补齐缺失的 profile_*.json
      migrated.writeAsStringSync('{"a":2}');
      io.File(p.join(fromProfiles.path, 'profile_1.json')).writeAsStringSync('{"a":99}');
      io.File(p.join(fromProfiles.path, 'profile_2.json')).writeAsStringSync('{"b":2}');
      await CoreStorage().migrateProfilesIfNeeded(fromDir: fromDir, toDir: toDir);
      expect(migrated.readAsStringSync(), '{"a":2}');
      final migrated2 = io.File(p.join(toDir.path, 'profiles', 'profile_2.json'));
      expect(migrated2.existsSync(), isTrue);
      expect(migrated2.readAsStringSync(), '{"b":2}');
    });

    test('已有旧 using_config 记录时，设置存储根覆写后 getUsingConfig 仍优先指向覆写目录', () async {
      final tempDir = await io.Directory.systemTemp.createTemp('core_storage_stale_');
      addTearDown(() => tempDir.delete(recursive: true));

      CoreStorage().setUsingConfig('/stale/private/Documents');
      CoreStorage().setStorageDirectoryOverride(tempDir.path);

      final usingConfig = await CoreStorage().getUsingConfig();
      expect(usingConfig.path, p.join(tempDir.path, 'using_config.json'));
    });
  });
}
