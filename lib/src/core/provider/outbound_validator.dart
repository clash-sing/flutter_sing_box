import '../../data/models/singbox/gen/outbound/outbound.dart' show kOutboundTypeNames;

/// 导入时被跳过的出站。
class SkippedOutbound {
  /// 出站标签（节点名）。
  final String tag;

  /// 出站类型。
  final String type;

  /// 跳过原因。
  final String reason;

  /// 构造一条跳过记录。
  const SkippedOutbound({required this.tag, required this.type, required this.reason});

  @override
  String toString() => '$tag ($type): $reason';
}

/// 按内核的拒收规则检查出站。
///
/// sing-box 加载配置时遇到第一个创建失败的出站就拒收整份配置，报错只带出站
/// 下标、不带节点名。这里把常见的几类在导入时先查出来，由调用方跳过这些节点，
/// 其余节点照常可用。规则对照 sing-box 1.14.9（sing-shadowsocks2、sing-vmess、
/// sing-quic、common/tls）写，只收内核确定会拒收的写法；没列到的写法照常放行，
/// 仍由内核判定。
class OutboundValidator {
  /// shadowsocks：除 2022 系列以外内核认的 method（区分大小写）。
  static const _shadowsocksMethods = {
    'none',
    'aes-128-gcm',
    'aes-192-gcm',
    'aes-256-gcm',
    'chacha20-ietf-poly1305',
    'xchacha20-ietf-poly1305',
    'aes-128-ctr',
    'aes-192-ctr',
    'aes-256-ctr',
    'aes-128-cfb',
    'aes-192-cfb',
    'aes-256-cfb',
    'rc4-md5',
    'chacha20-ietf',
    'xchacha20',
  };

  /// shadowsocks 2022：method → 每段密钥解码后的字节数。
  static const _shadowsocks2022KeyLength = {
    '2022-blake3-aes-128-gcm': 16,
    '2022-blake3-aes-256-gcm': 32,
    '2022-blake3-chacha20-poly1305': 32,
  };

  /// 生成模型会输出 tls 字段的出站类型（模型里带 OutboundTLSOptions 字段）。
  /// 其余已建模的类型读入时丢掉 tls，它不进最终配置，不用检查。
  static const _typesWithTls = {
    'anytls',
    'http',
    'hysteria',
    'hysteria2',
    'naive',
    'shadowtls',
    'trojan',
    'tuic',
    'vless',
    'vmess',
  };

  static const _vmessSecurities = {
    '',
    'auto',
    'none',
    'zero',
    'aes-128-cfb',
    'aes-128-gcm',
    'chacha20-poly1305',
  };
  static const _vlessFlows = {'', 'xtls-rprx-vision'};
  static const _tuicCongestionControls = {'', 'cubic', 'new_reno', 'bbr'};
  static const _utlsFingerprints = {
    '',
    'chrome',
    'chrome_psk',
    'chrome_psk_shuffle',
    'chrome_padding_psk_shuffle',
    'chrome_pq',
    'chrome_pq_psk',
    'firefox',
    'edge',
    'safari',
    '360',
    'qq',
    'ios',
    'android',
    'random',
    'randomized',
  };

  /// 带填充的标准 base64（与 Go 的 base64.StdEncoding 一致）。
  static final _stdBase64 = RegExp(
    r'^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$',
  );

  /// 解码后正好 32 字节的 RawURL base64（43 个字符，不带填充）。
  static final _rawUrlBase64Key = RegExp(r'^[A-Za-z0-9_-]{43}$');

  /// 不超过 8 字节的十六进制：偶数长度、最多 16 个字符。超过 16 个字符时
  /// sing-box 1.14.9 解码时越界、进程直接崩溃（common/tls/reality_client.go）。
  static final _shortId = RegExp(r'^(?:[0-9A-Fa-f]{2}){0,8}$');

