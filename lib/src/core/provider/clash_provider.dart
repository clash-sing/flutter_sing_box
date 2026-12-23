import 'dart:io';

import 'package:flutter_sing_box/src/data/models/clash/clash_dns.dart';
import 'package:material_ui/material_ui.dart';
// 旧拍平模型已删除，gen 生成模型经包级 barrel 导出，直接引入即可
import 'package:flutter_sing_box/flutter_sing_box.dart';
import 'package:yaml/yaml.dart';

import 'node_tags.dart';

/// Converts a Clash-format subscription into a list of [Outbound]s.
class ClashProvider {
  /// 把订阅读成 Clash 配置。写了 `include-all` 或 `include-all-proxies` 的分组在 `proxies` 里
  /// 补上订阅的节点：和 mihomo 一样按名字排序，`filter` 筛补上的节点，`exclude-filter` 筛全部
  /// 成员。proxy-providers 里的节点要另外下载，不在内。
  static Map<String, dynamic> _read(YamlMap yamlMap) {
    final clash = yamlMap.toMap();
    final groups = clash['proxy-groups'], proxies = clash['proxies'];
    if (groups is! List || proxies is! List) return clash;
    final nodes = [
      for (final proxy in proxies)
        if (proxy case {'name': final String name}) name,
    ]..sort();
    for (final group in groups) {
      if (group is! Map) continue;
      if (group['include-all'] != true && group['include-all-proxies'] != true) continue;
      final written = group['proxies'];
      final filter = _nameFilter(group['filter']), exclude = _nameFilter(group['exclude-filter']);
      group['proxies'] = {
        if (written is List) ...written,
        ...filter == null ? nodes : nodes.where(filter),
      }.where((name) => !(exclude?.call('$name') ?? false)).toList();
    }
    return clash;
  }

  /// 分组的 `filter`、`exclude-filter`：反引号分隔的正则，匹配任意一个就算；没写时返回 null。
  /// Dart 的正则没有 `(?i)`，有它时整条不分大小写。读不懂的正则什么都不匹配。
  static bool Function(String name)? _nameFilter(Object? value) {
    if (value is! String || value.isEmpty) return null;
    final patterns = <RegExp>[];
    for (final text in value.split('`')) {
      try {
        patterns.add(RegExp(text.replaceAll('(?i)', ''), caseSensitive: !text.contains('(?i)')));
      } on FormatException catch (e) {
        debugPrint('分组的筛选条件跳过：$e');
      }
    }
    return (name) => patterns.any((pattern) => pattern.hasMatch(name));
  }

  /// Builds a list of [Outbound]s from the Clash-format [yamlMap].
  static (List<Outbound>, DNS?) provide(YamlMap yamlMap) {
    final Map<String, dynamic> clashMap = _read(yamlMap);
    final clash = Clash.fromJson(clashMap);
    DNS? dns;
    if (clash.dns?.nameserverPolicy != null) {
      dns = DNS()
        ..servers = []
        ..rules = [];
      _fixDns(clash.dns!, dns);
      // 策略全部被跳过时不生成 DNS 段
      if (dns.servers!.isEmpty) dns = null;
    }

    final List<Outbound> outbounds = [];
    for (var element in clash.proxies) {
      try {
        final outbound = element.toOutbound();
        if (outbound != null) {
          if (dns?.rules case final dnsRules?) {
            // 代理出站均混入 DialerFields；server/domain_resolver 未收敛到
            // 判别基类，server 用同源的 element.server（各分支构造时均透传），
            // domain_resolver 经 DialerFields 模式收窄后写入
            if (outbound case final DialerFields dialer) {
              for (var rule in dnsRules.where((rule) => rule.action == 'evaluate')) {
                if (rule.domainSuffix case final List suffixes when suffixes.isNotEmpty) {
                  for (var domain in suffixes) {
                    // 按域名后缀匹配：等于该域名或是它的子域，不按子串匹配；
                    // 节点地址末尾表示根域的点不参与比较
                    final server = _withoutRootDot(element.server);
                    if (server != null && (server == domain || server.endsWith('.$domain'))) {
                      dialer.domainResolver = rule.server;
                      break;
                    }
                  }
                }
                if (dialer.domainResolver != null) break;
              }
            }
          }
          outbounds.add(outbound);
        } else {
          debugPrint('${element.name} is not support');
        }
      } catch (e) {
        debugPrint('Failed to convert ${element.name} to outbound: $e');
      }
    }
    _uniquifyTags(clash.proxyGroups, outbounds);
    for (var element in clash.proxyGroups.reversed) {
      // 没有成员的组不转换：内核拒收（missing tags）
      final outbound = element.proxies.isEmpty ? null : element.toOutbound();
      if (outbound != null) {
        outbounds.insert(0, outbound);
      } else {
        debugPrint('跳过分组 ${element.name}：没有成员，或类型 ${element.type} 不支持');
      }
    }
    return (outbounds, dns);
  }

