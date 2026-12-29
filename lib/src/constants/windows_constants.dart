import 'dart:io' as io;

import 'package:flutter/foundation.dart';
import 'package:flutter_sing_box/flutter_sing_box.dart';
import 'package:flutter_sing_box/src/windows/windows_arch.dart';
import 'package:path/path.dart' as p;

/// Windows 平台相关常量（文件名 / 资产路径 / 轮询间隔）。
abstract class WindowsConstants {
  /// sing-box 内核可执行文件名。
  static const String singBoxFileName = 'sing-box.exe';

  /// 打包的 sing-box.exe 的版本。和 Android、macOS 的 libbox（`kSingBoxVersion`）分开声明：
  /// 只影响 Windows 的内核修复可以单独升级，次版本要和 libbox 相同。
  static const String singBoxVersion = '1.14.12';

  /// libcronet 动态库文件名。
  static const String libcronetFileName = 'libcronet.dll';

  /// helper 服务程序文件名。
  static const String helperFileName = 'clash_sing_helper.exe';

  /// helper 服务配置文件名。
  static const String helperConfigFileName = 'helper.json';

  /// helper 更新时重命名降级的旧文件后缀（clash_sing_helper.exe.old）：
  /// 运行中的服务仍挂在旧文件上，其存在即「有更新未生效」的信号。
  static const String helperOldSuffix = '.old';

  /// helper 存活轮询间隔：连接期间探测 helper /status 以感知 helper/sing-box 异常退出。
  static const Duration helperWatchInterval = Duration(seconds: 3);

  /// sing-box.exe 的打包资产路径（按真机架构取子目录）。
  static String get singBoxAsset => '$_assetPath$singBoxFileName';

  /// libcronet.dll 的打包资产路径（按真机架构取子目录）。
  static String get libcronetAsset => '$_assetPath$libcronetFileName';

  /// clash_sing_helper.exe 的打包资产路径（按真机架构取子目录）。
  static String get helperAsset => '$_assetPath$helperFileName';

  /// 资产基路径按真机架构取子目录（amd64 / arm64），见 [WindowsArch]。
  static String get _assetPath =>
      '${FlutterSingBoxConstants.assetBasePath}windows/${WindowsArch.current()}/';

  /// ProgramData 部署目录（Windows 服务二进制）。
  static String get programDataBinDir =>
      programDataBinDirFor(io.Platform.environment['ProgramData']);

  /// 纯函数便于测试：使用 Windows 分隔符，非 Windows 宿主也能断言。
  @visibleForTesting
  static String programDataBinDirFor(String? base) =>
      p.windows.join(base ?? r'C:\ProgramData', 'ClashSing', 'bin');

  /// 部署清单文件名（与 Go 侧 deploymentManifestName 对应）。
  static const String deploymentManifestFileName = 'deployment.json';

  /// 支持 ProgramData 部署的最低 helper 版本（0.3.0 的纯数字编码）。
  static const int minHelperVersionForProgramData = 1000300;
}
