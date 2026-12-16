import 'package:flutter_sing_box/src/windows/port_resolver.dart';
import 'package:flutter_test/flutter_test.dart';

/// 生成只认 [available] 集合的探测函数，测试不依赖真实端口占用情况。
PortProbe probeOnly(Set<int> available) =>
    (int port) async => available.contains(port);

/// 模拟随机端口获取失败。
Future<int> randomFail() async => throw Exception('无可用随机端口');

void main() {
  group('PortResolver.resolve', () {
    test('preferred 可用时返回 preferred', () async {
      final resolver = PortResolver(probe: probeOnly({8890}));
      expect(
        await resolver.resolve(preferred: 8890, candidates: const [7890, 8891]),
        8890,
      );
    });

    test('preferred 不可用时按候选顺序返回第一个可用端口', () async {
      final resolver = PortResolver(probe: probeOnly({7890}));
      expect(
        await resolver.resolve(preferred: 8890, candidates: const [7890, 8891]),
        7890,
      );
    });

    test('preferred 与候选都不可用时回退随机端口', () async {
      final resolver = PortResolver(
        probe: probeOnly(const {}),
        randomFreePort: () async => 54321,
      );
      expect(
        await resolver.resolve(preferred: 8890, candidates: const [7890, 8891]),
        54321,
      );
    });

    test('lastEffective 可用时优先于候选', () async {
      final resolver = PortResolver(probe: probeOnly({8899, 7890}));
      expect(
        await resolver.resolve(
          preferred: 8890,
          lastEffective: 8899,
          candidates: const [7890],
        ),
        8899,
      );
    });

    test('reserved 中的端口被跳过', () async {
      final probed = <int>[];
      final resolver = PortResolver(
        probe: (port) async {
          probed.add(port);
          return true;
        },
      );
      final result = await resolver.resolve(
        preferred: 8890,
        lastEffective: 8899,
        candidates: const [8890, 8891, 8899, 8892],
        reserved: const {8890, 8899},
      );
      expect(result, 8891);
      expect(probed, [8891]);
    });

    test('重复端口只探测一次', () async {
      final probed = <int>[];
      final resolver = PortResolver(
        probe: (port) async {
          probed.add(port);
          return port == 8891;
        },
      );
      final result = await resolver.resolve(
        preferred: 8890,
        lastEffective: 7890,
        candidates: const [8890, 7890, 8891],
      );
      expect(result, 8891);
      expect(probed, [8890, 7890, 8891]);
    });

    test('越界端口不探测直接跳过', () async {
      final probed = <int>[];
      final resolver = PortResolver(
        probe: (port) async {
          probed.add(port);
          return true;
        },
      );
      final result = await resolver.resolve(
        preferred: 80,
        lastEffective: 70000,
        candidates: const [1023, 7890, 65536],
      );
      expect(result, 7890);
      expect(probed, [7890]);
    });

    test('全部失败且随机端口抛异常时抛 PortResolveException', () async {
      final resolver = PortResolver(
        probe: probeOnly(const {}),
        randomFreePort: randomFail,
      );
      await expectLater(
        resolver.resolve(preferred: 8890, candidates: const [7890]),
        throwsA(isA<PortResolveException>()),
      );
    });
  });

  group('PortResolver.resolvePair', () {
    test('Clash API 跳过 mixed 已选端口，两者不相等', () async {
      final resolver = PortResolver(probe: probeOnly({8890, 9090}));
      final ports = await resolver.resolvePair(
        preferredMixed: 8890,
        preferredClashApi: 8890,
      );
      expect(ports.mixed, 8890);
      expect(ports.clashApi, 9090);
      expect(ports.mixed, isNot(ports.clashApi));
    });

    test('exclude 同时作用于 mixed 与 Clash API', () async {
      final resolver = PortResolver(probe: probeOnly({7890, 9091}));
      final ports = await resolver.resolvePair(
        preferredMixed: 8890,
        preferredClashApi: 9090,
        exclude: const {8890, 9090},
      );
      expect(ports.mixed, 7890);
      expect(ports.clashApi, 9091);
    });
  });

  group('PortResolver.probe', () {
    test('越界端口直接返回 false', () async {
      final resolver = PortResolver();
      expect(await resolver.probe(80), isFalse);
      expect(await resolver.probe(65536), isFalse);
    });
  });
}
