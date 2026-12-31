import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_sing_box/flutter_sing_box.dart';
import 'package:flutter_sing_box/flutter_sing_box_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class MockFlutterSingBoxPlatform with MockPlatformInterfaceMixin implements FlutterSingBoxPlatform {
  @override
  String? get kernelFilesError => throw UnimplementedError();

  @override
  Future<void> retryKernelFiles() => throw UnimplementedError();

  @override
  bool get canCheckConfig => throw UnimplementedError();

  @override
  Future<void> prepareCheck() => throw UnimplementedError();

  @override
  Future<ConfigCheckResult> checkConfig(Uint8List config, {required Duration timeout}) {
    throw UnimplementedError();
  }

  @override
  Future<void> init() {
    throw UnimplementedError();
  }

  @override
  Future<void> startVpn() {
    throw UnimplementedError();
  }

  @override
  Future<void> stopVpn() {
    throw UnimplementedError();
  }

  @override
  Future<void> serviceReload() {
    throw UnimplementedError();
  }

  @override
  Future<void> setClashMode(String mode) {
    throw UnimplementedError();
  }

  @override
  Future<void> selectOutbound({required String groupTag, required String outboundTag}) {
    throw UnimplementedError();
  }

  @override
  Future<void> urlTest({required String groupTag}) {
    throw UnimplementedError();
  }

  @override
  Future<void> setGroupExpand({required String groupTag, required bool isExpand}) {
    throw UnimplementedError();
  }

  @override
  Future<bool> hasPendingHelperUpdate() {
    throw UnimplementedError();
  }

  @override
  Future<bool> restartService() {
    throw UnimplementedError();
  }

  @override
  Stream<ClientClashMode> get clashModeStream => throw UnimplementedError();

  @override
  Stream<ClientStatus> get connectedStatusStream => throw UnimplementedError();

  @override
  Stream<List<ClientGroup>> get groupStream => throw UnimplementedError();

  @override
  Stream<List<ClientLog>> get logStream => throw UnimplementedError();

  @override
  Stream<ProxyState> get proxyStateStream => throw UnimplementedError();

  @override
  Future<String> getSingBoxVersion() {
    throw UnimplementedError();
  }

  @override
  Future<WindowsServiceStatus> queryServiceStatus() {
    throw UnimplementedError();
  }

  @override
  Future<bool> uninstallService() {
    throw UnimplementedError();
  }

  @override
  Future<bool> startService() {
    throw UnimplementedError();
  }

  @override
  Future<bool> stopService() {
    throw UnimplementedError();
  }

  @override
  Future<bool> installService({
    required String serviceName,
    required String displayName,
    required String description,
  }) {
    throw UnimplementedError();
  }
}

void main() {
  final FlutterSingBoxPlatform initialPlatform = FlutterSingBoxPlatform.instance;

  test('$MethodChannelFlutterSingBox is the default instance', () {
    expect(initialPlatform, isInstanceOf<MethodChannelFlutterSingBox>());
  });

  // test('getPlatformVersion', () async {
  //   FlutterSingBox flutterSingBoxPlugin = FlutterSingBox();
  //   MockFlutterSingBoxPlatform fakePlatform = MockFlutterSingBoxPlatform();
  //   FlutterSingBoxPlatform.instance = fakePlatform;
  //
  //   expect(await flutterSingBoxPlugin.getPlatformVersion(), '42');
  // });
}
