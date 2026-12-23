import 'dart:convert';
import 'dart:ffi';
import 'dart:io' as io;

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_sing_box/src/storage/cs_settings_storage.dart';
import 'package:win32/win32.dart';

/// `HKCU\...\Internet Settings` 里和手动代理有关的三项；某项为 null 表示注册表里没有这一项。
@immutable
class SystemProxySettings {
  /// 构造一份设置快照。
  const SystemProxySettings({this.proxyEnable, this.proxyServer, this.proxyOverride});

  /// `ProxyEnable`（DWORD）。
  final int? proxyEnable;

  /// `ProxyServer`（REG_SZ）。
  final String? proxyServer;

  /// `ProxyOverride`（REG_SZ）。
  final String? proxyOverride;

  @override
  bool operator ==(Object other) =>
      other is SystemProxySettings &&
      other.proxyEnable == proxyEnable &&
      other.proxyServer == proxyServer &&
      other.proxyOverride == proxyOverride;

  @override
  int get hashCode => Object.hash(proxyEnable, proxyServer, proxyOverride);

  @override
  String toString() => 'SystemProxySettings($proxyEnable, $proxyServer, $proxyOverride)';
}

/// 系统代理「读写注册表 + 通知刷新」的实际执行者（抽象出来便于注入测试）。
abstract class SystemProxyApplier {
  /// 读出现在的设置。
  Future<SystemProxySettings> read();

  /// 写入 [settings] 里不为 null 的项（为 null 的项不动），写完通知系统刷新。
  ///
  /// 不删值：删掉这几项再通知系统时，WinINet 会按它保存的连接配置把它们（连同
  /// `ProxyEnable=1`）写回来。
  Future<void> write(SystemProxySettings settings);
}

/// 在 Windows 上设置/清除系统代理的高层服务。
///
/// 开启前把 Internet Settings 里原来的三项存下来（`systemProxyBackup`），断开时逐项写回，
/// 不覆盖用户自己配的代理。原来没有的项不删：`ProxyEnable` 写 0，地址和例外写成空字符串，
/// 不留下开启时写入的本机地址和 `<local>`（WinINet 收到通知后会删掉空字符串的项，结果和原来一样）。
/// `systemProxyActive` 标志表示「注册表现在是我们写的、还没写回」：写回成功、或系统代理正被
/// 别的软件使用时，和备份、地址记录一起清掉；写回失败时都留着，下次断开或启动时的崩溃自愈再试。
/// 注册表读写失败只 debugPrint，不抛出、不阻断连接流程。
class SystemProxyService {
  /// 构造服务；可注入 [SystemProxyApplier] 替代默认 Windows 注册表实现。
  SystemProxyService({this._applier});
  final SystemProxyApplier? _applier;

  SystemProxyApplier get _impl => _applier ?? _WindowsSystemProxyApplier();

  /// 启用系统代理（指向 mixed 入站端口，优先用上次实际生效端口）。
  ///
  /// 第一次开启时先读出原来的设置存为备份；已经开着（重连、换端口）时备份里已是用户原来的
  /// 设置，不再覆盖。
  Future<void> enable() async {
    final port = CsSettingsStorage().effectiveMixedPort ?? CsSettingsStorage().mixedPort;
    final proxy = '127.0.0.1:$port';
    try {
      if (!CsSettingsStorage().systemProxyActive) {
        CsSettingsStorage().systemProxyBackup = await _readBackup(proxy);
      }
      // 先置标志再写：写到一半失败时，断开和崩溃自愈仍会按备份写回
      CsSettingsStorage().systemProxyActive = true;
      await _impl.write(
        SystemProxySettings(proxyEnable: 1, proxyServer: proxy, proxyOverride: '<local>'),
      );
      // 写成功才记：换端口时写失败的话，注册表里还是上一次的地址
      CsSettingsStorage().systemProxyAddress = proxy;
    } catch (e) {
      debugPrint('启用系统代理失败: $e');
    }
  }