  /// 节点 tag 去重：节点重名、或与回退路径补入的 `direct` 出站撞名时改名
  /// （见 [NodeTags.uniquify]），分组里引用原名的地方同步改写到改名后的节点。
  /// 新名字避开 `direct`、分组名和分组里引用过的名字。节点和分组同名时名字
  /// 指谁有歧义，这里不处理。
  static void _uniquifyTags(List<ClashGroup> groups, List<Outbound> nodes) {
    final renamed = NodeTags.uniquify(
      nodes,
      reserved: {OutboundType.direct},
      avoid: {
        for (final group in groups) ...[group.name, ...group.proxies],
      },
    );
    if (renamed.isEmpty) return;
    for (final group in groups) {
      group.proxies = NodeTags.expand(group.proxies, renamed);
    }
  }

  static void _fixDns(ClashDns clashDns, DNS? dns) {
    Map<DNSServer, List<String>> dnsServerToDomain = {};
    int i = 0;
    for (var entry in clashDns.nameserverPolicy!.entries) {
      ++i;
      // 认不出的键或服务器只跳过这一条策略：这些域名改走默认的 DNS，
      // 不让一条策略写出内核拒收的配置、整份订阅起不来
      final domains = _policyDomains(entry.key);
      // 值是列表时用第一个能转换的服务器
      final dnsServer = entry.value
          .map(_policyUri)
          .map((uri) => uri == null ? null : _policyDnsServer(uri, i))
          .nonNulls
          .firstOrNull;
      if (domains.isEmpty || dnsServer == null) {
        debugPrint('nameserver-policy 跳过：${entry.key}');
        continue;
      }
      if (dnsServerToDomain.containsKey(dnsServer)) {
        dnsServerToDomain[dnsServer]!.addAll(domains);
      } else {
        dnsServerToDomain[dnsServer] = domains;
      }
    }
    for (var entry in dnsServerToDomain.entries) {
      final dnsRuleEvaluate = DNSRule()
        ..action = 'evaluate'
        ..tag = '${entry.key.tag}_rule'
        ..server = entry.key.tag
        ..timeout = '3s'
        ..queryType = ['A', 'AAAA'];
      for (var domain in entry.value) {
        _setDomain(dnsRuleEvaluate, domain);
      }
      final dnsRuleRespond = DNSRule()
        ..action = 'respond'
        ..matchResponse = dnsRuleEvaluate.tag
        ..ipAcceptAny = true
        ..responseRcode = 'NOERROR'
        ..race = true;
      final dnsRuleRoute = DNSRule()
        ..action = 'route'
        ..server = entry.key.tag;
      for (var domain in entry.value) {
        _setDomain(dnsRuleRoute, domain);
      }
      dns?.servers?.add(entry.key);
      dns?.rules?.addAll([dnsRuleEvaluate, dnsRuleRespond, dnsRuleRoute]);
    }
  }

