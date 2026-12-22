import 'package:json_annotation/json_annotation.dart';

part 'clash_group.g.dart';

/// Clash 代理分组。
@JsonSerializable(explicitToJson: true)
class ClashGroup {
  /// 分组名（展示与选择器标识）。
  String name;

  /// 分组类型（如 `select` / `url-test`）。
  String type;

  /// 组内代理名列表。分组可以不写（例如只用 `use` 引用 proxy-providers），按没有成员处理。
  @JsonKey(defaultValue: <String>[])
  List<String> proxies;

  /// 测速 URL（url-test 类分组使用）。
  String? url;

  /// 测速间隔（秒）。
  @JsonKey(fromJson: _intFromJson)
  int? interval;

  /// 容差（毫秒，url-test 类分组使用）：新节点比当前节点快不到这个值时不换。
  @JsonKey(fromJson: _toleranceFromJson)
  int? tolerance;

  /// 构造分组；[url]、[interval] 与 [tolerance] 可空。
  ClashGroup({
    required this.name,
    required this.type,
    required this.proxies,
    this.url,
    this.interval,
    this.tolerance,
  });

  /// 从 JSON 反序列化。
  factory ClashGroup.fromJson(Map<String, dynamic> json) => _$ClashGroupFromJson(json);

  /// 序列化为 JSON。
  Map<String, dynamic> toJson() => _$ClashGroupToJson(this);

  /// 整数字段可以写成数字或带引号的数字；其他写法（含 `.inf`、`.nan`）返回
  /// null，按没写处理。
  static int? _intFromJson(Object? value) => switch (value) {
    final num number when number.isFinite => number.toInt(),
    final String text => int.tryParse(text.trim()),
    _ => null,
  };

  /// 容差按 [_intFromJson] 读取；不在 0..65535（内核按 uint16 读取）内的值
  /// 返回 null，按没写处理。小数先判断范围再取整。
  static int? _toleranceFromJson(Object? value) {
    if (value is num && !(value >= 0 && value <= 65535)) return null;
    final tolerance = _intFromJson(value);
    return tolerance != null && tolerance >= 0 && tolerance <= 65535 ? tolerance : null;
  }
}