  /// 把系统代理写回开启前的样子；写回成功后清掉标志、备份和地址记录，写回失败时都留着。
  ///
  /// 系统代理正指向别处（连接期间别的代理软件或用户换掉了）时不写，只清掉这些记录。
  ///
  /// 旧版本开启时没有存备份，这种情况只把 `ProxyEnable` 改成 0（旧版本断开时的做法）。
  ///
  /// 原来没有地址或例外时写成空字符串：留下本机地址，代理可能指向已经停掉的端口；留下 `<local>`，
  /// 下次开启会把「本机地址 + 例外只有 `<local>`」认成本 App 的残留，断开后用户的代理被关掉。
  Future<void> disable() async {
    try {
      if (!await _replacedByOthers()) {
        final backup = _decode(CsSettingsStorage().systemProxyBackup);
        await _impl.write(
          SystemProxySettings(
            proxyEnable: backup?.proxyEnable ?? 0,
            proxyServer: backup == null ? null : backup.proxyServer ?? '',
            proxyOverride: backup == null ? null : backup.proxyOverride ?? '',
          ),
        );
      }
      // 先清标志再删备份：中间被打断时，留下的备份会在下次开启时被覆盖，不会被自愈当成没有备份
      CsSettingsStorage().systemProxyActive = false;
      CsSettingsStorage().systemProxyBackup = null;
      CsSettingsStorage().systemProxyAddress = null;
    } catch (e) {
      debugPrint('清除系统代理失败: $e');
    }
  }

  /// 系统代理是否正被别的软件或用户使用：开关开着，地址不指向本 App 的端口（地址可以带协议，如
  /// `http://127.0.0.1:8890`，所以不要求完全相等）。没有记录（旧版本开启的）或读不到时按不是处理。
  Future<bool> _replacedByOthers() async {
    final address = CsSettingsStorage().systemProxyAddress;
    if (address == null) return false;
    try {
      final now = await _impl.read();
      return (now.proxyEnable ?? 0) != 0 && !(now.proxyServer ?? '').contains(address);
    } catch (e) {
      debugPrint('读取系统代理现在的设置失败，照常写回: $e');
      return false;
    }
  }

  /// 读出开启前的设置，编码成备份。读不到返回 null：照常开启，断开时只把 `ProxyEnable` 写成 0。
  ///
  /// 读到的是本 App 以前写进去、没能写回的那组值（地址正是这次要写的 [proxy]，例外只有
  /// `<local>`；例如连接中卸载后重装，标志和备份都没了）时，备份里记成关闭，断开后不会再指向
  /// 已经停掉的端口。只认这次的端口：勾选「对于本地地址不使用代理服务器」会在例外里加上 `<local>`，
  /// 用户自己指向别的本机端口的代理不能当成残留。
  Future<String?> _readBackup(String proxy) async {
    try {
      final now = await _impl.read();
      final leftover = now.proxyServer == proxy && now.proxyOverride == '<local>';
      return _encode(
        leftover
            ? SystemProxySettings(
                proxyEnable: 0,
                proxyServer: now.proxyServer,
                proxyOverride: now.proxyOverride,
              )
            : now,
      );
    } catch (e) {
      debugPrint('读取系统代理原设置失败，断开时只关掉代理: $e');
      return null;
    }
  }

  static String _encode(SystemProxySettings s) => jsonEncode({
    'proxyEnable': s.proxyEnable,
    'proxyServer': s.proxyServer,
    'proxyOverride': s.proxyOverride,
  });

  /// 解析不了的备份按没有备份处理（只关掉代理），否则每次断开都会失败，代理一直指向本机端口。
  static SystemProxySettings? _decode(String? json) {
    if (json == null) return null;
    try {
      final map = jsonDecode(json) as Map<String, dynamic>;
      return SystemProxySettings(
        proxyEnable: map['proxyEnable'] as int?,
        proxyServer: map['proxyServer'] as String?,
        proxyOverride: map['proxyOverride'] as String?,
      );
    } catch (e) {
      debugPrint('系统代理备份解析失败，断开时只关掉代理: $e');
      return null;
    }
  }
}

/// 默认实现：读写 `HKCU\...\Internet Settings` 注册表 + 调 `InternetSetOption` 刷新。
///
/// 仅在 Windows 执行实际操作；其它平台为空操作。打开键、读、写任一步返回错误码都抛出。
class _WindowsSystemProxyApplier implements SystemProxyApplier {
  static const _subKey = 'SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Internet Settings';

