import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_sing_box/flutter_sing_box.dart';
import 'package:flutter_sing_box/flutter_sing_box_platform_interface.dart';
import 'package:flutter_sing_box/src/constants/windows_constants.dart';
import 'package:flutter_sing_box/src/windows/config_port_patcher.dart';
import 'package:flutter_sing_box/src/windows/port_bind_error.dart';
import 'package:flutter_sing_box/src/windows/port_resolver.dart';
import 'package:path/path.dart' as p;

/// helper 服务本地 HTTP API 客户端（/start /stop /restart /status）。
class HelperHttpClient {
  /// helper API 成功返回值字符串。
  static const String successValue = 'success';

  /// 启动端口回退的最大尝试次数（首次 + 2 次重试）。
  static const int _maxStartAttempts = 3;

  FlutterSingBoxWindows get _platform => FlutterSingBoxPlatform.instance as FlutterSingBoxWindows;

  /// 配置读取器：每次请求前现读 helper.json 取最新端口。
  ///
  /// helper API 监听随机端口，服务每次重启（含崩溃自愈）都会换端口并回写
  /// helper.json——任何跨调用的端口缓存都会在服务重启后拿到作废端口，
  /// 导致所有请求 connection refused 直到重启 App（issue #19 验收发现）。
  final Future<HelperConfig?> Function() _loadConfig;

  /// 端口解析器：按首选 → 上次实际 → 固定候选 → 随机选择可绑定端口。
  final PortResolver _resolver;

  /// 配置端口改写器：start 前把选中端口写回 sing-box 配置。
  final ConfigPortPatcher _patcher;

  /// 能不能连上本机的 [port]。
  final Future<bool> Function(int port) _canConnect;

  HelperHttpClient._(this._loadConfig, this._resolver, this._patcher, this._canConnect);

  static final HelperHttpClient _instance = HelperHttpClient._(
    _readHelperConfig,
    PortResolver(),
    const ConfigPortPatcher(),
    canConnect,
  );

  /// 单例工厂构造器。
  factory HelperHttpClient() => _instance;

  /// 仅供测试：注入配置读取器构造独立实例（如返回固定端口/动态换端口）。
  ///
  /// [resolver] / [patcher] 可选注入假实现，缺省走真实探测与真实文件改写。
  @visibleForTesting
  HelperHttpClient.forTest(
    Future<HelperConfig?> Function() loadConfig, {
    PortResolver? resolver,
    ConfigPortPatcher? patcher,
    Future<bool> Function(int port)? canConnect,
  }) : this._(
         loadConfig,
         resolver ?? PortResolver(),
         patcher ?? const ConfigPortPatcher(),
         canConnect ?? ((_) async => true),
       );

