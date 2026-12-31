import 'dart:convert';

import 'package:flutter_sing_box/flutter_sing_box.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  setUp(CsSettingsStorage.mockInit); // 注入 MemoryStorage,隔离 MMKV

  group('proxyMode', () {
    test('未设置时默认为 tun', () {
      expect(CsSettingsStorage().proxyMode, ProxyMode.tun);
    });
    test('设为 systemProxy 后读取为 systemProxy', () {
      CsSettingsStorage().proxyMode = ProxyMode.systemProxy;
      expect(CsSettingsStorage().proxyMode, ProxyMode.systemProxy);
    });
  });

  group('mixedPort', () {
    test('未设置时默认为 8890', () {
      expect(CsSettingsStorage().mixedPort, 8890);
    });
    test('设为 7890 后读取为 7890', () {
      CsSettingsStorage().mixedPort = 7890;
      expect(CsSettingsStorage().mixedPort, 7890);
    });
  });

  group('systemProxyActive', () {
    test('未设置时默认为 false', () {
      expect(CsSettingsStorage().systemProxyActive, isFalse);
    });
    test('设为 true 后读取为 true', () {
      CsSettingsStorage().systemProxyActive = true;
      expect(CsSettingsStorage().systemProxyActive, isTrue);
    });
  });

  group('effective 端口', () {
    test('effective 端口默认空', () {
      CsSettingsStorage.mockInit();
      expect(CsSettingsStorage().effectiveMixedPort, isNull);
      expect(CsSettingsStorage().effectiveClashApiPort, isNull);
    });

    test('effective 端口可写可清', () {
      CsSettingsStorage.mockInit();
      final s = CsSettingsStorage();
      s.effectiveMixedPort = 8899;
      s.effectiveClashApiPort = 9091;
      expect(s.effectiveMixedPort, 8899);
      expect(s.effectiveClashApiPort, 9091);
      s.effectiveMixedPort = null;
      expect(s.effectiveMixedPort, isNull);
    });
  });

  group('notificationLabels', () {
    setUp(CsSettingsStorage.mockInit);

    test('写进原生侧读的那个键（字段名和 Kotlin 侧一致）', () {
      CsSettingsStorage().setNotificationLabels(
        const NotificationLabels(
          stop: '断开',
          nextNode: '下一个节点',
          chooseNode: '选节点',
          switchedTo: '已换到 {node}',
          starting: '连接中',
          started: '已连接',
          channel: '连接状态',
          direct: '直连，不经过节点',
          hiddenInNodeName: ['X'],
          notNodeWords: ['Y'],
          lostTitle: 'VPN 已断开',
          lostText: '正文',
          lostChannel: '意外断开',
        ),
      );
      expect(jsonDecode(CsSettingsStorage.storage.getString('notification_labels')!), {
        'stop': '断开',
        'nextNode': '下一个节点',
        'chooseNode': '选节点',
        'switchedTo': '已换到 {node}',
        'starting': '连接中',
        'started': '已连接',
        'channel': '连接状态',
        'direct': '直连，不经过节点',
        'hiddenInNodeName': ['X'],
        'notNodeWords': ['Y'],
        'lostTitle': 'VPN 已断开',
        'lostText': '正文',
        'lostChannel': '意外断开',
      });
    });

    test('设为 null 后清掉', () {
      const labels = NotificationLabels(
        stop: 'a',
        nextNode: 'b',
        chooseNode: 'c',
        switchedTo: 'd',
        starting: 'e',
        started: 'f',
        channel: 'g',
        direct: 'h',
      );
      CsSettingsStorage().setNotificationLabels(labels);
      CsSettingsStorage().setNotificationLabels(null);
      expect(CsSettingsStorage.storage.getString('notification_labels'), isNull);
    });
  });
}