  @override
  Future<SystemProxySettings> read() async {
    if (!io.Platform.isWindows) return const SystemProxySettings();
    return using((arena) {
      final hKey = _open(KEY_QUERY_VALUE, arena);
      try {
        return SystemProxySettings(
          proxyEnable: _readDWORD(hKey, 'ProxyEnable', arena),
          proxyServer: _readString(hKey, 'ProxyServer', arena),
          proxyOverride: _readString(hKey, 'ProxyOverride', arena),
        );
      } finally {
        RegCloseKey(hKey);
      }
    });
  }

  @override
  Future<void> write(SystemProxySettings settings) async {
    if (!io.Platform.isWindows) return;
    using((arena) {
      final hKey = _open(KEY_SET_VALUE, arena);
      try {
        final enable = settings.proxyEnable;
        if (enable != null) _setDWORD(hKey, 'ProxyEnable', enable, arena);
        final server = settings.proxyServer;
        if (server != null) _setString(hKey, 'ProxyServer', server, arena);
        final override = settings.proxyOverride;
        if (override != null) _setString(hKey, 'ProxyOverride', override, arena);
      } finally {
        RegCloseKey(hKey);
      }
    });
    _notifyChanged();
  }

  HKEY _open(REG_SAM_FLAGS access, Arena arena) {
    final handle = arena<Pointer>();
    _check(
      RegOpenKeyEx(HKEY_CURRENT_USER, arena.pcwstr(_subKey), 0, access, handle),
      'RegOpenKeyEx',
    );
    return HKEY(handle.value);
  }

  /// 值不存在返回 null。
  int? _readDWORD(HKEY hKey, String name, Arena arena) {
    final data = arena<Uint32>();
    final size = arena<Uint32>()..value = sizeOf<Uint32>();
    final type = arena<Uint32>();
    final result = RegQueryValueEx(hKey, arena.pcwstr(name), type, data.cast<Uint8>(), size);
    if (result == ERROR_FILE_NOT_FOUND) return null;
    _check(result, 'RegQueryValueEx($name)');
    return data.value;
  }

  /// 值不存在返回 null。
  String? _readString(HKEY hKey, String name, Arena arena) {
    final valueName = arena.pcwstr(name);
    final size = arena<Uint32>();
    final first = RegQueryValueEx(hKey, valueName, nullptr, nullptr, size);
    if (first == ERROR_FILE_NOT_FOUND) return null;
    _check(first, 'RegQueryValueEx($name)');
    // 多留一个 code unit：注册表里的字符串不保证以 NUL 结尾
    final units = size.value ~/ sizeOf<Uint16>() + 1;
    final buffer = arena<Uint16>(units);
    size.value = units * sizeOf<Uint16>();
    _check(
      RegQueryValueEx(hKey, valueName, nullptr, buffer.cast<Uint8>(), size),
      'RegQueryValueEx($name)',
    );
    return buffer
        .cast<Utf16>()
        .toDartString(length: size.value ~/ sizeOf<Uint16>())
        .split('\u0000')
        .first;
  }

  void _setDWORD(HKEY hKey, String name, int value, Arena arena) {
    final data = arena<Uint32>()..value = value;
    _check(
      RegSetValueEx(hKey, arena.pcwstr(name), REG_DWORD, data.cast<Uint8>(), sizeOf<Uint32>()),
      'RegSetValueEx($name)',
    );
  }

  void _setString(HKEY hKey, String name, String value, Arena arena) {
    final valuePtr = arena.pcwstr(value);
    // 含末尾 NUL 的字节数（UTF-16，每 code unit 2 字节）。
    final bytes = (value.length + 1) * sizeOf<Uint16>();
    _check(
      RegSetValueEx(hKey, arena.pcwstr(name), REG_SZ, valuePtr.cast<Uint8>(), bytes),
      'RegSetValueEx($name)',
    );
  }

  void _check(int result, String what) {
    if (result != ERROR_SUCCESS) throw StateError('$what 失败，错误码 $result');
  }

  void _notifyChanged() {
    // INTERNET_OPTION_SETTINGS_CHANGED = 39, INTERNET_OPTION_REFRESH = 37
    final wininet = DynamicLibrary.open('wininet.dll');
    final internetSetOption = wininet
        .lookupFunction<
          Int32 Function(IntPtr, Uint32, Pointer<Void>, Uint32),
          int Function(int, int, Pointer<Void>, int)
        >('InternetSetOptionW');
    internetSetOption(0, 39, nullptr, 0);
    internetSetOption(0, 37, nullptr, 0);
  }
}
