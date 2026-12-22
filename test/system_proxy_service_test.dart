import 'package:flutter_sing_box/src/storage/cs_settings_storage.dart';
import 'package:flutter_sing_box/src/windows/system_proxy_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// 用一份内存里的「注册表」代替 Internet Settings。
class _FakeApplier implements SystemProxyApplier {
  _FakeApplier([this.current = const SystemProxySettings()]);

  SystemProxySettings current;
  int writes = 0;
  bool failRead = false;
  bool failWrite = false;

  @override
  Future<SystemProxySettings> read() async {
    if (failRead) throw StateError('读不了');
    return current;
  }

  @override
  Future<void> write(SystemProxySettings settings) async {
    if (failWrite) throw StateError('写不了');
    writes++;
    // 与真实实现一致：为 null 的项不动
    current = SystemProxySettings(
      proxyEnable: settings.proxyEnable ?? current.proxyEnable,
      proxyServer: settings.proxyServer ?? current.proxyServer,
      proxyOverride: settings.proxyOverride ?? current.proxyOverride,
    );
  }
}

const _userProxy = SystemProxySettings(
  proxyEnable: 1,
  proxyServer: '127.0.0.1:3128',
  proxyOverride: '*.example.com;<local>',
);

void main() {
  setUp(CsSettingsStorage.mockInit);

  test('enable 以默认端口拼代理地址并置标志 true', () async {
    final fake = _FakeApplier();
    await SystemProxyService(applier: fake).enable();
    expect(fake.current.proxyEnable, 1);
    expect(fake.current.proxyServer, '127.0.0.1:8890');
    expect(fake.current.proxyOverride, '<local>');
    expect(CsSettingsStorage().systemProxyActive, isTrue);
  });

  test('mixedPort 改为 7890 后 enable 用 7890', () async {
    CsSettingsStorage().mixedPort = 7890;
    final fake = _FakeApplier();
    await SystemProxyService(applier: fake).enable();
    expect(fake.current.proxyServer, '127.0.0.1:7890');
  });

  test('enable 优先使用 effective 端口', () async {
    CsSettingsStorage().mixedPort = 8890;
    CsSettingsStorage().effectiveMixedPort = 8899;
    final fake = _FakeApplier();
    await SystemProxyService(applier: fake).enable();
    expect(fake.current.proxyServer, '127.0.0.1:8899');
  });

  test('用户原来设了手动代理：断开后三项都写回原值', () async {
    final fake = _FakeApplier(_userProxy);
    final service = SystemProxyService(applier: fake);
    await service.enable();
    expect(fake.current.proxyServer, '127.0.0.1:8890');

    await service.disable();
    expect(fake.current, _userProxy);
    expect(CsSettingsStorage().systemProxyActive, isFalse);
  });

  test('原来没有这几项：断开后代理关掉，地址和例外写成空字符串，不留下本机地址', () async {
    final fake = _FakeApplier();
    final service = SystemProxyService(applier: fake);
    await service.enable();
    await service.disable();
    expect(
      fake.current,
      const SystemProxySettings(proxyEnable: 0, proxyServer: '', proxyOverride: ''),
    );
    expect(CsSettingsStorage().systemProxyActive, isFalse);
  });

  test('原来开着代理但没有地址：断开后地址为空，不指向已经停掉的本机端口', () async {
    final fake = _FakeApplier(const SystemProxySettings(proxyEnable: 1, proxyOverride: '<local>'));
    final service = SystemProxyService(applier: fake);
    await service.enable();
    await service.disable();
    expect(
      fake.current,
      const SystemProxySettings(proxyEnable: 1, proxyServer: '', proxyOverride: '<local>'),
    );
  });

  test('原来关着代理、有地址、没有例外项：断开后例外为空，之后用户自己开代理也不会被认成残留', () async {
    final fake = _FakeApplier(
      const SystemProxySettings(proxyEnable: 0, proxyServer: '127.0.0.1:7890'),
    );
    final service = SystemProxyService(applier: fake);
    await service.enable();
    await service.disable();
    expect(
      fake.current,
      const SystemProxySettings(proxyEnable: 0, proxyServer: '127.0.0.1:7890', proxyOverride: ''),
    );
  });

  test('已经开着时再 enable（重连、换端口）不覆盖原值的备份', () async {
    final fake = _FakeApplier(_userProxy);
    final service = SystemProxyService(applier: fake);
    await service.enable();
    CsSettingsStorage().effectiveMixedPort = 8899;
    await service.enable();
    expect(fake.current.proxyServer, '127.0.0.1:8899');

    await service.disable();
    expect(fake.current, _userProxy);
  });

  test('原来开着本机代理、没有例外项：连续两次连接断开后代理仍开着，例外为空', () async {
    final fake = _FakeApplier(
      const SystemProxySettings(proxyEnable: 1, proxyServer: '127.0.0.1:3128'),
    );
    final service = SystemProxyService(applier: fake);
    for (var i = 0; i < 2; i++) {
      await service.enable();
      await service.disable();
      expect(fake.current.proxyEnable, 1, reason: '第 ${i + 1} 次断开后 ProxyEnable');
      expect(fake.current.proxyServer, '127.0.0.1:3128', reason: '第 ${i + 1} 次断开后 ProxyServer');
      expect(fake.current.proxyOverride, '', reason: '第 ${i + 1} 次断开后 ProxyOverride');
    }
  });

  test('断开时写注册表失败：标志和备份都留着，下次（启动时的自愈）照样写回原值', () async {
    final fake = _FakeApplier(_userProxy);
    final service = SystemProxyService(applier: fake);
    await service.enable();

    fake.failWrite = true;
    await service.disable();
    expect(CsSettingsStorage().systemProxyActive, isTrue);
    expect(fake.current.proxyServer, '127.0.0.1:8890');

    fake.failWrite = false;
    await service.disable();
    expect(fake.current, _userProxy);
    expect(CsSettingsStorage().systemProxyActive, isFalse);
  });

  test('读不到原来的设置：照常写入代理，断开时只关掉代理', () async {
    final fake = _FakeApplier(_userProxy)..failRead = true;
    final service = SystemProxyService(applier: fake);
    await service.enable();
    expect(fake.current.proxyEnable, 1);
    expect(fake.current.proxyServer, '127.0.0.1:8890');
    expect(CsSettingsStorage().systemProxyActive, isTrue);

    await service.disable();
    expect(
      fake.current,
      const SystemProxySettings(
        proxyEnable: 0,
        proxyServer: '127.0.0.1:8890',
        proxyOverride: '<local>',
      ),
    );
    expect(CsSettingsStorage().systemProxyActive, isFalse);
  });

  test('注册表里留着本 App 以前写的代理（标志已丢，如卸载后重装）：断开后代理是关的', () async {
    final fake = _FakeApplier(
      const SystemProxySettings(
        proxyEnable: 1,
        proxyServer: '127.0.0.1:8890',
        proxyOverride: '<local>',
      ),
    );
    final service = SystemProxyService(applier: fake);
    await service.enable();
    await service.disable();
    expect(fake.current.proxyEnable, 0);
  });

  test('用户自己开着别的本机代理、例外只有 <local>（只勾选了「对于本地地址不使用代理服务器」）：断开后原样恢复', () async {
    const own = SystemProxySettings(
      proxyEnable: 1,
      proxyServer: '127.0.0.1:7890',
      proxyOverride: '<local>',
    );
    final fake = _FakeApplier(own);
    final service = SystemProxyService(applier: fake);
    await service.enable();
    expect(fake.current.proxyServer, '127.0.0.1:8890');
    await service.disable();
    expect(fake.current, own);
  });

  test('备份解析不了：断开时只关掉代理，清掉标志和备份，之后不再每次失败', () async {
    CsSettingsStorage().systemProxyActive = true;
    CsSettingsStorage().systemProxyBackup = 'not json';
    final fake = _FakeApplier(
      const SystemProxySettings(
        proxyEnable: 1,
        proxyServer: '127.0.0.1:8890',
        proxyOverride: '<local>',
      ),
    );
    await SystemProxyService(applier: fake).disable();
    expect(fake.current.proxyEnable, 0);
    expect(CsSettingsStorage().systemProxyActive, isFalse);
    expect(CsSettingsStorage().systemProxyBackup, isNull);
  });

  test('旧版本留下的标志（开着、没有备份）：只关掉代理，地址和例外不动', () async {
    CsSettingsStorage().systemProxyActive = true;
    final fake = _FakeApplier(
      const SystemProxySettings(
        proxyEnable: 1,
        proxyServer: '127.0.0.1:8890',
        proxyOverride: '<local>',
      ),
    );
    await SystemProxyService(applier: fake).disable();
    expect(
      fake.current,
      const SystemProxySettings(
        proxyEnable: 0,
        proxyServer: '127.0.0.1:8890',
        proxyOverride: '<local>',
      ),
    );
    expect(CsSettingsStorage().systemProxyActive, isFalse);
  });

  test('连接期间别的代理软件换掉了系统代理：断开后不动它，标志和备份清掉', () async {
    const other = SystemProxySettings(
      proxyEnable: 1,
      proxyServer: '127.0.0.1:7897',
      proxyOverride: 'localhost;127.*;<local>',
    );
    final fake = _FakeApplier(_userProxy);
    final service = SystemProxyService(applier: fake);
    await service.enable();
    fake.current = other;

    await service.disable();
    expect(fake.current, other);
    expect(CsSettingsStorage().systemProxyActive, isFalse);
    expect(CsSettingsStorage().systemProxyBackup, isNull);
  });

  test('别的代理软件接管后又退出（地址是它的，开关已关）：断开后仍写回原值', () async {
    final fake = _FakeApplier(_userProxy);
    final service = SystemProxyService(applier: fake);
    await service.enable();
    fake.current = const SystemProxySettings(
      proxyEnable: 0,
      proxyServer: '127.0.0.1:7897',
      proxyOverride: 'localhost;127.*;<local>',
    );

    await service.disable();
    expect(fake.current, _userProxy);
  });

  test('地址被改写成带协议的写法，指向的仍是本 App 的端口：断开后写回原值', () async {
    final fake = _FakeApplier(_userProxy);
    final service = SystemProxyService(applier: fake);
    await service.enable();
    fake.current = const SystemProxySettings(
      proxyEnable: 1,
      proxyServer: 'http://127.0.0.1:8890',
      proxyOverride: '*.example.com;<local>',
    );

    await service.disable();
    expect(fake.current, _userProxy);
  });

  test('代理开关已经关了、地址还是本 App 写的（关机时只关开关）：下次启动仍写回原值', () async {
    final fake = _FakeApplier(_userProxy);
    final service = SystemProxyService(applier: fake);
    await service.enable();
    fake.current = const SystemProxySettings(
      proxyEnable: 0,
      proxyServer: '127.0.0.1:8890',
      proxyOverride: '<local>',
    );

    await service.disable();
    expect(fake.current, _userProxy);
  });

  test('换过端口再断开：按最后一次写的地址认，照样写回原值', () async {
    final fake = _FakeApplier(_userProxy);
    final service = SystemProxyService(applier: fake);
    await service.enable();
    CsSettingsStorage().effectiveMixedPort = 8899;
    await service.enable();
    // 停止时实际端口的记录可能已经清掉
    CsSettingsStorage().effectiveMixedPort = null;

    await service.disable();
    expect(fake.current, _userProxy);
  });
}
