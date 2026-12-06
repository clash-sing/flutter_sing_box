import 'dart:io';

/// 探测函数：`port` 当前可绑定则返回 true。
typedef PortProbe = Future<bool> Function(int port);

/// 取一个由操作系统分配的随机空闲端口。
typedef RandomFreePort = Future<int> Function();

/// 端口解析失败异常。
class PortResolveException implements Exception {
  /// 创建异常，[message] 为失败原因。
  const PortResolveException(this.message);

  /// 失败原因（含已尝试的端口列表）。
  final String message;

  @override
  String toString() => message;
}

/// mixed 与 Clash API 的一对端口解析结果。
class ResolvedPorts {
  /// 创建解析结果。
  const ResolvedPorts({required this.mixed, required this.clashApi});

  /// mixed 入站监听端口。
  final int mixed;

  /// Clash API 监听端口。
  final int clashApi;
}

/// Windows 端口解析器。
///
/// 按用户首选 → 上次实际生效值 → 固定候选 → 操作系统随机分配的顺序选出
/// 可绑定端口，并通过 [resolvePair] 保证 mixed 与 Clash API 端口不相等。
/// 真实探测用 loopback 绑定完成，与 sing-box 实际绑定对「占用/系统排除段」
/// 的判断一致；单测可注入 `probe` 与 `randomFreePort` 避免依赖真实端口。
class PortResolver {
  /// 创建解析器；[probe] 与 [randomFreePort] 仅供单测注入，
  /// 默认实现使用真实 socket 绑定探测。
  PortResolver({PortProbe? probe, RandomFreePort? randomFreePort})
    : _probe = probe ?? _defaultProbe,
      _randomFreePort = randomFreePort ?? _defaultRandomFreePort;

  /// mixed 入站的固定候选端口。
  static const List<int> mixedCandidates = [
    7890,
    7897,
    8890,
    8891,
    8892,
    8899,
    10800,
  ];

  /// Clash API 的固定候选端口。
  static const List<int> clashApiCandidates = [9090, 9091, 9092, 9097, 9099];

  /// 合法端口下界：跳过 1024 以下的 well-known 端口。
  static const int _minPort = 1024;

  /// 合法端口上界。
  static const int _maxPort = 65535;

  final PortProbe _probe;
  final RandomFreePort _randomFreePort;

  /// 探测 [port] 是否可绑定。
  Future<bool> probe(int port) => _probe(port);

  /// 按 preferred → [lastEffective] → [candidates] → 随机 的顺序解析端口。
  ///
  /// 端口须落在 1024..65535 且不在 [reserved] 中，重复值只探测一次。
  /// 全部失败时抛出 [PortResolveException]。
  Future<int> resolve({
    required int preferred,
    int? lastEffective,
    required List<int> candidates,
    Set<int> reserved = const <int>{},
  }) async {
    final Set<int> seen = <int>{};
    final List<int> attempted = <int>[];
    final List<int> ordered = <int>[preferred, ?lastEffective, ...candidates];
    for (final int port in ordered) {
      if (!_isUsable(port, reserved) || !seen.add(port)) {
        continue;
      }
      attempted.add(port);
      if (await _probe(port)) {
        return port;
      }
    }
    // 固定序列全部失败后由系统分配随机空闲端口；分配成功即视为可用（bind 已证明）。
    Object? randomError;
    try {
      final int randomPort = await _randomFreePort();
      if (_isUsable(randomPort, reserved)) {
        return randomPort;
      }
      randomError = '随机端口 $randomPort 不可用';
    } catch (e) {
      randomError = e;
    }
    throw PortResolveException(
      '无可用端口（已尝试：${attempted.isEmpty ? '无' : attempted.join('、')}）：'
      '$randomError',
    );
  }

  /// 成对解析 mixed 与 Clash API 端口，保证二者不相等。
  ///
  /// [exclude] 中的端口不会分配给任何一类；mixed 已选中的端口也不会分配给
  /// Clash API。
  Future<ResolvedPorts> resolvePair({
    required int preferredMixed,
    int? lastEffectiveMixed,
    required int preferredClashApi,
    int? lastEffectiveClashApi,
    Set<int> exclude = const <int>{},
  }) async {
    final int mixed = await resolve(
      preferred: preferredMixed,
      lastEffective: lastEffectiveMixed,
      candidates: mixedCandidates,
      reserved: exclude,
    );
    final int clashApi = await resolve(
      preferred: preferredClashApi,
      lastEffective: lastEffectiveClashApi,
      candidates: clashApiCandidates,
      reserved: <int>{...exclude, mixed},
    );
    return ResolvedPorts(mixed: mixed, clashApi: clashApi);
  }

  static bool _isUsable(int port, Set<int> reserved) =>
      port >= _minPort && port <= _maxPort && !reserved.contains(port);

  static Future<bool> _defaultProbe(int port) async {
    if (port < _minPort || port > _maxPort) {
      return false;
    }
    try {
      final ServerSocket server = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        port,
      );
      await server.close();
      return true;
    } on SocketException {
      // 端口被占用或落在 Windows 系统排除段（WSAEACCES）时视为不可用；
      // 其它异常不吞掉，交由调用方暴露。
      return false;
    }
  }

  static Future<int> _defaultRandomFreePort() async {
    final ServerSocket server = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    try {
      return server.port;
    } finally {
      await server.close();
    }
  }
}
