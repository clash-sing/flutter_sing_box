import 'package:yaml/yaml.dart';

extension YamlMapExt on YamlMap {
  dynamic _convertNode(dynamic v) {
    if (v is YamlMap) {
      return _convertYamlMap(v);
    } else if (v is YamlList) {
      return _convertYamlList(v);
    } else if (v is YamlScalar) {
      return v.value;
    } else {
      return v;
    }
  }

  Map<String, dynamic> _convertYamlMap(YamlMap yamlMap) {
    var map = <String, dynamic>{};
    yamlMap.nodes.forEach((key, value) {
      if (key is YamlScalar) {
        map[key.value.toString()] = _convertNode(value);
      }
    });
    // 合并键（`<<: *公共字段`，值可以是列表）：package:yaml 不处理，在这里并进来。
    // 自己写的字段优先，列表里前面的优先
    final merged = map.remove('<<');
    for (final fields in merged is List ? merged : [merged]) {
      if (fields is Map<String, dynamic>) map = {...fields, ...map};
    }
    return map;
  }

  List<dynamic> _convertYamlList(YamlList yamlList) {
    var list = <dynamic>[];
    for (var item in yamlList) {
      list.add(_convertNode(item));
    }
    return list;
  }

  /// 递归转换为普通 `Map<String, dynamic>`（键转字符串、剥掉 Yaml 节点壳）。
  Map<String, dynamic> toMap() {
    return _convertYamlMap(this);
  }
}
