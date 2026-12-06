import 'dart:convert';
import 'dart:io';

/// 配置文件中现有的 mixed 与 Clash API 端口。
///
/// 对应字段不存在时为 null——不臆造默认值，调用方据此判断能否改写。
class ConfigPorts {
  /// 创建端口快照。
  const ConfigPorts({this.mixed, this.clashApi});

  /// mixed 入站的 `listen_port`；无 mixed inbound 或字段缺失时为 null。
  ///
  /// null 表示配置中「没有 mixed inbound，或 mixed inbound 没有
  /// `listen_port`」——两者无法区分，调用方一律按「无 mixed 端口」处理。
  /// App 生成的 `using_config.json` 一定包含 mixed inbound 端口；只有
  /// 原生自定义配置可能缺失，此类配置无法 patch，启动时直接使用首选
  /// 端口且不做回退。
  final int? mixed;

  /// `experimental.clash_api.external_controller` 的端口；字段缺失时为 null。
  final int? clashApi;
}

/// 读取 / 改写 App 生成的 `using_config.json` 中的端口字段。
///
/// 所有文件 IO 与 JSON 解析错误都按「不可用」处理（`read` 返回 null、
/// `patch` 返回 false），不向上抛出——端口改写不应阻断启动。
class ConfigPortPatcher {
  /// 创建改写器。
  const ConfigPortPatcher();

  /// 读取配置中现有的端口。
  ///
  /// mixed 取第一个 `type == "mixed"` 的 inbound 的 `listen_port`；
  /// Clash API 取 `external_controller` 最后一个 `:` 后的整数。
  /// [ConfigPorts.mixed] 为 null 表示配置中没有可改写的 mixed 端口
  /// （无 mixed inbound，或 mixed inbound 缺少 `listen_port`）——调用方
  /// 按「无 mixed 端口」处理，直接用首选端口、不探测、不回退；App 生成的
  /// 配置总是带 mixed inbound 端口，仅原生自定义配置可能缺失。
  /// 文件缺失、内容非法或顶层不是 JSON 对象时返回 null。
  Future<ConfigPorts?> read(String configPath) async {
    try {
      final Object? decoded = jsonDecode(await File(configPath).readAsString());
      if (decoded is! Map<String, dynamic>) {
        return null;
      }
      return ConfigPorts(
        mixed: _readMixedPort(decoded),
        clashApi: _readClashApiPort(decoded),
      );
    } catch (_) {
      // 文件缺失、权限不足、JSON 非法等一律视为不可读。
      return null;
    }
  }

  /// 改写配置中的端口并写回，成功返回 true。
  ///
  /// [mixed] 非 null 时写入**所有** `type == "mixed"` 的 inbound 的
  /// `listen_port`；[clashApi] 非 null 且 `external_controller` 存在时保留
  /// host、只替换端口。不存在的 inbound / 字段不会被新增。文件不可读或
  /// 写失败时返回 false，不抛出。
  Future<bool> patch(
    String configPath, {
    required int? mixed,
    required int? clashApi,
  }) async {
    try {
      final File file = File(configPath);
      final Object? decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, dynamic>) {
        return false;
      }
      if (mixed != null) {
        _patchMixedPort(decoded, mixed);
      }
      if (clashApi != null) {
        _patchClashApiPort(decoded, clashApi);
      }
      await file.writeAsString(jsonEncode(decoded));
      return true;
    } catch (_) {
      // 文件不可读 / 非对象 / 写失败等一律视为改写失败。
      return false;
    }
  }

  static int? _readMixedPort(Map<String, dynamic> config) {
    final Object? inbounds = config['inbounds'];
    if (inbounds is! List) {
      return null;
    }
    for (final Object? inbound in inbounds) {
      if (inbound is Map<String, dynamic> && inbound['type'] == 'mixed') {
        final Object? port = inbound['listen_port'];
        return port is int ? port : null;
      }
    }
    return null;
  }

  static int? _readClashApiPort(Map<String, dynamic> config) {
    final Object? controller = _clashApiSection(config)?['external_controller'];
    if (controller is! String) {
      return null;
    }
    final int separator = controller.lastIndexOf(':');
    if (separator < 0) {
      return null;
    }
    return int.tryParse(controller.substring(separator + 1));
  }

  static Map<String, dynamic>? _clashApiSection(Map<String, dynamic> config) {
    final Object? experimental = config['experimental'];
    if (experimental is! Map<String, dynamic>) {
      return null;
    }
    final Object? clashApi = experimental['clash_api'];
    return clashApi is Map<String, dynamic> ? clashApi : null;
  }

  static void _patchMixedPort(Map<String, dynamic> config, int port) {
    final Object? inbounds = config['inbounds'];
    if (inbounds is! List) {
      return;
    }
    for (final Object? inbound in inbounds) {
      if (inbound is Map<String, dynamic> && inbound['type'] == 'mixed') {
        inbound['listen_port'] = port;
      }
    }
  }

  static void _patchClashApiPort(Map<String, dynamic> config, int port) {
    final Map<String, dynamic>? clashApi = _clashApiSection(config);
    final Object? controller = clashApi?['external_controller'];
    if (clashApi == null || controller is! String) {
      return;
    }
    final int separator = controller.lastIndexOf(':');
    if (separator < 0) {
      return;
    }
    // 后缀必须是整数端口；`[::1]` 这类无端口后缀（lastIndexOf(':') 落在
    // IPv6 地址内部）无法安全替换，保持原值不动，避免拼成 `[::9091`。
    if (int.tryParse(controller.substring(separator + 1)) == null) {
      return;
    }
    // 保留 host 部分（含 IPv6 的 `[::1]:9090` 写法），只替换最后一个 `:` 后的端口。
    clashApi['external_controller'] =
        '${controller.substring(0, separator + 1)}$port';
  }
}
