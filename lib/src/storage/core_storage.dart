import 'dart:io' as io;
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

// 存储抽象与 MMKV 实现经包级 barrel 导出，直接引入即可
import 'package:flutter_sing_box/flutter_sing_box.dart';
import 'package:path_provider/path_provider.dart';

/// 内核存储的路径契约与 Dart↔原生交接通道，非事实源。
///
/// 订阅数据的事实源在 app 侧（档案 CRUD 已随存储收缩移除，本类不再
/// 持有 Profile 相关读写），只保留两类职责：
/// - **路径契约**：存储根目录（[getStorageDirectory]）与配置文件路径派生
///   （[getProfilePath]，`profiles/profile_<id>.json`）——存储根的选择同时被
///   Dart 侧与原生侧依赖，插件是这份契约的唯一持有者；
/// - **交接通道**：`using_config`（[setUsingConfig]）与 `selected_profile_name`
///   （[setSelectedProfileName]）两键，供原生侧定位当前生效配置；`default_group`
///   （[setDefaultGroup]）供 Android 通知栏换节点。
class CoreStorage {
  CoreStorage._internal();
  static final CoreStorage _instance = CoreStorage._internal();

  /// 单例实例。
  static CoreStorage get instance => _instance;

  /// 单例工厂构造器。
  factory CoreStorage() => _instance;

  /// 仅用于单元测试, 用 [MemoryStorage] 代替默认的 [MmkvStorage]
  static void mockInit() {
    _storage = MemoryStorage();
    _instance._storageDirectoryOverride = null;
  }

  static KeyValueStorage? _storage;

  /// 底层键值存储；缺省惰性初始化为 MMKV。
  static KeyValueStorage get storage => _storage ??= MmkvStorage('cs_profile');

  String? _storageDirectoryOverride;

  /// 覆写存储根目录（Apple 平台由原生侧传入 App Group 共享容器路径）。
  ///
  /// 传入 `null` 或空白字符串时清除覆写，回退为默认平台目录。
  void setStorageDirectoryOverride(String? path) {
    final trimmed = path?.trim();
    _storageDirectoryOverride = (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  }

  /// 配置存储根目录：
  /// - 若已通过 [setStorageDirectoryOverride] 注入共享目录（如 macOS/iOS App Group），优先使用；
  /// - Android 取应用文档目录，Windows 取应用缓存目录，其余回退应用文档目录。
  Future<io.Directory> getStorageDirectory() async {
    final overridePath = _storageDirectoryOverride;
    if (overridePath != null) {
      final dir = io.Directory(overridePath);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      return dir;
    }
    if (io.Platform.isAndroid) {
      return await getApplicationDocumentsDirectory();
    } else if (io.Platform.isWindows) {
      return await getApplicationCacheDirectory();
    }
    return await getApplicationDocumentsDirectory();
  }

  /// 将旧存储根（如主 App 私有 `Documents`）下的 `profiles/profile_*.json`
  /// 迁移至新存储根（如 App Group 共享容器）。
  ///
  /// 目标目录中已存在的同名文件不会被覆盖，缺失的 `profile_*.json` 会补齐复制；
  /// 任何 I/O 异常仅记日志不抛出。
  Future<void> migrateProfilesIfNeeded({
    required io.Directory fromDir,
    required io.Directory toDir,
  }) async {
    try {
      if (p.equals(fromDir.path, toDir.path)) return;
      final sourceProfiles = io.Directory(p.join(fromDir.path, 'profiles'));
      if (!await sourceProfiles.exists()) return;
      final targetProfiles = io.Directory(p.join(toDir.path, 'profiles'));
      if (!await targetProfiles.exists()) {
        await targetProfiles.create(recursive: true);
      }

      await for (final entity in sourceProfiles.list()) {
        if (entity is! io.File) continue;
        final name = p.basename(entity.path);
        if (!name.startsWith(_Keys.profilePrefix) || !name.endsWith('.json')) {
          continue;
        }
        final targetFile = io.File(p.join(targetProfiles.path, name));
        if (!await targetFile.exists()) {
          await entity.copy(targetFile.path);
        }
      }
    } catch (e) {
      debugPrint('迁移存量 profiles 目录失败(忽略): $e');
    }
  }

  /// 写交接键：当前选中的档案名（原生侧按名定位配置文件）。
  void setSelectedProfileName(String name) {
    storage.setString(_Keys.selectedProfileName, name);
  }

  /// 写交接键：默认代理组的 tag（Android 通知栏的「下一个节点」在这个组里换，见 [NotificationLabels]）。
  void setDefaultGroup(String tag) {
    storage.setString(_Keys.defaultGroup, tag);
  }

  String _getProfileKey(int id) {
    return "${_Keys.profilePrefix}$id";
  }

  /// 取档案配置文件的完整路径（目录不存在则创建）。
  Future<String> getProfilePath(int id) async {
    final io.Directory documentsDir = await getStorageDirectory();
    final profilesDir = io.Directory(p.join(documentsDir.path, 'profiles'));
    if (!await profilesDir.exists()) {
      await profilesDir.create(recursive: true);
    }
    return p.join(profilesDir.path, '${_getProfileKey(id)}.json');
  }

  /// 当前生效配置文件的路径：
  /// - 若已通过 [setStorageDirectoryOverride] 指定共享目录（如 Apple App Group），优先使用该目录，
  ///   防止历史 MMKV 中残留的旧私有目录路径覆盖共享容器；
  /// - 否则优先读取 `using_config` 交接键，缺省回退存储根目录。
  Future<io.File> getUsingConfig() async {
    final String usingConfig =
        _storageDirectoryOverride ??
        storage.getString(_Keys.usingConfig) ??
        (await getStorageDirectory()).path;
    return io.File(p.join(usingConfig, _Keys.usingConfigFilename));
  }

  /// 记录当前生效配置所在目录。
  void setUsingConfig(String path) {
    storage.setString(_Keys.usingConfig, path);
  }
}

class _Keys {
  static const String profilePrefix = "profile_";
  static const String selectedProfileName = "selected_profile_name";
  static const String defaultGroup = "default_group";
  static const String usingConfig = "using_config";
  static const String usingConfigFilename = "using_config.json";
}