  /// 去掉域名末尾表示根域的点（`example.com.` → `example.com`）。点前面不是
  /// 域名标签（`..`、`+..` 这类写法）时不动，避免去掉前缀后变成空的域名。
  static String? _withoutRootDot(String? domain) =>
      domain != null &&
          domain.length > 1 &&
          domain.endsWith('.') &&
          !'.+*'.contains(domain[domain.length - 2])
      ? domain.substring(0, domain.length - 1)
      : domain;

  /// nameserver-policy 的键拆成域名：以 `^` 开头的正则键整条保留；带前缀的
  /// 键（`geosite:`、`rule-set:` 等）要靠分类数据匹配，这里没有可转换的数据，
  /// 整条跳过，拆开的话前缀后的部分会被当成域名关键字；其余键按逗号拆成
  /// 多个域名，末尾表示根域的点去掉（内核按不带点的域名匹配）。
  static List<String> _policyDomains(String key) {
    final text = key.trim();
    if (text.startsWith('^')) return [text];
    if (text.contains(':')) return [];
    return text
        .split(',')
        .map((part) => _withoutRootDot(part.trim())!)
        // 只有点或通配前缀的段（`.`、`+.`、`..`）没有域名，跳过：去掉前缀后是
        // 空串，内核拒收空的 domain_suffix
        .where((part) => RegExp(r'[^.+*]').hasMatch(part))
        .toList();
  }

  /// nameserver-policy 的服务器地址。没有协议前缀时当 UDP 服务器，只认 IP
  /// （可带端口）；`system` 等其他写法、带前缀但没有主机的
  /// 写法返回 null。
  static Uri? _policyUri(String value) {
    final text = value.trim();
    if (text.contains('://')) {
      final uri = Uri.tryParse(text);
      return uri != null && uri.host.isNotEmpty ? uri : null;
    }
    if (InternetAddress.tryParse(text) != null) return Uri(scheme: 'udp', host: text);
    final uri = Uri.tryParse('udp://$text');
    return uri != null && InternetAddress.tryParse(uri.host) != null ? uri : null;
  }

  /// 由 nameserver-policy 项构造 DNS 服务器：按 URI scheme 分发到判别子类；
  /// 这里没有对应转换的 scheme（dhcp://、rcode:// 等）返回 null，由调用方
  /// 跳过这条策略。没写端口时不写 server_port，用内核按类型的默认端口。
  static DNSServer? _policyDnsServer(Uri uri, int i) {
    final port = uri.hasPort ? uri.port : null;
    final tag = 'policy_dns_$i';
    final tls = OutboundTLSOptions()
      ..enabled = true
      ..insecure = true;
    switch (uri.scheme) {
      case 'https':
        return HttpsDNSServer(tag: tag)
          ..server = uri.host
          ..serverPort = port
          ..path = uri.path
          ..domainResolver = 'alidoh'
          ..tls = tls;
      case 'h3':
        return H3DNSServer(tag: tag)
          ..server = uri.host
          ..serverPort = port
          ..path = uri.path
          ..domainResolver = 'alidoh'
          ..tls = tls;
      case 'quic':
        return QuicDNSServer(tag: tag)
          ..server = uri.host
          ..serverPort = port
          ..domainResolver = 'alidoh'
          ..tls = tls;
      case 'tls':
        return TlsDNSServer(tag: tag)
          ..server = uri.host
          ..serverPort = port
          ..domainResolver = 'alidoh'
          ..tls = tls;
      case 'tcp':
        return TcpDNSServer(tag: tag)
          ..server = uri.host
          ..serverPort = port
          ..domainResolver = 'alidoh';
      case 'udp':
        return UdpDNSServer(tag: tag)
          ..server = uri.host
          ..serverPort = port
          ..domainResolver = 'alidoh';
      default:
        return null;
    }
  }

