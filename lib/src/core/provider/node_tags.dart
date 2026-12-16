import 'package:flutter_sing_box/flutter_sing_box.dart';

/// 订阅节点的 tag 去重。
///
/// 内核拒收重复的出站 tag（duplicate outbound/endpoint tag），订阅里一处重名
/// 就整份配置起不来；节点名和插件生成的分组、补进来的 direct 同名时也一样。
class NodeTags {
  /// 给 [nodes] 里重名的节点改名（原地替换）：第一个保留原名，之后的依次改成
  /// 「原名 2」「原名 3」……；名字在 [reserved] 里的节点（插件自己要用的 tag）
  /// 第一个也改。新名字跳过所有节点名、[reserved] 和 [avoid]（订阅里另有所指的
  /// 名字，例如分组名和分组里引用过的名字）。
  ///
  /// 返回发生过改名的「原名 → 最终保留的全部节点名」（普通重名含原名与新名字，
  /// [reserved] 撞名仅含改出的新名字），供调用方改写分组里的引用（见 [expand]）。
  static Map<String, List<String>> uniquify(
    List<Outbound> nodes, {
    Set<String> reserved = const {},
    Set<String> avoid = const {},
  }) {
    final taken = {...nodes.map((node) => node.tag), ...reserved, ...avoid};
    final seen = <String>{};
    final nextSuffix = <String, int>{};
    final renamed = <String, List<String>>{};
    for (var i = 0; i < nodes.length; i++) {
      final tag = nodes[i].tag;
      final isReserved = reserved.contains(tag);
      if (!isReserved && seen.add(tag)) continue;
      var n = nextSuffix[tag] ?? 2;
      while (taken.contains('$tag $n')) {
        n++;
      }
      nextSuffix[tag] = n + 1;
      final newTag = '$tag $n';
      taken.add(newTag);
      nodes[i] = Outbound.fromJson(nodes[i].toJson()..['tag'] = newTag);
      (renamed[tag] ??= [if (!isReserved) tag]).add(newTag);
    }
    return renamed;
  }

  /// 把成员列表里发生过改名的原名替换成 [uniquify] 返回的最终节点名列表，
  /// 保持顺序、去掉重复，重名或被避让改名的节点都还能选到。
  static List<String> expand(List<String> members, Map<String, List<String>> renamed) =>
      <String>{
        for (final tag in members)
          if (renamed[tag] case final tags?) ...tags else tag,
      }.toList();
}
