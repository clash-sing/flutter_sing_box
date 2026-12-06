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
  group('clashApiSecret', () {
    test('第一次读取时生成，之后读到同一个值', () {
      final first = CsSettingsStorage().getClashApiSecret();
      expect(first, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(CsSettingsStorage().getClashApiSecret(), first);
    });

    test('生成的值写入存储，清掉进程内缓存后从同一存储读回同一个值', () {
      final storage = MemoryStorage();
      CsSettingsStorage.mockInit(storage);
      final first = CsSettingsStorage().getClashApiSecret();
      CsSettingsStorage.mockInit(storage); // 换回同一个存储，同时清掉缓存
      expect(CsSettingsStorage().getClashApiSecret(), first);
    });

    test('保存失败时，同一进程里每次读到的仍是同一个值', () {
      CsSettingsStorage.mockInit(_WriteFailingStorage());
      final first = CsSettingsStorage().getClashApiSecret();
      expect(CsSettingsStorage().getClashApiSecret(), first);
    });

    test('clear() 之后重新生成', () {
      final first = CsSettingsStorage().getClashApiSecret();
      CsSettingsStorage().clear();
      expect(CsSettingsStorage().getClashApiSecret(), isNot(first));
    });

    test('不同的存储各自生成，取值不同', () {
      final first = CsSettingsStorage().getClashApiSecret();
      CsSettingsStorage.mockInit();
      expect(CsSettingsStorage().getClashApiSecret(), isNot(first));
    });
  });
}

/// 写入字符串总是失败的存储（例如磁盘写满）。
class _WriteFailingStorage extends MemoryStorage {
  @override
  bool setString(String key, String? value) => false;
}