  static void _setDomain(DNSRule dnsRule, String domain) {
    if (domain.startsWith('+.')) {
      dnsRule.domainSuffix = [..._strList(dnsRule.domainSuffix), domain.replaceFirst('+.', '')];
      return;
    }
    if (domain.startsWith('*.')) {
      dnsRule.domainSuffix = [..._strList(dnsRule.domainSuffix), domain.replaceFirst('*.', '')];
      return;
    }
    if (domain.startsWith('.')) {
      dnsRule.domainSuffix = [..._strList(dnsRule.domainSuffix), domain.replaceFirst('.', '')];
      return;
    }
    if (domain.startsWith('^')) {
      dnsRule.domainRegex = [..._strList(dnsRule.domainRegex), domain];
      return;
    }
    final domainRegex = RegExp(r'^(?:[a-zA-Z0-9-]+\.)+[a-zA-Z]{2,}$');
    if (domainRegex.hasMatch(domain)) {
      dnsRule.domain = [..._strList(dnsRule.domain), domain];
      return;
    } else {
      dnsRule.domainKeyword = [..._strList(dnsRule.domainKeyword), domain];
      return;
    }
  }

  /// 生成模型的域名匹配字段为拍平 Object?（可空并集），按 `List<String>` 视图读取。
  static List<String> _strList(Object? value) =>
      value is List ? value.whereType<String>().toList() : [];
}

/// 端口跳跃语法转 sing-box server_ports 列表。
///
/// 输入语法（mihomo 的 `ports` 字段与 hysteria2/hysteria 分享链接的
/// `mport` 参数一致）：`-` 表范围、`/` 或 `,` 分隔多段、纯数字表单端口，
/// 如 `114-514/810-1919,65530`。
/// sing-box 的 server_ports 每个元素必须是 `start:end`：多段须拆成
/// 多个数组元素（内核不认 `,`/`/`），纯数字单端口会被内核拒绝
/// （"bad port range"），须展开为 `port:port`。
List<String>? toSingBoxServerPorts(String? ports) {
  if (ports == null || ports.isEmpty) return null;
  final segments = ports.split(RegExp('[/,]')).map((e) => e.trim()).where((e) => e.isNotEmpty);
  final result = [
    for (final segment in segments)
      segment.contains('-') ? segment.replaceAll('-', ':') : '$segment:$segment',
  ];
  return result.isEmpty ? null : result;
}

/// header 值归一为 `List<String>`：mihomo YAML 常见标量写法 → 单元素列表。
List<String> _headerValues(Object? value) => switch (value) {
  List l => l.whereType<String>().where((s) => s.isNotEmpty).toList(),
  String s when s.isNotEmpty => [s],
  _ => const [],
};

/// 构造 sing-box [HTTPHeader]（值为 `List<String>` 的规范形态）；
/// excludeHost 时剔除 Host（http transport 的 Host 走独立 host 字段）。
HTTPHeader? _toSingBoxHeaders(Map<String, Object?>? headers, {bool excludeHost = false}) {
  final map = <String, Object?>{};
  headers?.forEach((key, value) {
    if (excludeHost && key.toLowerCase() == 'host') return;
    final values = _headerValues(value);
    if (values.isNotEmpty) map[key] = values;
  });
  return map.isEmpty ? null : HTTPHeader(map);
}

/// http transport 的 host：取 headers 的 Host（大小写不敏感）归一列表。
List<String>? _httpHost(Map<String, Object?>? headers) {
  Object? host;
  headers?.forEach((key, value) {
    if (host == null && key.toLowerCase() == 'host') host = value;
  });
  final values = _headerValues(host);
  return values.isEmpty ? null : values;
}

/// 多路径列表取首个非空（mihomo 每连接随机轮换，转换取确定值）。
String? _firstNonEmpty(List<String>? list) {
  for (final s in list ?? const <String>[]) {
    if (s.isNotEmpty) return s;
  }
  return null;
}

/// 拆出 ws path 内嵌的 `?ed=<n>` early-data 参数（v2ray 生态惯例，机场订阅常见；
/// mihomo 会拆而 sing-box 原样使用，须在转换层拆出）。
/// 返回 (干净 path, max_early_data)；无 ed 参数时 path 原样、值为 null。
(String?, int?) _splitEarlyData(String? path) {
  if (path == null) return (null, null);
  final qIndex = path.indexOf('?');
  if (qIndex < 0) return (path, null);
  final params = Uri.splitQueryString(path.substring(qIndex + 1));
  final ed = params.remove('ed');
  // 无 ed 参数：path 原样保留，避免重建 query 引入编码差异
  if (ed == null) return (path, null);
  final base = path.substring(0, qIndex);
  final rest = params.entries.map((e) => '${e.key}=${e.value}').join('&');
  return (rest.isEmpty ? base : '$base?$rest', int.tryParse(ed));
}

