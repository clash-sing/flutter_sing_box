import 'package:json_annotation/json_annotation.dart';

part 'clash_dns.g.dart';

/// Clash DNS 配置段。
@JsonSerializable(explicitToJson: true)
class ClashDns {
  /// 域名到上游 DNS 列表的分流策略（对应 JSON 键 `nameserver-policy`）。
  ///
  /// mihomo 的值可以是单个字符串，也可以是列表，读入时统一成列表。
  @JsonKey(name: 'nameserver-policy', fromJson: _policyFromJson)
  final Map<String, List<String>>? nameserverPolicy;
  /// 构造 DNS 配置段。
  ClashDns({this.nameserverPolicy});

  /// 从 JSON 反序列化。
  factory ClashDns.fromJson(Map<String, dynamic> json) => _$ClashDnsFromJson(json);

  /// 序列化为 JSON。
  Map<String, dynamic> toJson() => _$ClashDnsToJson(this);

  static Map<String, List<String>>? _policyFromJson(Map<String, dynamic>? json) =>
      json?.map((key, value) => MapEntry(key, switch (value) {
            final String server => [server],
            final List servers => servers.map((server) => '$server').toList(),
            _ => <String>[],
          }));
}
