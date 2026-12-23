import 'dart:convert';

// 旧拍平模型（Outbound 等重名导出）已不再使用，hide 后从 gen 导入判别子类
import 'package:flutter_sing_box/flutter_sing_box.dart' hide Inbound, Outbound, RuleSet, SingBox;
import 'package:flutter_sing_box/src/data/models/singbox/gen/index.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // 将若干分享链接行编码为 base64 订阅体
  String encodeSub(List<String> lines) => base64.encode(utf8.encode(lines.join('\n')));

  group('Base64Provider.provide - vless', () {
    test('Vision + Reality：解析 uuid/flow/reality/utls', () {
      const link =
          'vless://b831381d-6324-4d53-ad4f-8cda48b30811@example.com:443'
          '?encryption=none&security=reality&sni=www.microsoft.com&fp=chrome'
          '&pbk=xR8mHkP6QqN&sid=a1b2c3&type=tcp&flow=xtls-rprx-vision#%E8%8A%82%E7%82%B9';
      final outbounds = Base64Provider.provide(encodeSub([link]));
      expect(outbounds, hasLength(1));
      final o = outbounds.first as VlessOutbound;
      expect(o.type, OutboundType.vless);
      expect(o.uuid, 'b831381d-6324-4d53-ad4f-8cda48b30811');
      expect(o.flow, 'xtls-rprx-vision');
      expect(o.server, 'example.com');
      expect(o.serverPort, 443);
      expect(o.tag, '节点');
      expect(o.tls?.enabled, isTrue);
      expect(o.tls?.reality?.enabled, isTrue);
      expect(o.tls?.reality?.publicKey, 'xR8mHkP6QqN');
      expect(o.tls?.reality?.shortId, 'a1b2c3');
      expect(o.tls?.utls?.fingerprint, 'chrome');
      expect(o.tls?.serverName, 'www.microsoft.com');
      expect(o.transport, isNull);
    });

    test('ws + TLS：path/Host header/alpn 拆分', () {
      const link =
          'vless://uuid-1@a.com:443?encryption=none&security=tls'
          '&sni=a.com&type=ws&host=cdn.a.com&path=%2Fws&alpn=h2,http/1.1#ws';
      final o = Base64Provider.provide(encodeSub([link])).first as VlessOutbound;
      expect(o.tls?.alpn, ['h2', 'http/1.1']);
      expect(o.tls?.enabled, isTrue);
      expect(o.transport?.type, OutboundTransportType.ws);
      expect(o.transport?.path, '/ws');
      expect(o.transport?.headers?.toJson()['Host'], 'cdn.a.com');
    });

    test('grpc：serviceName 优先于 path 兼容', () {
      const link = 'vless://uuid-2@b.com:443?security=tls&type=grpc&serviceName=GunSrv#grpc';
      final o = Base64Provider.provide(encodeSub([link])).first as VlessOutbound;
      expect(o.transport?.type, OutboundTransportType.grpc);
      expect(o.transport?.serviceName, 'GunSrv');
    });

    test('grpc：仅有 path 时作为 serviceName 兜底', () {
      const link = 'vless://uuid-2b@b.com:443?security=tls&type=grpc&path=GunSrv2#grpc2';
      final o = Base64Provider.provide(encodeSub([link])).first as VlessOutbound;
      expect(o.transport?.serviceName, 'GunSrv2');
    });

    test('security=none：tls 为 null，flow 缺省不报错', () {
      const link = 'vless://uuid-3@c.com:80?type=tcp#plain';
      final o = Base64Provider.provide(encodeSub([link])).first as VlessOutbound;
      expect(o.tls, isNull);
      expect(o.flow, isNull);
      expect(o.transport, isNull);
    });

    test('旧值 security=xtls 按 TLS 处理', () {
      const link = 'vless://u@d.com:443?security=xtls&sni=d.com#legacy';
      final o = Base64Provider.provide(encodeSub([link])).first as VlessOutbound;
      expect(o.tls?.enabled, isTrue);
      expect(o.tls?.reality, isNull);
    });

    test('packetEncoding 透传', () {
      const link = 'vless://u@e.com:443?security=tls&packetEncoding=packetaddr#pe';
      final o = Base64Provider.provide(encodeSub([link])).first as VlessOutbound;
      expect(o.packetEncoding, 'packetaddr');
    });

    test('无 sni 的 TLS 链接回退 host 作 serverName', () {
      const link = 'vless://u@g.com:443?security=tls#no-sni';
      final o = Base64Provider.provide(encodeSub([link])).first as VlessOutbound;
      expect(o.tls?.serverName, 'g.com');
      expect(o.tls?.disableSni, isFalse);
    });

    test('未知 scheme 行被跳过，不影响其他行', () {
      const lines = ['wireguard://x@y:1', 'vless://u@f.com:443?security=tls#ok'];
      final outbounds = Base64Provider.provide(encodeSub(lines));
      expect(outbounds, hasLength(1));
      expect(outbounds.first.tag, 'ok');
    });
  });

  group('Base64Provider.provide - vmess', () {
    // 按 v2rayN 字段名构造 vmess JSON 并编码为分享链接
    String vmessLink(Map<String, dynamic> json) =>
        'vmess://${base64.encode(utf8.encode(jsonEncode(json)))}';

    test('ws + tls：解析 uuid/security/alterId/transport/tls', () {
      final link = vmessLink({
        'v': '2',
        'ps': '节点A',
        'add': 'a.com',
        'port': 443,
        'id': 'b831381d-6324-4d53-ad4f-8cda48b30811',
        'aid': 0,
        'scy': 'auto',
        'net': 'ws',
        'host': 'cdn.a.com',
        'path': '/ws',
        'tls': 'tls',
        'sni': 'a.com',
        'alpn': 'h2,http/1.1',
        'fp': 'chrome',
      });
      final o = Base64Provider.provide(encodeSub([link])).first as VmessOutbound;
      expect(o.type, OutboundType.vmess);
      expect(o.tag, '节点A');
      expect(o.server, 'a.com');
      expect(o.serverPort, 443);
      expect(o.uuid, 'b831381d-6324-4d53-ad4f-8cda48b30811');
      expect(o.security, 'auto');
      expect(o.alterId, 0);
      expect(o.tls?.enabled, isTrue);
      expect(o.tls?.serverName, 'a.com');
      expect(o.tls?.alpn, ['h2', 'http/1.1']);
      expect(o.tls?.utls?.fingerprint, 'chrome');
      expect(o.transport?.type, OutboundTransportType.ws);
      expect(o.transport?.path, '/ws');
      expect(o.transport?.headers?.toJson()['Host'], 'cdn.a.com');
    });

    test('tcp 无 tls：transport 与 tls 均为 null', () {
      final link = vmessLink({
        'v': '2',
        'ps': 'plain',
        'add': 'b.com',
        'port': 80,
        'id': 'u1',
        'aid': '64',
        'net': 'tcp',
        'tls': '',
      });
      final o = Base64Provider.provide(encodeSub([link])).first as VmessOutbound;
      expect(o.security, 'auto'); // scy 缺省
      expect(o.alterId, 64); // 字符串型 aid
      expect(o.tls, isNull);
      expect(o.transport, isNull);
    });

    test('grpc：path 映射为 serviceName', () {
      final link = vmessLink({
        'v': '2',
        'ps': 'g',
        'add': 'c.com',
        'port': '443', // 字符串型 port
        'id': 'u2',
        'net': 'grpc',
        'path': 'GunSrv',
        'tls': 'tls',
      });
      final o = Base64Provider.provide(encodeSub([link])).first as VmessOutbound;
      expect(o.serverPort, 443);
      expect(o.transport?.type, OutboundTransportType.grpc);
      expect(o.transport?.serviceName, 'GunSrv');
      expect(o.tls?.enabled, isTrue);
    });

    test('URL-safe base64 无 padding 的链接可解析', () {
      final json = {'v': '2', 'ps': 'us', 'add': 'd.com', 'port': 443, 'id': 'u3', 'net': 'tcp'};
      final std = base64.encode(utf8.encode(jsonEncode(json)));
      final urlSafe = std.replaceAll('+', '-').replaceAll('/', '_').replaceAll('=', '');
      final o = Base64Provider.provide(encodeSub(['vmess://$urlSafe'])).first as VmessOutbound;
      expect(o.tag, 'us');
      expect(o.server, 'd.com');
    });

    test('kcp 传输（sing-box 不支持）整行跳过', () {
      final link = vmessLink({
        'v': '2',
        'ps': 'kcp-node',
        'add': 'e.com',
        'port': 443,
        'id': 'u4',
        'net': 'kcp',
      });
      final outbounds = Base64Provider.provide(encodeSub([link]));
      expect(outbounds, isEmpty);
    });

    test('旧字段名 security 与 allowInsecure 兼容', () {
      final link = vmessLink({
        'v': '2',
        'ps': 'legacy',
        'add': 'f.com',
        'port': 443,
        'id': 'u5',
        'security': 'aes-128-gcm',
        'net': 'ws',
        'tls': 'tls',
        'allowInsecure': '1',
      });
      final o = Base64Provider.provide(encodeSub([link])).first as VmessOutbound;
      expect(o.security, 'aes-128-gcm');
      expect(o.tls?.insecure, isTrue);
    });

    test('sni 与 host 均缺省时 serverName 回退 add', () {
      final link = vmessLink({
        'v': '2',
        'ps': 'nosni',
        'add': 'nosni.com',
        'port': 443,
        'id': 'u6',
        'net': 'tcp',
        'tls': 'tls',
      });
      final o = Base64Provider.provide(encodeSub([link])).first as VmessOutbound;
      expect(o.tls?.serverName, 'nosni.com');
      expect(o.tls?.disableSni, isFalse);
    });
  });

  group('Base64Provider.provide - hysteria2 mport 端口跳跃', () {
    test('官方示例格式：范围与单端口逗号混用', () {
      const link = 'hysteria2://pwd@hy2.com:443?sni=hy2.com&mport=20000-30000,443#hy2';
      final o = Base64Provider.provide(encodeSub([link])).first as Hysteria2Outbound;
      expect(o.serverPorts, ['20000:30000', '443:443']);
    });

    test('单个端口范围（既有行为不回归）', () {
      const link = 'hysteria2://pwd@hy2r.com:443?sni=hy2r.com&mport=20000-30000#hy2r';
      final o = Base64Provider.provide(encodeSub([link])).first as Hysteria2Outbound;
      expect(o.serverPorts, ['20000:30000']);
    });

    test('单个端口号转为 start:end（sing-box 拒绝纯数字）', () {
      const link = 'hysteria2://pwd@hy2s.com:443?sni=hy2s.com&mport=443#hy2s';
      final o = Base64Provider.provide(encodeSub([link])).first as Hysteria2Outbound;
      expect(o.serverPorts, ['443:443']);
    });

    test('无 mport 时 server_ports 为 null（既有行为不回归）', () {
      const link = 'hysteria2://pwd@hy2n.com:443?sni=hy2n.com#hy2n';
      final o = Base64Provider.provide(encodeSub([link])).first as Hysteria2Outbound;
      expect(o.serverPorts, isNull);
    });

    test('无 sni 时回退 host 作 serverName', () {
      const link = 'hysteria2://pwd@hy2f.com:443#hy2f';
      final o = Base64Provider.provide(encodeSub([link])).first as Hysteria2Outbound;
      expect(o.tls?.serverName, 'hy2f.com');
      expect(o.tls?.disableSni, isFalse);
    });

    test('sni 显式空串时不发送 SNI', () {
      const link = 'hysteria2://pwd@hy2e.com:443?sni=#hy2e';
      final o = Base64Provider.provide(encodeSub([link])).first as Hysteria2Outbound;
      expect(o.tls?.serverName, '');
      expect(o.tls?.disableSni, isTrue);
    });
  });

  group('Base64Provider.provide - hysteria mport 端口跳跃', () {
    test('范围与单端口逗号混用', () {
      const link =
          'hysteria://auth@hy1.com:443?peer=hy1.com&upmbps=100&downmbps=1000&mport=200-300,443#hy1';
      final o = Base64Provider.provide(encodeSub([link])).first as HysteriaOutbound;
      expect(o.serverPorts, ['200:300', '443:443']);
    });

    test('无 mport 时节点不丢弃，server_ports 为 null', () {
      const link = 'hysteria://auth@hy1n.com:443?peer=hy1n.com&upmbps=100&downmbps=1000#hy1n';
      final outbounds = Base64Provider.provide(encodeSub([link]));
      expect(outbounds, hasLength(1));
      expect((outbounds.first as HysteriaOutbound).serverPorts, isNull);
    });
  });

  group('Base64Provider.provide - trojan sni/insecure', () {
    test('sni 参数生效（v2rayN 标准），insecure=1 跳过证书校验', () {
      const link = 'trojan://pwd@1.2.3.4:443?sni=cdn.example.com&insecure=1#t';
      final o = Base64Provider.provide(encodeSub([link])).first as TrojanOutbound;
      expect(o.type, OutboundType.trojan);
      expect(o.tls?.serverName, 'cdn.example.com');
      expect(o.tls?.disableSni, isFalse);
      expect(o.tls?.insecure, isTrue);
    });

    test('无 sni 时回退 host 作 serverName', () {
      const link = 'trojan://pwd@t.com:443#t2';
      final o = Base64Provider.provide(encodeSub([link])).first as TrojanOutbound;
      expect(o.tls?.serverName, 't.com');
      expect(o.tls?.disableSni, isFalse);
    });

    test('peer 参数兼容（trojan-go / Shadowrocket 旧写法）', () {
      const link = 'trojan://pwd@1.2.3.4:443?peer=p.com#t3';
      final o = Base64Provider.provide(encodeSub([link])).first as TrojanOutbound;
      expect(o.tls?.serverName, 'p.com');
    });

    test('allowInsecure=1 亦生效', () {
      const link = 'trojan://pwd@t4.com:443?allowInsecure=1#t4';
      final o = Base64Provider.provide(encodeSub([link])).first as TrojanOutbound;
      expect(o.tls?.insecure, isTrue);
    });
  });

  group('Base64Provider.provide - trojan 传输层', () {
    TrojanOutbound parse(String query) =>
        Base64Provider.provide(encodeSub(['trojan://pwd@t.com:443?sni=t.com&$query#t'])).first
            as TrojanOutbound;

    test('type=ws：path 与 Host 头', () {
      final o = parse('type=ws&path=%2Fws&host=cdn.t.com');
      expect(o.transport?.type, OutboundTransportType.ws);
      expect(o.transport?.path, '/ws');
      expect(o.transport?.headers?.toJson()['Host'], 'cdn.t.com');
      expect(o.tls?.serverName, 't.com');
    });

    test('type=grpc：serviceName', () {
      final o = parse('type=grpc&serviceName=gsvc');
      expect(o.transport?.type, OutboundTransportType.grpc);
      expect(o.transport?.serviceName, 'gsvc');
    });

    test('type=http（h2）与 httpupgrade：path 与 host', () {
      final h2 = parse('type=http&path=%2Fh2&host=cdn.t.com');
      expect(h2.transport?.type, OutboundTransportType.http);
      expect(h2.transport?.path, '/h2');
      expect(h2.transport?.host, 'cdn.t.com');
      final hu = parse('type=httpupgrade&path=%2Fhu&host=cdn.t.com');
      expect(hu.transport?.type, OutboundTransportType.httpupgrade);
      expect(hu.transport?.path, '/hu');
      expect(hu.transport?.host, 'cdn.t.com');
    });

    test('vless 的 type=http 同样带 path', () {
      const link = 'vless://u@h2.com:443?security=tls&type=http&path=%2Fh2&host=cdn.h2.com#h2';
      final o = Base64Provider.provide(encodeSub([link])).first as VlessOutbound;
      expect(o.transport?.type, OutboundTransportType.http);
      expect(o.transport?.path, '/h2');
      expect(o.transport?.host, 'cdn.h2.com');
    });

    test('type=tcp 或不写时没有传输层；obfs=websocket 的旧写法照旧', () {
      expect(parse('type=tcp').transport, isNull);
      expect(parse('allowInsecure=0').transport, isNull);
      expect(parse('obfs=websocket').transport?.type, OutboundTransportType.ws);
    });
  });

  group('Base64Provider.provide - tuic', () {
    const uuid = 'b831381d-6324-4d53-ad4f-8cda48b30811';

    List<Outbound> parse(String userInfo, [String query = '']) =>
        Base64Provider.provide(encodeSub(['tuic://$userInfo@u.com:8443$query#TU']));

    test('面板下发的写法：uuid、密码、拥塞控制、udp-relay-mode、alpn', () {
      final o =
          parse(
                '$uuid:p%40ss',
                '?sni=s.com&alpn=h3,h3-29&congestion_control=bbr&udp-relay-mode=quic&insecure=1',
              ).single
              as TuicOutbound;
      expect(o.tag, 'TU');
      expect(o.server, 'u.com');
      expect(o.serverPort, 8443);
      expect(o.uuid, uuid);
      expect(o.password, 'p@ss');
      expect(o.congestionControl, 'bbr');
      expect(o.udpRelayMode, 'quic');
      expect(o.tls?.enabled, isTrue);
      expect(o.tls?.serverName, 's.com');
      expect(o.tls?.insecure, isTrue);
      expect(o.tls?.alpn, ['h3', 'h3-29']);
    });

    test('v2rayN 的写法：userinfo 里的冒号编码成 %3A、allow_insecure', () {
      final o =
          parse('$uuid%3Ap%3Aw', '?udp_relay_mode=native&allow_insecure=1').single as TuicOutbound;
      expect(o.uuid, uuid);
      expect(o.password, 'p:w');
      expect(o.udpRelayMode, 'native');
      expect(o.tls?.insecure, isTrue);
    });

    test('只有必填项：SNI 回退 host，alpn 默认 h3，其余交给内核默认值', () {
      final o = parse('$uuid:pw').single as TuicOutbound;
      expect(o.tls?.serverName, 'u.com');
      expect(o.tls?.insecure, isFalse);
      expect(o.tls?.alpn, ['h3']);
      expect(o.congestionControl, isNull);
      expect(o.udpRelayMode, isNull);
    });

    test('disable_sni=1 关闭 SNI，不写时开启', () {
      expect((parse('$uuid:pw', '?disable_sni=1').single as TuicOutbound).tls?.disableSni, isTrue);
      expect((parse('$uuid:pw').single as TuicOutbound).tls?.disableSni, isFalse);
    });

    test('没有密码的 tuic v4 token 写法不生成节点（sing-box 只支持 v5）', () {
      expect(parse('token'), isEmpty);
    });
  });

  group('Base64Provider.provide - anytls sni/insecure', () {
    test('官方格式：sni 与 insecure 均生效', () {
      const link = 'anytls://pwd@a.com:443?sni=real.example.com&insecure=1#at';
      final o = Base64Provider.provide(encodeSub([link])).first as AnytlsOutbound;
      expect(o.type, OutboundType.anytls);
      expect(o.tls?.serverName, 'real.example.com');
      expect(o.tls?.disableSni, isFalse);
      expect(o.tls?.insecure, isTrue);
    });

    test('无 sni 时回退 host 作 serverName', () {
      const link = 'anytls://pwd@b.com:443#at2';
      final o = Base64Provider.provide(encodeSub([link])).first as AnytlsOutbound;
      expect(o.tls?.serverName, 'b.com');
      expect(o.tls?.disableSni, isFalse);
    });
  });

  group('Base64Provider.provide - hysteria sni/insecure', () {
    test('peer 为官方主参数名，insecure=1 生效', () {
      const link =
          'hysteria://auth@hy.com:443?peer=hy.example.com&insecure=1&upmbps=100&downmbps=1000#h';
      final o = Base64Provider.provide(encodeSub([link])).first as HysteriaOutbound;
      expect(o.tls?.serverName, 'hy.example.com');
      expect(o.tls?.disableSni, isFalse);
      expect(o.tls?.insecure, isTrue);
    });

    test('无 peer 时先兼容 sni，再回退 host', () {
      const link1 = 'hysteria://auth@h1.com:443?sni=s1.com&upmbps=100&downmbps=1000#h1';
      final o1 = Base64Provider.provide(encodeSub([link1])).first as HysteriaOutbound;
      expect(o1.tls?.serverName, 's1.com');

      const link2 = 'hysteria://auth@h2.com:443?upmbps=100&downmbps=1000#h2';
      final o2 = Base64Provider.provide(encodeSub([link2])).first as HysteriaOutbound;
      expect(o2.tls?.serverName, 'h2.com');
      expect(o2.tls?.disableSni, isFalse);
    });
  });

  group('Base64Provider.provide - hysteria/hysteria2 alpn', () {
    test('hysteria 多值 alpn 逗号拆分（官方 URI 规范）', () {
      const link =
          'hysteria://auth@hy.com:443?peer=hy.com&alpn=h3,hysteria&upmbps=100&downmbps=1000#h';
      final o = Base64Provider.provide(encodeSub([link])).first as HysteriaOutbound;
      expect(o.tls?.alpn, ['h3', 'hysteria']);
    });

    test('hysteria alpn 空段被过滤', () {
      const link =
          'hysteria://auth@hye.com:443?peer=hye.com&alpn=h3,,&upmbps=100&downmbps=1000#hye';
      final o = Base64Provider.provide(encodeSub([link])).first as HysteriaOutbound;
      expect(o.tls?.alpn, ['h3']);
    });

    test('hysteria 无 alpn 默认 hysteria（v1 协议要求，对齐 mihomo）', () {
      const link = 'hysteria://auth@hyn.com:443?peer=hyn.com&upmbps=100&downmbps=1000#hyn';
      final o = Base64Provider.provide(encodeSub([link])).first as HysteriaOutbound;
      expect(o.tls?.alpn, ['hysteria']);
    });

    test('hysteria2 多值 alpn 逗号拆分', () {
      const link = 'hysteria2://pwd@hy2.com:443?sni=hy2.com&alpn=h3,hysteria#hy2';
      final o = Base64Provider.provide(encodeSub([link])).first as Hysteria2Outbound;
      expect(o.tls?.alpn, ['h3', 'hysteria']);
    });

    test('hysteria2 alpn 空段被过滤', () {
      const link = 'hysteria2://pwd@hy2e.com:443?sni=hy2e.com&alpn=,h3,#hy2e';
      final o = Base64Provider.provide(encodeSub([link])).first as Hysteria2Outbound;
      expect(o.tls?.alpn, ['h3']);
    });

    test('hysteria2 无 alpn 默认 h3（既有行为不回归）', () {
      const link = 'hysteria2://pwd@hy2n.com:443?sni=hy2n.com#hy2n';
      final o = Base64Provider.provide(encodeSub([link])).first as Hysteria2Outbound;
      expect(o.tls?.alpn, ['h3']);
    });
  });

  group('Base64Provider.provide - ws Host 头往返（HIGH 回归锁定）', () {
    // 复现 provide() 的真实链路：produce -> toJson()（落盘形态）-> Outbound.fromJson
    // （_fixSingBoxConfig 重建出站的路径）。HTTPHeader 若不能承载任意键，
    // Host 头在此往返中丢失，CDN 节点连接路由错误。
    Outbound roundTrip(Outbound o) =>
        Outbound.fromJson(jsonDecode(jsonEncode(o.toJson())) as Map<String, dynamic>);

    test('vless ws 的 Host 头经 toJson -> fromJson 往返不丢', () {
      const link =
          'vless://u@rt1.com:443?security=tls&type=ws'
          '&host=cdn-rt.example.com&path=%2Fws#rt1';
      final o = Base64Provider.provide(encodeSub([link])).first as VlessOutbound;
      expect(o.transport?.headers?.toJson()['Host'], 'cdn-rt.example.com');

      final rt = roundTrip(o) as VlessOutbound;
      expect(rt.transport?.headers, isNotNull);
      expect(rt.transport?.headers?.toJson()['Host'], 'cdn-rt.example.com');
    });

    test('vmess ws 的 Host 头经 toJson -> fromJson 往返不丢', () {
      // vmessLink 是 vmess 组的闭包助手，此处内联同构构造
      final link =
          'vmess://${base64.encode(utf8.encode(jsonEncode({'v': '2', 'ps': 'rt2', 'add': 'rt2.com', 'port': 443, 'id': 'u-rt', 'net': 'ws', 'host': 'cdn-rt2.example.com', 'path': '/ws', 'tls': 'tls'})))}';
      final o = Base64Provider.provide(encodeSub([link])).first as VmessOutbound;
      expect(o.transport?.headers?.toJson()['Host'], 'cdn-rt2.example.com');

      final rt = roundTrip(o) as VmessOutbound;
      expect(rt.transport?.headers, isNotNull);
      expect(rt.transport?.headers?.toJson()['Host'], 'cdn-rt2.example.com');
    });

    test('无 Host 的 ws 往返后 headers 保持 null', () {
      const link = 'vless://u@rt3.com:443?security=tls&type=ws&path=%2Fws#rt3';
      final o = Base64Provider.provide(encodeSub([link])).first as VlessOutbound;
      expect(o.transport?.headers, isNull);

      final rt = roundTrip(o) as VlessOutbound;
      expect(rt.transport?.headers, isNull);
    });
  });

  group('Base64Provider.provide - 换行兼容', () {
    // 背景（clash_sing_app#29）：Xboard / V2Board 的通用订阅每条链接以 \r\n
    // 结尾。只按 \n 拆行会把行尾 \r 留在链接里：vmess 的 base64 解码抛
    // FormatException 后整行被吞掉，其它协议的节点名尾部混入 \r。
    String encodeSubWithSep(List<String> lines, String sep) =>
        base64.encode(utf8.encode(lines.join(sep) + sep));

    String vmessLink(Map<String, dynamic> json) =>
        'vmess://${base64.encode(utf8.encode(jsonEncode(json)))}';

    final vmessJson = {
      'v': '2',
      'ps': 'VM-1',
      'add': 'vm.example.com',
      'port': 443,
      'id': 'b831381d-6324-4d53-ad4f-8cda48b30811',
      'net': 'tcp',
    };
    const ss = 'ss://YWVzLTEyOC1nY206cHc@ss.example.com:8388#SS-A';
    const trojan = 'trojan://pwd@t.example.com:443?sni=t.example.com#TJ-A';

    test(r'\r\n 换行：vmess 不丢、节点名尾部无 \r', () {
      final lines = [ss, vmessLink(vmessJson), trojan];
      final outbounds = Base64Provider.provide(encodeSubWithSep(lines, '\r\n'));
      expect(outbounds, hasLength(3));
      expect(outbounds.map((o) => o.tag), ['SS-A', 'VM-1', 'TJ-A']);
      expect(outbounds[1], isA<VmessOutbound>());
      expect(
        outbounds.map((o) => o.tag).any((t) => t.contains('\r')),
        isFalse,
        reason: '节点名尾部残留 \\r（按名字匹配会失败）',
      );
    });

    test(r'单独 \r 换行（老式 Mac 写法）也兼容', () {
      final lines = [trojan, vmessLink(vmessJson)];
      final outbounds = Base64Provider.provide(encodeSubWithSep(lines, '\r'));
      expect(outbounds.map((o) => o.tag), ['TJ-A', 'VM-1']);
    });
  });

  group('Base64Provider.provide - 无名节点兜底命名', () {
    // 背景：sing-box 1.14.4 起内核在 initialize 阶段查重出站 tag，
    // 空 tag 的重复出站会被 check 直接拒收（clash_sing_app#8 场景）。
    test('缺 #fragment 的节点生成非空且互不重复的兜底 tag', () {
      const l1 = 'trojan://pw@t1.example.com:443?sni=t1.example.com';
      const l2 = 'trojan://pw@t8.example.com:443?sni=t8.example.com';
      const l3 = 'trojan://pw@t2.example.com:443?sni=t2.example.com#TJ-B';
      final outbounds = Base64Provider.provide(encodeSub([l1, l2, l3]));
      expect(outbounds, hasLength(3));
      final tags = outbounds.map((e) => e.tag).toList();
      expect(tags, everyElement(isNotEmpty), reason: '空 tag 会被内核拒收');
      expect(tags.toSet().length, 3, reason: '兜底 tag 之间不能重复');
      expect(tags[2], 'TJ-B', reason: '带名字的节点不受影响');
    });

    test('兜底 tag 避让订阅里已有的显式节点名', () {
      // 显式名「节点 1」已被占用，两个空名节点应顺延为「节点 2」「节点 3」
      const named = 'trojan://pw@t3.example.com:443?sni=t3.example.com#%E8%8A%82%E7%82%B9%201';
      const l1 = 'trojan://pw@t1.example.com:443?sni=t1.example.com';
      const l2 = 'trojan://pw@t8.example.com:443?sni=t8.example.com';
      final outbounds = Base64Provider.provide(encodeSub([named, l1, l2]));
      final tags = outbounds.map((e) => e.tag).toList();
      expect(tags[0], '节点 1');
      expect(tags.toSet().length, 3, reason: '兜底 tag 不得与显式名冲突');
    });
  });
}