/// Extensions for converting a [ClashProxy] into an [Outbound].
extension ClashProxyExt on ClashProxy {
  /// Converts this Clash proxy into a sing-box [Outbound], or `null`
  /// if the proxy type is unsupported.
  Outbound? toOutbound() {
    // mKCP/mekya/xhttp 等 V2Ray 私有传输 sing-box 无对应：透传非法 type
    // 会让内核拒绝整份配置，此类节点整体跳过（走 not support 日志）
    if (const ['mkcp', 'kcp', 'mekya', 'xhttp'].contains(network)) {
      return null;
    }
    // SNI：vmess/vless 在 Clash YAML 中为 servername，其余协议为 sni（mihomo TLS 字段定义）；
    // 二者互为兼容别名，缺省回退 server（对齐 mihomo 行为；server 为 IP 时内核不发送 SNI）
    final String sni = this.sni ?? servername ?? server ?? '';
    // 生成子类构造仅收 tag，其余字段语义对应旧拍平构造参数，构造后级联赋值
    Outbound? outbound;
    switch (type) {
      case ClashProxyType.hysteria2:
        outbound = Hysteria2Outbound(tag: name)
          ..server = server
          ..serverPort = port
          ..serverPorts = toSingBoxServerPorts(ports)
          ..password = password
          ..bbrProfile = bbrProfile
          ..upMbps = up
          ..downMbps = down
          ..tls = _toSingBoxTls(
            alpn: alpn ?? ['h3'],
            enabled: true,
            insecure: skipCertVerify,
            disableSni: sni.isEmpty,
            serverName: sni,
            utls: _toSingBoxUtls,
          )
          // obfs 为 schema oneOf 结构，生成物拍平为 Object?，以 map 表达
          ..obfs = obfs?.isNotEmpty == true
              ? {
                  'type': obfs!,
                  'password': ?obfsPassword,
                  'min_packet_size': ?obfsMinPacketSize,
                  'max_packet_size': ?obfsMaxPacketSize,
                }
              : null
          ..realm = realmOpts?.enable == true
              ? (Hysteria2Realm()
                  ..serverUrl = realmOpts!.serverUrl
                  ..token = realmOpts!.token
                  ..realmId = realmOpts!.realmId
                  ..stunServers = realmOpts!.stunServers)
              : null;
      case ClashProxyType.hysteria:
        outbound = HysteriaOutbound(tag: name)
          ..server = server
          ..serverPort = port
          ..serverPorts = toSingBoxServerPorts(ports)
          ..authStr = authStr
          ..upMbps = up
          ..downMbps = down
          // 旧模型的 disable_mtu_discovery 已从现版 schema 移除，不再输出
          ..obfs = obfs
          ..tls = _toSingBoxTls(
            alpn: alpn ?? ['hysteria'],
            enabled: true,
            insecure: skipCertVerify,
            disableSni: sni.isEmpty,
            serverName: sni,
            utls: _toSingBoxUtls,
          );
      case ClashProxyType.anytls:
        outbound = AnytlsOutbound(tag: name)
          ..server = server
          ..serverPort = port
          ..password = password
          ..idleSessionCheckInterval = idleSessionCheckInterval != null
              ? '${idleSessionCheckInterval}s'
              : null
          ..idleSessionTimeout = idleSessionTimeout != null ? '${idleSessionTimeout}s' : null
          ..minIdleSession = minIdleSession
          ..clientMetadata = clientMetadata
          ..tls = _toSingBoxTls(
            alpn: alpn,
            enabled: true,
            insecure: skipCertVerify,
            disableSni: sni.isEmpty,
            serverName: sni,
            utls: _toSingBoxUtls,
          );
      case ClashProxyType.trojan:
        outbound = TrojanOutbound(tag: name)
          ..network = _toSingBoxNetwork
          ..server = server
          ..serverPort = port
          ..password = password
          ..tls = _toSingBoxTls(
            alpn: alpn,
            enabled: true,
            insecure: skipCertVerify,
            disableSni: sni.isEmpty,
            serverName: sni,
            utls: _toSingBoxUtls,
          )
          ..transport = _toSingBoxTransport;
      case ClashProxyType.tuic:
        outbound = TuicOutbound(tag: name)
          ..server = server
          ..serverPort = port
          ..uuid = uuid
          ..password = password
          // 旧模型对 tuic 输出的 bbr_profile 不在现版 schema 中，不再输出
          ..zeroRttHandshake = reduceRtt
          ..congestionControl = congestionController
          ..udpRelayMode = udpRelayMode
          ..heartbeat = heartbeatInterval != null ? '${(heartbeatInterval! / 1000)}s' : null
          ..tls = _toSingBoxTls(
            alpn: alpn ?? ['h3'],
            enabled: true,
            insecure: skipCertVerify,
            // tuic 支持显式 disable-sni 字段，未写时默认 false（与其他分支的显式布尔一致）
            disableSni: disableSni ?? false,
            serverName: sni,
          );
      case ClashProxyType.vmess:
        outbound = VmessOutbound(tag: name)
          ..network = _toSingBoxNetwork
          ..server = server
          ..serverPort = port
          ..uuid = uuid
          ..security = cipher
          ..alterId = alterId
          ..globalPadding = globalPadding
          ..authenticatedLength = authenticatedLength
          ..packetEncoding = packetEncoding
          ..tls = _toSingBoxTls(
            alpn: alpn,
            // h2 依赖 TLS：映射 http transport 后由 ALPN 协商 h2
            enabled: (tls ?? false) || _h2RequiresTls,
            insecure: skipCertVerify,
            disableSni: sni.isEmpty,
            serverName: sni,
            utls: _toSingBoxUtls,
          )
          ..transport = _toSingBoxTransport;
      case ClashProxyType.vless:
        outbound = VlessOutbound(tag: name)
          ..network = _toSingBoxNetwork
          ..server = server
          ..serverPort = port
          ..uuid = uuid
          ..flow = flow
          ..packetEncoding = packetEncoding
          ..tls = _toSingBoxTls(
            alpn: alpn,
            // reality 隐含 TLS：YAML 未写 tls: true 时也要启用；h2 同理依赖 TLS
            enabled: (tls ?? false) || realityOpts != null || _h2RequiresTls,
            insecure: skipCertVerify,
            disableSni: sni.isEmpty,
            serverName: sni,
            reality: realityOpts?.publicKey != null
                ? (OutboundRealityOptions()
                    ..enabled = true
                    ..publicKey = realityOpts!.publicKey
                    ..shortId = realityOpts?.shortId)
                : null,
            utls: _toSingBoxUtls,
          )
          ..transport = _toSingBoxTransport;
      case ClashProxyType.shadowsocks:
        outbound = ShadowsocksOutbound(tag: name)
          ..network = _toSingBoxNetwork
          ..server = server
          ..serverPort = port
          ..password = password
          ..method = cipher
          ..plugin = _toSingBoxPlugin
          ..pluginOpts = _toSingBoxPluginOpts
          // 旧 UdpOverTcp 对象的等价 map 形态（生成物拍平为 Object?）
          ..udpOverTcp = udpOverTcp != null
              ? {'enabled': udpOverTcp, 'version': udpOverTcpVersion ?? 1}
              : null;
      case ClashProxyType.snell:
        // 版本交集：sing-box outbound 仅 v4/v6（schema oneOf），mihomo 支持
        // v1-v5。v5 降级按 v4 映射（mihomo 同款：v5 服务端兼容 v4 客户端，
        // 降级先于 reuse/udp 判定）；缺省 mihomo 按 v1 老协议跑（
        // DefaultSnellVersion=Version1）、v1-v3 与 v6（需 userkey/mode，
        // mihomo 侧无来源）均无对应分支，强行映射握手必失败，跳过
        final snellVersion = int.tryParse(version?.toString() ?? '');
        if (snellVersion != 4 && snellVersion != 5) return null;
        outbound = SnellOutbound(tag: name, version: 4)
          ..server = server
          ..serverPort = port
          ..psk = psk
          ..reuse = reuse
          // mihomo snell 仅 v3/4/5 支持 udp，默认 false → network 仅 tcp；
          // Clash 侧 ports 端口跳跃无对应（snell schema 分支无 server_ports，
          // 写出会被内核拒绝），不映射
          ..network = _toSingBoxNetwork
          ..obfsMode = obfsOpts?.mode
          ..obfsHost = obfsOpts?.host;
      case ClashProxyType.socks5:
        // mihomo socks5 支持 tls: true，但 sing-box socks outbound 无 TLS 能力
        // （dial fields 不含 tls），无法等价表达：跳过节点，避免产出必然连不上的出站
        if (tls == true) return null;
        outbound = SocksOutbound(tag: name)
          ..server = server
          ..serverPort = port
          ..username = username
          ..password = password
          // version 不写：sing-box 默认 '5'，Clash 类型恒为 socks5
          ..network = _toSingBoxNetwork;
      case ClashProxyType.http:
        // sing-box http outbound 支持 TLS（HTTPS 代理）与纯 HTTP 两种形态，
        // 按 mihomo 的 tls 开关如实映射；mihomo http 无 client-fingerprint，不配 utls
        outbound = HttpOutbound(tag: name)
          ..server = server
          ..serverPort = port
          ..username = username
          ..password = password
          ..tls = _toSingBoxTls(
            alpn: alpn,
            enabled: tls ?? false,
            insecure: skipCertVerify,
            disableSni: sni.isEmpty,
            serverName: sni,
          );
      default:
        break;
    }
    return outbound;
  }

