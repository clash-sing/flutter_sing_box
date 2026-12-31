export '../src/data/models/index.dart';
export '../src/data/network/index.dart';
export '../src/constants/index.dart';
export '../src/utils/index.dart';
export '../src/core/index.dart';
export '../src/storage/index.dart';

// 导出各平台的 Dart 实现，供 Flutter 自动生成的 dart_plugin_registrant.dart
// 通过主 library 访问并调用其 registerWith()（pubspec 中已声明 dartPluginClass）。
export 'flutter_sing_box_method_channel.dart';
export 'flutter_sing_box_windows.dart';

import 'flutter_sing_box.dart';
import 'flutter_sing_box_platform_interface.dart';

/// flutter_sing_box 插件的主入口，封装全部跨平台能力。
class FlutterSingBox {
  /// 初始化插件。
  Future<void> init() async {
    return await FlutterSingBoxPlatform.instance.init();
  }

  /// Windows：初始化时没有写成的程序文件，写明是哪几个；都写好时、别的平台上是 null。
  ///
  /// 不为 null 时不要连接：磁盘上可能是旧的内核，或者只写了一半。先调用 [retryKernelFiles]
  /// 再看一次，仍不为 null 就把原因告诉用户。
  String? get kernelFilesError => FlutterSingBoxPlatform.instance.kernelFilesError;

  /// 把上次没有写成的程序文件再写一次（磁盘腾出空间、占用解除以后就能写成）。不抛异常。
  Future<void> retryKernelFiles() => FlutterSingBoxPlatform.instance.retryKernelFiles();

  /// 启动 VPN 服务。
  Future<void> startVpn() async {
    return await FlutterSingBoxPlatform.instance.startVpn();
  }

  /// 停止 VPN 服务。
  Future<void> stopVpn() async {
    return await FlutterSingBoxPlatform.instance.stopVpn();
  }

  /// 重载服务配置。
  Future<void> serviceReload() async {
    return await FlutterSingBoxPlatform.instance.serviceReload();
  }

  /// 设置 Clash 模式（如 `Global` / `Rule` / `Direct`）。
  Future<void> setClashMode(String clashMode) async {
    return await FlutterSingBoxPlatform.instance.setClashMode(clashMode);
  }

  /// 在 [groupTag] 分组中选中 [outboundTag] 出站。
  Future<void> selectOutbound({required String groupTag, required String outboundTag}) async {
    return await FlutterSingBoxPlatform.instance.selectOutbound(
      groupTag: groupTag,
      outboundTag: outboundTag,
    );
  }

  /// 将 [groupTag] 分组置为 [isExpand] 指定的展开/收起状态。
  Future<void> setGroupExpand({required String groupTag, required bool isExpand}) async {
    return await FlutterSingBoxPlatform.instance.setGroupExpand(
      groupTag: groupTag,
      isExpand: isExpand,
    );
  }

  /// 对 [groupTag] 分组执行 URL 测速。
  Future<void> urlTest({required String groupTag}) async {
    return await FlutterSingBoxPlatform.instance.urlTest(groupTag: groupTag);
  }

  /// 获取底层 sing-box 内核版本号。
  Future<String> getSingBoxVersion() async {
    return await FlutterSingBoxPlatform.instance.getSingBoxVersion();
  }

  /// 查询 Windows 端 `clash_sing_service` 的安装/运行状态。
  Future<WindowsServiceStatus> queryServiceStatus() {
    return FlutterSingBoxPlatform.instance.queryServiceStatus();
  }

  /// 安装 Windows 系统服务（UAC 提权，仅 Windows 平台实际执行）。
  ///
  /// [serviceName] 服务名，[displayName] 显示名，[description] 描述文案。
  Future<bool> installService({
    required String serviceName,
    required String displayName,
    required String description,
  }) {
    return FlutterSingBoxPlatform.instance.installService(
      serviceName: serviceName,
      displayName: displayName,
      description: description,
    );
  }

  /// 卸载 Windows 系统服务。
  Future<bool> uninstallService() {
    return FlutterSingBoxPlatform.instance.uninstallService();
  }

  /// 启动已安装的 Windows 系统服务。
  Future<bool> startService() {
    return FlutterSingBoxPlatform.instance.startService();
  }

  /// 停止 Windows 系统服务。
  Future<bool> stopService() {
    return FlutterSingBoxPlatform.instance.stopService();
  }

  /// 检测是否存在待生效的 helper 更新。
  ///
  /// helper >= 0.3.0 时按 ProgramData 部署清单（`deployment.json`）的 sha256
  /// 与打包资产摘要对比，并检查遗留的 `.old` 与服务安装状态（服务已安装但
  /// stopped 时也可能返回 true）；旧版 helper 退回「`.old` 存在且服务 running」
  /// 的兼容判定。仅 Windows 平台实现；其他平台未实现，调用抛
  /// [UnimplementedError]，调用方应先判断平台。
  Future<bool> hasPendingHelperUpdate() {
    return FlutterSingBoxPlatform.instance.hasPendingHelperUpdate();
  }

  /// 重启 Windows 系统服务，使已落盘的新版 helper 生效（UAC 提权）。
  ///
  /// helper >= 0.3.0 且 ProgramData 部署清单与打包资产摘要不一致时，改走
  /// 提权 `install`（部署 + 重新注册 + 启动）并等待清单生效；否则执行普通
  /// 重启。仅 Windows 平台实现；其他平台未实现，调用抛
  /// [UnimplementedError]，调用方应先判断平台。
  Future<bool> restartService() {
    return FlutterSingBoxPlatform.instance.restartService();
  }

  /// 客户端连接状态的更新流，内核每秒推送一次。
  ///
  /// Android 上没有人监听时不连接内核的状态推送：界面看不见时取消监听可以省电。
  Stream<ClientStatus> get connectedStatusStream =>
      FlutterSingBoxPlatform.instance.connectedStatusStream;

  /// 分组列表的更新流。
  Stream<List<ClientGroup>> get groupStream => FlutterSingBoxPlatform.instance.groupStream;

  /// Clash 模式的更新流。
  Stream<ClientClashMode> get clashModeStream => FlutterSingBoxPlatform.instance.clashModeStream;

  /// sing-box 内核日志的更新流（按批推送）。
  Stream<List<ClientLog>> get logStream => FlutterSingBoxPlatform.instance.logStream;

  /// 代理生命周期状态的更新流（启动失败原因也经此流下发）。
  Stream<ProxyState> get proxyStateStream => FlutterSingBoxPlatform.instance.proxyStateStream;
}