  /// 内核认的 UUID 写法（gofrs/uuid 的 FromString）：标准格式或 32 位十六进制，
  /// 可带花括号或 urn:uuid: 前缀（前缀区分大小写，十六进制不区分）。
  static final _uuid = RegExp(
    r'^(?:urn:uuid:)?(?:[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}|[0-9a-fA-F]{32})$'
    r'|^\{(?:[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}|[0-9a-fA-F]{32})\}$',
  );

  /// 内核会拒收 [outbound] 时返回原因，否则返回 null。
  static String? rejectReason(Map<String, dynamic> outbound) {
    final reason = switch (outbound['type']) {
      'shadowsocks' => _checkShadowsocks(outbound),
      'vless' => _checkIn('flow', outbound['flow'], _vlessFlows),
      'vmess' => _checkIn('security', outbound['security'], _vmessSecurities),
      'tuic' => _checkTuic(outbound),
      _ => null,
    };
    if (reason != null) return reason;
    // 未建模的类型由 UnknownOutbound 原样透传 tls，照样检查
    final type = outbound['type'];
    if (kOutboundTypeNames.contains(type) && !_typesWithTls.contains(type)) return null;
    return _checkTls(outbound['tls']);
  }

  static String? _checkIn(String field, Object? value, Set<String> allowed) =>
      value == null || (value is String && allowed.contains(value))
      ? null
      : 'unsupported $field: $value';

  static String? _checkShadowsocks(Map<String, dynamic> outbound) {
    final method = outbound['method'];
    final password = outbound['password'];
    final keyLength = _shadowsocks2022KeyLength[method];
    if (keyLength == null) {
      if (!_shadowsocksMethods.contains(method)) return 'unknown method: $method';
      if (method != 'none' && (password is! String || password.isEmpty)) return 'missing password';
      return null;
    }
    if (password is! String || password.isEmpty) return 'missing password';
    final keys = password.split(':');
    if (keys.length > 1 && method == '2022-blake3-chacha20-poly1305') {
      return 'Shadowsocks 2022 EIH support only available in AES ciphers';
    }
    for (final rawKey in keys) {
      // 内核用 Go 的 base64.StdEncoding 解码，会忽略 \r 与 \n
      final key = rawKey.replaceAll(RegExp(r'[\r\n]'), '');
      if (!_stdBase64.hasMatch(key)) return 'decode key: illegal base64 data';
      // 按字符数与填充数算解码长度，不实际解码：填充前的未使用位不为零时 Dart 的
      // base64 解码器会抛 FormatException
      final padding = key.length - key.replaceAll('=', '').length;
      final length = key.length ~/ 4 * 3 - padding;
      if (length != keyLength) return 'bad key length, required $keyLength, got $length';
    }
    return null;
  }

  static String? _checkTuic(Map<String, dynamic> outbound) {
    final uuid = outbound['uuid'];
    if (uuid is! String || !_uuid.hasMatch(uuid)) return 'invalid uuid: $uuid';
    return _checkIn(
      'congestion control algorithm',
      outbound['congestion_control'],
      _tuicCongestionControls,
    );
  }

  static String? _checkTls(Object? tls) {
    if (tls is! Map || tls['enabled'] != true) return null;
    final utls = tls['utls'];
    final utlsEnabled = utls is Map && utls['enabled'] == true;
    if (utlsEnabled) {
      final fingerprint = utls['fingerprint'];
      if (fingerprint != null &&
          !(fingerprint is String && _utlsFingerprints.contains(fingerprint))) {
        return 'unknown uTLS fingerprint: $fingerprint';
      }
    }
    final reality = tls['reality'];
    if (reality is! Map || reality['enabled'] != true) return null;
    if (!utlsEnabled) return 'uTLS is required by reality client';
    final publicKey = reality['public_key'];
    // 内核用 Go 的 base64.RawURLEncoding 解码，会忽略 \r 与 \n
    if (publicKey is! String ||
        !_rawUrlBase64Key.hasMatch(publicKey.replaceAll(RegExp(r'[\r\n]'), ''))) {
      return 'invalid public_key';
    }
    final shortId = reality['short_id'] ?? '';
    if (shortId is! String || !_shortId.hasMatch(shortId)) return 'invalid short_id: $shortId';
    return null;
  }
}