  /// 出站 TLS 配置（字段与旧拍平 Tls 构造一一对应）。
  OutboundTLSOptions _toSingBoxTls({
    Object? alpn,
    required bool? enabled,
    bool? insecure,
    bool? disableSni,
    String? serverName,
    OutboundUTLSOptions? utls,
    OutboundRealityOptions? reality,
  }) => OutboundTLSOptions()
    ..alpn = alpn
    ..enabled = enabled
    ..insecure = insecure
    ..disableSni = disableSni
    ..serverName = serverName
    ..utls = utls
    ..reality = reality;

  /// uTLS 指纹（client-fingerprint 非空时启用）。mihomo 把 none 当作不用 uTLS
  /// （component/tls/utls.go 的 GetFingerprint），sing-box 不认这个指纹名。
  OutboundUTLSOptions? get _toSingBoxUtls =>
      clientFingerprint?.isNotEmpty == true && clientFingerprint != 'none'
      ? (OutboundUTLSOptions()
          ..enabled = true
          ..fingerprint = clientFingerprint!)
      : null;

  Object? get _toSingBoxNetwork => udp == true ? ['tcp', 'udp'] : 'tcp';

  /// h2 传输依赖 TLS（sing-box 以 http transport + TLS 表达 h2，ALPN 缺省自动协商）
  bool get _h2RequiresTls => network == 'h2';