  /// 连一下本机的 [port]，连上就断开。
  @visibleForTesting
  static Future<bool> canConnect(int port) async {
    try {
      final io.Socket socket = await io.Socket.connect(
        '127.0.0.1',
        port,
        timeout: const Duration(milliseconds: 300),
      );
      socket.destroy();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Dio 实例（baseUrl 不含端口，每次请求现拼）。
  late final Dio dio = _initDio();

  Dio _initDio() {
    final Dio dio = Dio(
      BaseOptions(
        baseUrl: 'http://127.0.0.1:',
        // helper 端 /start 含就绪探测（最长约 10 秒）、/stop 含优雅停止+强杀确认（最长约 10 秒），
        // 客户端超时须覆盖服务端最长耗时，否则会先于 helper 返回真实结果而超时
        connectTimeout: Duration(seconds: 15),
        receiveTimeout: Duration(seconds: 15),
      ),
    );
    dio.interceptors.add(LogInterceptor(responseBody: true));
    return dio;
  }

  /// 发 GET 到 helper API，返回解码后的响应数据。
  ///
  /// 端口每次现取；连接被拒/超时（撞上服务 1 秒自动重启窗口、旧端口已死）时
  /// 重读配置换新端口再试一次，仍失败才抛出。
  Future<dynamic> _get(String path) async {
    var config = await _loadConfig();
    if (config == null) throw Exception('Helper config not found');
    try {
      final result = await dio.get('${config.helperPort}$path');
      return result.data;
    } on DioException catch (e) {
      if (e.type != DioExceptionType.connectionError &&
          e.type != DioExceptionType.connectionTimeout) {
        rethrow;
      }
      config = await _loadConfig();
      if (config == null) throw Exception('Helper config not found');
      final result = await dio.get('${config.helperPort}$path');
      return result.data;
    }
  }

  /// 把异常转成面向用户的错误文本：优先取 helper 的 HTTP 响应体
  /// （含内核退出原因与 sing-box 真实输出），其余回退 toString
  String _errorMessage(Object e) {
    if (e is DioException) {
      final data = e.response?.data;
      if (data is String && data.isNotEmpty) {
        return data;
      }
    }
    return e.toString();
  }

  /// 启动 sing-box（GET /start）；状态经 [FlutterSingBoxWindows.emitProxyState] 下发，失败不抛出。
  ///
  /// 启动前从 storage 取用户首选端口并解析可用端口、写回配置，再请求 helper；
  /// 端口绑定失败（TOCTOU 抢占、系统排除段）时换端口重试，最多 3 次尝试。
  /// `starting` 只 emit 一次，重试期间不会闪现中间 stopped。
  Future<void> start() async {
    final int run = ++_run;
    _platform.emitProxyState(ProxyState.starting);
    try {
      final answer = await _inTurn(run, (isActive) async {
        final HelperConfig? config = await _loadConfig();
        if (!isActive()) return null;
        if (config == null) {
          return (failure: 'Helper config not found', hasClashApi: false);
        }
        final String configPath = config.singBoxConfig;
        final ConfigPorts? parsed = await _patcher.read(configPath);
        if (!isActive()) return null;
        final String? failure;
        if (parsed == null) {
          // 配置不可读：无法改写端口，用原配置直接启动一次；实际端口无法确认。
          failure = await _requestOnce('/start');
          // 清空 effective，消费方回退首选值。
          _clearEffective();
        } else {
          failure = await _runWithPortFallback(
            helperPath: '/start',
            configPath: configPath,
            parsed: parsed,
            initialPorts: () => _resolveStartPorts(parsed),
            nextPorts: (exclude) => _resolveStartPorts(parsed, exclude: exclude),
          );
        }
        return (failure: failure, hasClashApi: parsed?.clashApi != null);
      });
      if (answer == null) {
        await _finishStart(run, '启动已取消。', hasClashApi: false);
        return;
      }
      await _finishStart(run, answer.failure, hasClashApi: answer.hasClashApi);
    } catch (e) {
      // 错误唯一出口是状态流：emit 带 errMessage 的 stopped 归位状态机，不再上抛异常。
      // 解析端口全部失败等意外同样落在这里；绝不保留旧 effective。
      _clearEffective();
      if (run == _run) {
        _platform.emitProxyState(ProxyStopped(errMessage: _errorMessage(e)));
      }
    }
  }

  /// 第几次启动或重启。后面又有一次时，前一次的等待作废，状态由后一次写。
  int _run = 0;

  /// 停止过几次。
  int _stops = 0;

  /// 前一次启动或重启的请求，helper 答复了（不论成败）就完成。
  Future<void> _turn = Future<void>.value();

  /// 有几次启动或重启还没有得到答复。
  int _unanswered = 0;

  /// 前一次启动或重启得到答复以后再发 [request]；轮到时后面又有一次、或者已经停止了，就不发，返回 null。
  ///
  /// helper 还没有答复时又收到重启，前一次会发现自己的内核没了，把正在运行的（刚启动的新内核）停掉。
  /// 它最多等 2 秒就答复。
  Future<T?> _inTurn<T>(int run, Future<T?> Function(bool Function() isActive) request) {
    final int stops = _stops;
    bool isActive() => run == _run && stops == _stops;
    final Future<T?> mine = _turn.then((_) => isActive() ? request(isActive) : null);
    _unanswered++;
    _turn = mine.then((_) {}, onError: (_) {}).whenComplete(() => _unanswered--);
    return mine;
  }

  /// 正在等内核准备好的那一次（见 [_untilReady]）。
  Future<String?>? _waiting;

  /// helper 答复以后写状态：[failure] 不为 null 是启动失败，否则等内核准备好再写已连接。
  Future<void> _finishStart(int run, String? failure, {required bool hasClashApi}) async {
    if (failure == null && hasClashApi && run == _run) {
      failure = await (_waiting = _untilReady(run));
    }
    if (run != _run) return;
    if (failure != null) {
      _clearEffective();
      _platform.emitProxyState(ProxyStopped(errMessage: failure));
      return;
    }
    _platform.emitProxyState(ProxyState.started);
  }

  /// 等到 Clash API 连得上，返回 null；内核退出时返回原因。
  ///
  /// helper 最多等 2 秒，内核没有退出就算成功。内核先下载没有缓存的规则集，再建 Tun 网卡和本机
  /// 代理端口，最后才打开 Clash API；它连得上，前面的就都好了。下载没有时限，这里也不设：
  /// 用户可以取消，那时内核会退出。
  Future<String?> _untilReady(int run) async {
    while (run == _run && !await _clashApiReady()) {
      try {
        if (await probeStatus() != 'running') return '代理内核已停止运行。';
      } catch (_) {
        return 'Clash Service 服务意外停止运行。';
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    return null;
  }

  /// 不知道端口时（没有记下来）没有可等的，算好了。
  Future<bool> _clashApiReady() async {
    final int? port = CsSettingsStorage().effectiveClashApiPort;
    return port == null || await _canConnect(port);
  }

  /// 带端口回退的启动/重启请求，返回 null 表示成功，否则为面向用户的错误文本。
  ///
  /// 每次尝试先 [ConfigPortPatcher.patch] 写回选中端口再请求 [helperPath]；
  /// 失败且为端口绑定错误时把失败端口加入排除集、重新解析端口重试，
  /// 最多 [_maxStartAttempts] 次。patch 失败（配置不可写）时不重试——
  /// 配置端口未变，重试只会打到同一个端口。
  Future<String?> _runWithPortFallback({
    required String helperPath,
    required String configPath,
    required ConfigPorts? parsed,
    required Future<ResolvedPorts> Function() initialPorts,
    required Future<ResolvedPorts> Function(Set<int> exclude) nextPorts,
  }) async {
    final Set<int> attempted = <int>{};
    ResolvedPorts ports = await initialPorts();
    String? lastError;
    for (int attempt = 0; attempt < _maxStartAttempts; attempt++) {
      debugPrint(
        '[HelperHttpClient] $helperPath 第 ${attempt + 1} 次尝试：'
        'mixed=${ports.mixed}，clashApi=${ports.clashApi}，已尝试=$attempted',
      );
      final bool patched = await _patcher.patch(
        configPath,
        mixed: ports.mixed,
        clashApi: ports.clashApi,
      );
      if (!patched) {
        // 配置无法改写：sing-box 会按配置原端口绑定，persist 配置端口后只启动一次。
        if (parsed != null) {
          _persistEffective(mixed: parsed.mixed, clashApi: parsed.clashApi);
        }
        return _requestOnce(helperPath);
      }
      final String? error = await _requestOnce(helperPath);
      if (error == null) {
        _persistEffective(mixed: ports.mixed, clashApi: ports.clashApi);
        return null;
      }
      lastError = error;
      if (!isPortBindError(error)) {
        return error;
      }
      final int? failedPort = failedPortFromError(error);
      if (failedPort != null) {
        attempted.add(failedPort);
      } else {
        // 错误文本解析不出失败端口（如 `listen tcp: bind: ...`）时，
        // 把本次已 patch 的端口计入排除集：既避免下一轮重选回同一端口，
        // 也保证最终错误提示不会退化为「已尝试 无」。
        if (parsed?.mixed != null) {
          attempted.add(ports.mixed);
        }
        if (parsed?.clashApi != null) {
          attempted.add(ports.clashApi);
        }
      }
      if (attempt == _maxStartAttempts - 1) {
        break;
      }
      ports = await nextPorts(<int>{...attempted});
    }
    return _formatPortFailure(attempted, lastError!);
  }

  /// 解析启动端口：首选一律取 storage 用户设置，配置里的端口只作 effective 缺失时的兜底。
  ///
  /// 只对 [parsed] 中存在的字段做探测/回退：字段不存在时无法 patch，
  /// 直接用首选值，避免注册表/Clash 客户端指向无人监听的端口。
  Future<ResolvedPorts> _resolveStartPorts(
    ConfigPorts parsed, {
    Set<int> exclude = const <int>{},
  }) async {
    final CsSettingsStorage storage = CsSettingsStorage();
    final int preferredMixed = storage.mixedPort;
    final int preferredClashApi = storage.getClashApiPort();
    final int? lastEffectiveMixed = storage.effectiveMixedPort ?? parsed.mixed;
    final int? lastEffectiveClashApi = storage.effectiveClashApiPort ?? parsed.clashApi;

    if (parsed.mixed != null && parsed.clashApi != null) {
      return _resolver.resolvePair(
        preferredMixed: preferredMixed,
        lastEffectiveMixed: lastEffectiveMixed,
        preferredClashApi: preferredClashApi,
        lastEffectiveClashApi: lastEffectiveClashApi,
        exclude: exclude,
      );
    }
    if (parsed.mixed != null) {
      final int mixed = await _resolver.resolve(
        preferred: preferredMixed,
        lastEffective: lastEffectiveMixed,
        candidates: PortResolver.mixedCandidates,
        reserved: <int>{...exclude, preferredClashApi},
      );
      return ResolvedPorts(mixed: mixed, clashApi: preferredClashApi);
    }
    if (parsed.clashApi != null) {
      final int clashApi = await _resolver.resolve(
        preferred: preferredClashApi,
        lastEffective: lastEffectiveClashApi,
        candidates: PortResolver.clashApiCandidates,
        reserved: <int>{...exclude, preferredMixed},
      );
      return ResolvedPorts(mixed: preferredMixed, clashApi: clashApi);
    }
    // 配置中没有可改写的端口字段：直接用首选，不探测。
    return ResolvedPorts(mixed: preferredMixed, clashApi: preferredClashApi);
  }

  /// 按 D4 规则选择重启端口：旧 sing-box 仍占用实际端口，不能预检它。
  ///
  /// 各字段独立判断：配置无该字段 → 用首选（无法改写）；首选 == 上次实际 →
  /// 直接沿用（不探测）；上次实际存在 → 探测首选，可用则切换、否则沿用上次实际；
  /// 上次实际缺失 → 用配置端口（服务在跑，配置即实际）；其余 → 用首选。
  /// Clash API 与 mixed 相等时换一个 Clash API 候选，避免两者绑定冲突。
  Future<ResolvedPorts> _chooseRestartPorts({
    required int preferredMixed,
    required int? effectiveMixed,
    required int preferredClashApi,
    required int? effectiveClashApi,
    required ConfigPorts? parsed,
    required Set<int> exclude,
  }) async {
    final int mixed = await _chooseRestartPort(
      preferred: preferredMixed,
      effective: effectiveMixed,
      parsedPort: parsed?.mixed,
    );
    int clashApi = await _chooseRestartPort(
      preferred: preferredClashApi,
      effective: effectiveClashApi,
      parsedPort: parsed?.clashApi,
    );
    if (clashApi == mixed) {
      // 两类端口相等时在 Clash API 候选里重选；mixed 已占用，必须排除。
      clashApi = await _resolver.resolve(
        preferred: preferredClashApi,
        lastEffective: effectiveClashApi,
        candidates: PortResolver.clashApiCandidates,
        reserved: <int>{...exclude, mixed},
      );
    }
    return ResolvedPorts(mixed: mixed, clashApi: clashApi);
  }

  /// D4 的单字段端口选择；[parsedPort] 为 null 表示配置中不存在该字段。
  Future<int> _chooseRestartPort({
    required int preferred,
    required int? effective,
    required int? parsedPort,
  }) async {
    if (parsedPort == null) {
      // 配置中不存在：无法改写，直接用首选，不探测、不沿用 effective。
      return preferred;
    }
    if (effective != null) {
      if (preferred == effective) {
        // 首选与上次实际一致：直接沿用，无需探测。
        return effective;
      }
      // 旧 sing-box 占用的是 effective；探测首选不会误判自身进程占用。
      return await _resolver.probe(preferred) ? preferred : effective;
    }
    // 服务在运行但 effective 缺失（升级/存储被清）：配置端口即实际端口。
    return parsedPort;
  }

  /// 请求一次 helper API，不 emit 任何状态；成功返回 null，失败返回错误文本。
  Future<String?> _requestOnce(String path) async {
    try {
      final dynamic data = await _get(path);
      if (data == successValue) {
        return null;
      }
      return data is String ? data : data.toString();
    } catch (e) {
      return _errorMessage(e);
    }
  }

  /// 持久化本次实际生效端口；null 表示该字段不存在（写 null 即清除）。
  ///
  /// 存储写失败（MMKV 异常等）只记录日志，绝不上抛——effective 记录是
  /// 尽力而为，start()/restart() 的「失败不抛出」契约优先。
  void _persistEffective({int? mixed, int? clashApi}) {
    try {
      final CsSettingsStorage storage = CsSettingsStorage();
      storage.effectiveMixedPort = mixed;
      storage.effectiveClashApiPort = clashApi;
    } catch (e) {
      debugPrint('[HelperHttpClient] 写入 effective 端口失败（已忽略）：$e');
    }
  }

  /// 清空 effective 端口：启动失败或配置不可读时调用，避免消费方沿用旧端口。
  ///
  /// 底层 [_persistEffective] 已兜住存储异常，本方法同样不会抛出。
  void _clearEffective() => _persistEffective();

  /// 格式化端口回退最终失败的错误文本，保留最后一次原始错误供诊断。
  String _formatPortFailure(Set<int> attempted, String lastError) {
    final String ports = attempted.isEmpty ? '无' : attempted.join('、');
    return '端口自动切换失败（已尝试 $ports）：$lastError';
  }

  /// 停止 sing-box（GET /stop）；失败同样只走状态流。
  Future<void> stop() async {
    _stops++;
    final int run = _run;
    // helper 可能正在重启、等旧内核退出，随后还会把新内核启动起来：等它答复了再停一次。
    // 现在就排进队里，之后又发起的启动在它后面
    Future<dynamic>? again;
    if (_unanswered > 0) {
      again = _turn.then((_) => _get('/stop'));
      _turn = again.then((_) {}, onError: (_) {});
    }
    try {
      _platform.emitProxyState(ProxyState.stopping);
      var data = await _get('/stop');
      if (again != null) data = await again;
      if (data == successValue) {
        // 停的是还在准备的内核：等那一次先报完它的错，之后不再有它的状态
        await _waiting;
        // 等的时候又发起了一次启动，状态由它写
        if (run == _run) _platform.emitProxyState(ProxyState.stopped);
        return;
      }
      throw Exception(data);
    } catch (e) {
      // 与 start/restart 一致：错误唯一出口是状态流
      _platform.emitProxyState(ProxyStopped(errMessage: _errorMessage(e)));
    }
  }

  /// 重启 sing-box（GET /restart），按 D4 规则选择端口并支持绑定失败回退。
  ///
  /// 旧 sing-box 仍占用当前实际端口，不能预检它；因此只在
  /// 「用户首选 ≠ 上次实际」时探测首选，其余情况沿用实际/配置端口。
  /// `starting` 只 emit 一次，重试期间不会闪现中间 stopped；失败不抛出。
  Future<void> restart() async {
    final int run = ++_run;
    _platform.emitProxyState(ProxyState.starting);
    try {
      final answer = await _inTurn(run, (isActive) async {
        final HelperConfig? config = await _loadConfig();
        if (!isActive()) return null;
        if (config == null) {
          return (failure: 'Helper config not found', hasClashApi: false);
        }
        final String configPath = config.singBoxConfig;
        final ConfigPorts? parsed = await _patcher.read(configPath);
        if (!isActive()) return null;
        final String? failure;
        if (parsed == null) {
          // 配置不可读：无法改写端口，用原配置直接重启一次；实际端口无法确认。
          failure = await _requestOnce('/restart');
          // 清空 effective，消费方回退首选值。
          _clearEffective();
        } else {
          final CsSettingsStorage storage = CsSettingsStorage();
          failure = await _runWithPortFallback(
            helperPath: '/restart',
            configPath: configPath,
            parsed: parsed,
            initialPorts: () => _chooseRestartPorts(
              preferredMixed: storage.mixedPort,
              effectiveMixed: storage.effectiveMixedPort,
              preferredClashApi: storage.getClashApiPort(),
              effectiveClashApi: storage.effectiveClashApiPort,
              parsed: parsed,
              exclude: const <int>{},
            ),
            nextPorts: (exclude) => _resolveStartPorts(parsed, exclude: exclude),
          );
        }
        return (failure: failure, hasClashApi: parsed?.clashApi != null);
      });
      if (answer == null) {
        await _finishStart(run, '启动已取消。', hasClashApi: false);
        return;
      }
      await _finishStart(run, answer.failure, hasClashApi: answer.hasClashApi);
    } catch (e) {
      // 错误唯一出口是状态流：emit 带 errMessage 的 stopped 归位状态机，不再上抛异常。
      _clearEffective();
      if (run == _run) {
        _platform.emitProxyState(ProxyStopped(errMessage: _errorMessage(e)));
      }
    }
  }

  /// 查询 helper /status 的原始结果（'running' / 'stopped'）；连接失败抛异常。
  ///
  /// 供连接期间的存活轮询用（FlutterSingBoxWindows._watchHelperAlive），
  /// 与 [status] 不同，本方法不 emit 任何状态。
  Future<String> probeStatus() async {
    final data = await _get('/status');
    return data as String;
  }

  /// 查询状态（GET /status）并推送到代理状态流。
  ///
  /// running 时以 effective 为准恢复实际端口：两个 effective 键都已存在则
  /// 不读配置、不覆盖；任一缺失才读配置，只补缺失项（已有键不动）。启动链中
  /// `init()` 的状态恢复先于配置合并执行，若用配置覆盖 effective，会与
  /// 正在运行的 sing-box 实际端口（可能已回退）不一致。stopped 分支不读配置。
  Future<void> status() async {
    try {
      final data = await _get('/status');
      if (data == 'running') {
        await _restoreEffectivePorts();
        if (!await _clashApiReady() && await _configHasClashApi()) {
          // 内核还在准备（App 是这时重新打开的）：不拖住调用方，好了再写已连接
          _platform.emitProxyState(ProxyState.starting);
          unawaited(_finishStart(++_run, null, hasClashApi: true));
          return;
        }
        _platform.emitProxyState(ProxyState.started);
      } else {
        _platform.emitProxyState(ProxyState.stopped);
      }
    } catch (e) {
      throw Exception('Error querying helper status: $e');
    }
  }

  Future<bool> _configHasClashApi() async {
    final HelperConfig? config = await _loadConfig();
    return config != null && (await _patcher.read(config.singBoxConfig))?.clashApi != null;
  }

  /// 补齐缺失的 effective 端口：已有键不动，缺失键用配置端口兜底。
  ///
  /// 配置不可读（[ConfigPortPatcher.read] 返回 null）时保持缺失状态，
  /// 消费方回退首选值，不臆造实际端口。
  Future<void> _restoreEffectivePorts() async {
    final CsSettingsStorage storage = CsSettingsStorage();
    final int? effectiveMixed = storage.effectiveMixedPort;
    final int? effectiveClashApi = storage.effectiveClashApiPort;
    if (effectiveMixed != null && effectiveClashApi != null) {
      return;
    }
    final HelperConfig? config = await _loadConfig();
    if (config == null) {
      return;
    }
    final ConfigPorts? parsed = await _patcher.read(config.singBoxConfig);
    if (parsed == null) {
      return;
    }
    // 只补缺失键：已有 effective 是上次实际生效端口，不能被配置覆盖。
    if (effectiveMixed == null && parsed.mixed != null) {
      storage.effectiveMixedPort = parsed.mixed;
    }
    if (effectiveClashApi == null && parsed.clashApi != null) {
      storage.effectiveClashApiPort = parsed.clashApi;
    }
  }

  /// 默认配置读取器：从 App 存储目录读 helper.json。
  static Future<HelperConfig?> _readHelperConfig() async {
    final io.Directory dir = await CoreStorage().getStorageDirectory();
    final io.File configFile = io.File(p.join(dir.path, WindowsConstants.helperConfigFileName));
    if (!await configFile.exists()) {
      return null;
    }
    final String configJson = await configFile.readAsString();
    return HelperConfig.fromJson(json.decode(configJson));
  }
}
