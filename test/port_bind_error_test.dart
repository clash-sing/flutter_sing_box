import 'package:flutter_sing_box/src/windows/port_bind_error.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('isPortBindError', () {
    test('识别 Windows WSAEACCES（socket 访问被禁止）', () {
      const String msg =
          'FATAL[0000] start service: start inbound: start inbound/mixed[mixed]: '
          'listen tcp 127.0.0.1:8890: bind: An attempt was made to access a socket '
          'in a way forbidden by its access permissions.';
      expect(isPortBindError(msg), isTrue);
      expect(failedPortFromError(msg), 8890);
    });

    test('识别 Windows WSAEADDRINUSE（Only one usage of each socket address）', () {
      const String msg =
          'FATAL[0000] start service: start inbound: start inbound/mixed[mixed]: '
          'listen tcp 127.0.0.1:8890: bind: Only one usage of each socket address '
          '(protocol/network address/port) is normally permitted.';
      expect(isPortBindError(msg), isTrue);
      expect(failedPortFromError(msg), 8890);
    });

    test('识别 address already in use', () {
      const String msg =
          'FATAL[0000] start service: start inbound: start inbound/mixed[mixed]: '
          'listen tcp 127.0.0.1:8890: bind: address already in use';
      expect(isPortBindError(msg), isTrue);
      expect(failedPortFromError(msg), 8890);
    });

    test('识别 permission denied', () {
      const String msg =
          'FATAL[0000] start service: start inbound: start inbound/mixed[mixed]: '
          'listen tcp4 0.0.0.0:80: bind: permission denied';
      expect(isPortBindError(msg), isTrue);
      expect(failedPortFromError(msg), 80);
    });

    test('特征关键字不区分大小写', () {
      const String msg =
          'listen tcp 127.0.0.1:8890: BIND: ONLY ONE USAGE OF EACH SOCKET ADDRESS';
      expect(isPortBindError(msg), isTrue);
      expect(failedPortFromError(msg), 8890);
    });

    test('非端口绑定错误返回 false', () {
      const String msg =
          'FATAL[0000] start service: initial rule-set: decode rule-set[0]: '
          'unexpected EOF';
      expect(isPortBindError(msg), isFalse);
      expect(failedPortFromError(msg), isNull);
    });

    test('没有 bind: 时即使含 permission denied 也返回 false', () {
      const String msg =
          'FATAL[0000] start service: start inbound: open config: permission denied';
      expect(isPortBindError(msg), isFalse);
    });
  });

  group('failedPortFromError', () {
    test('无端口的 bind 错误返回 null', () {
      const String msg =
          'FATAL[0000] start service: start inbound: listen tcp: bind: '
          'Only one usage of each socket address (protocol/network address/port) '
          'is normally permitted.';
      expect(isPortBindError(msg), isTrue);
      expect(failedPortFromError(msg), isNull);
    });

    test('多处 bind: 时取第一个端口', () {
      const String msg =
          'listen tcp 127.0.0.1:8890: bind: address already in use; '
          'listen tcp 127.0.0.1:9090: bind: address already in use';
      expect(failedPortFromError(msg), 8890);
    });

    test('IPv6 监听地址的端口可提取', () {
      const String msg = 'listen tcp [::1]:8890: bind: address already in use';
      expect(failedPortFromError(msg), 8890);
    });

    test('端口与 bind: 之间允许空白', () {
      const String msg = 'listen tcp 127.0.0.1:8890:   bind: permission denied';
      expect(failedPortFromError(msg), 8890);
    });
  });
}