  /// network → V2Ray 传输层映射（值域与转换依据 mihomo 文档 + sing-box 源码）：
  /// - tcp / 省略 / 未知值：mihomo 语义一律按裸 TCP，transport 不写
  /// - ws：ws-opts.v2ray-http-upgrade: true 时为 httpupgrade 独立类型；
  ///   path 内嵌 `?ed=` 与显式 max-early-data 是同配置两形态，归一为后者
  ///   并缺省补 Sec-WebSocket-Protocol 头（mihomo 同款默认）
  /// - h2：sing-box 无独立类型，映射 http transport + 强制 TLS
  /// - mkcp/kcp/mekya/xhttp：无对应传输，节点已在 toOutbound 整体跳过
  V2RayTransport? get _toSingBoxTransport {
    switch (network) {
      case 'ws':
        final ws = wsOpts;
        if (ws?.v2rayHttpUpgrade == true) {
          return V2RayTransport(type: OutboundTransportType.httpupgrade)
            // httpupgrade 不支持 early data：仅从 path 剥离 ed 参数
            ..path = _splitEarlyData(ws?.path).$1
            ..host = _firstNonEmpty(_headerValues(ws?.headers?['Host']));
        }
        final (path, ed) = _splitEarlyData(ws?.path);
        // path 内嵌 ed 优先于显式 max-early-data（同配置两形态归一）
        final maxEarlyData = ed ?? ws?.maxEarlyData;
        return V2RayTransport(type: OutboundTransportType.ws)
          ..path = path
          ..headers = _toSingBoxHeaders(ws?.headers)
          ..maxEarlyData = maxEarlyData
          ..earlyDataHeaderName = maxEarlyData != null && maxEarlyData > 0
              ? (ws?.earlyDataHeaderName ?? 'Sec-WebSocket-Protocol')
              : null;
      case 'grpc':
        return V2RayTransport(type: OutboundTransportType.grpc)
          ..serviceName = grpcOpts?.grpcServiceName;
      case 'h2':
        final h2 = h2Opts;
        return V2RayTransport(type: OutboundTransportType.http)
          ..host = h2?.host?.isNotEmpty == true ? h2!.host : null
          ..path = h2?.path;
      case 'http':
        final http = httpOpts;
        return V2RayTransport(type: OutboundTransportType.http)
          ..method = http?.method
          ..path = _firstNonEmpty(http?.path)
          ..host = _httpHost(http?.headers)
          ..headers = _toSingBoxHeaders(http?.headers, excludeHost: true);
      default:
        return null;
    }
  }

  String? get _toSingBoxPlugin {
    if (plugin == 'obfs') {
      return 'obfs-local';
    } else if (plugin == 'v2ray-plugin') {
      return plugin;
    }
    return null;
  }

  String? get _toSingBoxPluginOpts {
    if (pluginOpts == null) return null;
    if (plugin == 'obfs') {
      return 'obfs=http;obfs-host=${pluginOpts!.host ?? ''}';
    } else if (plugin == 'v2ray-plugin') {
      return 'obfs=websocket;obfs-host=${pluginOpts!.host ?? ''}';
    }
    return null;
  }
}

/// Extensions for converting a [ClashGroup] into an [Outbound].
extension ClashGroupExt on ClashGroup {
  /// Clash 的 interval 单位是秒；整分钟写成分钟，否则按秒写（不足一分钟时
  /// 按分钟取整会变成 0）。
  String _singBoxInterval() {
    final seconds = interval;
    if (seconds == null || seconds <= 0) return '3m';
    return seconds % 60 == 0 ? '${seconds ~/ 60}m' : '${seconds}s';
  }

  /// Converts this Clash group into a sing-box [Outbound], or `null`
  /// if the group type is unsupported.
  Outbound? toOutbound() {
    Outbound? outbound;
    switch (type) {
      case ClashGroupType.select:
        outbound = SelectorOutbound(tag: name)..outbounds = proxies;
      case ClashGroupType.urlTest:
        outbound = UrltestOutbound(tag: name)
          ..outbounds = proxies
          ..url = url
          ..interval = _singBoxInterval()
          // 内核要求 interval 不大于 idle_timeout（默认 30m），超过时一起调大
          ..idleTimeout = (interval ?? 0) > 1800 ? _singBoxInterval() : null
          // 不写 interrupt_exist_connections（sing-box 默认 false）：换节点时不断开
          // 已有连接，断开会让下载、通话、长连接在每次自动换节点时中断
          ..tolerance = tolerance ?? 50;
      default:
        break;
    }
    return outbound;
  }
}
