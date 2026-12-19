import 'dart:io';

import 'package:flutter_sing_box/flutter_sing_box.dart';

/// 订阅里的一条规则没有转换的原因。
enum ClashRuleSkipReason {
  /// 引用外部规则集（`RULE-SET`）。
  ruleSet,

  /// 这种规则类型没有对应的转换。
  unsupportedType,

  /// 写法不对，或值不合法（内核会因此拒收整份配置）。
  invalidValue,

  /// 去向不存在：订阅里没有这个组或节点，或者它没能导入。
  targetNotFound,
}

/// 一条没有转换的规则。
class SkippedClashRule {
  /// 订阅里的原文。
  final String rule;

  /// 没有转换的原因。
  final ClashRuleSkipReason reason;

  /// 构造一条跳过记录。
  const SkippedClashRule({required this.rule, required this.reason});

  @override
  String toString() => '$rule: ${reason.name}';
}

/// Clash 订阅的 `rules` 转换得怎么样。
class ClashRulesReport {
  /// 订阅写了几条规则。`MATCH` 后面的到不了，不计。
  final int total;

  /// 没有转换的规则，按订阅里的顺序。
  final List<SkippedClashRule> skipped;

  /// 转换出的规则有没有用上。为 false 时路由和没写规则的订阅一样：没匹配到的流量要直连，
  /// 而走代理的规则集没能转换、或规则的去向没能导入，用上的话本该走代理的网站会变成直连。
  final bool applied;

  /// 转换出的规则在 `route.rules` 里占几条，接在最后一条 `clash_mode` 规则后面。相邻的会合并，
  /// 所以比订阅里写的少；`MATCH` 写在 `route.rules` 最后，不算在里面。走代理的规则集没能转换时，
  /// 补上的 Google 域名规则也算在里面。没用上时是 0。
  final int routeRules;

  /// 构造转换结果。
  const ClashRulesReport({
    required this.total,
    required this.skipped,
    required this.applied,
    this.routeRules = 0,
  });
}

/// 把 Clash 订阅里直接写的 `rules` 转换成 sing-box 的路由规则。
///
/// 语义对照 mihomo 的 `rules/parser.go`。两边有一处没法对齐：mihomo 遇到没写 `no-resolve`
/// 的 IP 规则时先解析域名再比。sing-box 的 resolve 动作解析失败就断开连接，解析成功后
/// 代理也改连解析出的 IP（可能是被污染的），所以不用它：IP 规则只比对已经知道 IP 的连接，
/// 没写 `no-resolve` 的 `GEOIP,CN` 另外用国内域名的规则集补上。
///
/// 去向走不走代理按导入时各个组默认选中的成员来定，支不支持 UDP 看组的全部成员：有一个节点
/// 支持就算。之后在组里换成直连或换回代理，拦不拦 QUIC 不会跟着变，重新导入才变。
class ClashRules {
  ClashRules._(this._rules, this._groups, this._tcpGroups, this._builtins);

  /// 拦截出站的标签：代理组的成员里写的 `REJECT`。
  static const rejectTag = 'REJECT';

  /// 订阅里写的直连。
  static const _directName = 'DIRECT';

  static const _dropName = 'REJECT-DROP';

  /// 内置规则集（见模板的 `route.rule_set`）。
  static const _geoipCn = 'geoip-cn', _geositeCn = 'geosite-cn';

  /// 一条就盖住一大片网站的规则（组合规则里写了也算）：没能转换时，要留着模板的国内直连。
  static const _broadTypes = {'RULE-SET', 'GEOSITE', 'GEOIP', 'SUB-RULE', 'IP-ASN'};

  /// 值是域名或 IP 的条件：同一条规则里写几种，命中一种就算。
  static const _mergeable = {'domain', 'domain_suffix', 'domain_keyword', 'ip_cidr'};

  final List<_ClashRule> _rules;

  /// 订阅里的代理组：组名 → 成员的原名，默认选中的在最前面。
  final Map<String, List<String>> _groups;

  /// 写了 `disable-udp` 的代理组：指到它们的规则只管 TCP。
  final Set<String> _tcpGroups;

  /// 写成节点的直连和拦截（`type: direct`、`type: reject`）：节点名 → `DIRECT`、`REJECT`。
  final Map<String, String> _builtins;

  /// 改过名的节点和组：原名 → 最终的全部名字。由 [ClashProvider.provide] 填入，规则和分组成员
  /// 写的都是原名。
  final Map<String, List<String>> renamed = {};

  /// 规则能指到的出站：订阅里的组和节点。补入的直连、拦截和默认分组不算。由 [fixGroups] 定下。
  Set<String> _tags = const {};

  /// 读出订阅里的规则。没有 `rules`、它不是列表或是空的时候返回 null。
  static ClashRules? parse(Map<String, dynamic> clash) {
    final lines = clash['rules'];
    if (lines is! List) return null;
    final rules = <_ClashRule>[];
    for (final line in lines) {
      final text = line?.toString().trim() ?? '';
      if (text.isEmpty) continue;
      rules.add(_ClashRule.parse(text));
      if (rules.last.isMatch) break;
    }
    if (rules.isEmpty) return null;
    final groups = clash['proxy-groups'], proxies = clash['proxies'];
    return ClashRules._(
      rules,
      {
        if (groups is List)
          for (final group in groups.reversed) // 重名的用第一个
            if (group is Map && group['proxies'] is List)
              '${group['name']}': [
                if (group['type'] == ClashGroupType.select &&
                    (group['proxies'] as List).contains(group['default-selected']))
                  '${group['default-selected']}',
                for (final member in group['proxies'] as List) '$member',
              ],
      },
      {
        if (groups is List)
          for (final group in groups)
            if (group is Map && group['disable-udp'] == true) '${group['name']}',
      },
      {
        if (proxies is List)
          for (final proxy in proxies)
            if (proxy is Map)
              '${proxy['name']}': ?const {
                'direct': _directName,
                'reject': rejectTag,
              }[proxy['type']],
      },
    );
  }

  /// 内核没有 `fallback`、`load-balance` 对应的分组，转成测速组：节点不通时能换。只转成员全是节点
  /// 的，优先直连的也不转：测速会选中直连，组的测速结果又出得晚，定不准顺序。
  void convertToUrlTest(List<ClashGroup> groups) {
    for (final group in groups) {
      if (group.type != ClashGroupType.fallback && group.type != ClashGroupType.loadBalance) {
        continue;
      }
      final members = _groups[group.name];
      if (members == null || members.isEmpty || members.any(_groups.containsKey)) continue;
      final first = _builtins[members.first] ?? members.first;
      if (const {_directName, rejectTag, _dropName}.contains(first)) continue;
      // 容差不小于测速的超时（15 秒）：选中的节点能用就不换，都能用时选排在最前的
      if (group.type == ClashGroupType.fallback) group.tolerance = 15000;
      group.type = ClashGroupType.urlTest;
    }
  }

  /// 把 [outbounds] 里各个组的成员换成实际存在的出站，去掉 [removable] 判定的组。节点要先
  /// 校验好。标签重复的组只留第一个，和节点重复的留节点。
  ///
  /// select 分组的成员按规则的去向来找：没有出站的组换成它的第一个能用的成员，默认选中的去向
  /// 才和订阅写的一样。第一个成员没能导入时，默认改选第一个走代理的成员，不顺延到直连；没有
  /// 这样的成员就去掉这个组。测速组不换：直连放进去总是最快。组互相引用时内核拒收，去掉绕回去的
  /// 那个成员。没有组用到拦截出站时不留它。
  void fixGroups(
    List<Outbound> outbounds, {
    required bool Function(Outbound group, List<String> members, List<Outbound> outbounds)
    removable,
  }) {
    bool isGroup(Outbound outbound) => outbound is SelectorOutbound || outbound is UrltestOutbound;
    final taken = {
      for (final outbound in outbounds)
        if (!isGroup(outbound)) outbound.tag,
    };
    outbounds.removeWhere((outbound) => isGroup(outbound) && !taken.add(outbound.tag));
    final removed = <Outbound>{};
    do {
      outbounds.removeWhere(removed.contains);
      removed.clear();
      final existing = {for (final outbound in outbounds) outbound.tag};
      _tags = {
        for (final outbound in outbounds)
          // 内核不认空的去向
          if (outbound is! DirectOutbound && outbound is! BlockOutbound && outbound.tag.isNotEmpty)
            outbound.tag,
      };
      final toProxy = _follower(outbounds);
      final members = <String, List<String>>{};
      for (final group in outbounds) {
        switch (group) {
          case SelectorOutbound(:final tag):
            members[tag] = group.outbounds = _selectMembers(
              tag,
              toProxy,
            ).where(existing.contains).toList();
          case UrltestOutbound(:final tag):
            members[tag] = group.outbounds = {
              for (final name in _membersOf(tag)) ..._named(name).where(_tags.contains),
            }.toList();
          default:
            break;
        }
      }
      _breakCycles(members);
      _fixDefaults(outbounds, toProxy);
      // 删掉的组在别的组里要换成它的成员，换完可能又有组要删
      for (final group in outbounds) {
        if (!isGroup(group)) continue;
        if (removable(group, members[group.tag]!, outbounds)) removed.add(group);
      }
    } while (removed.isNotEmpty);
    final rejectUsed = outbounds.any(
      (group) => group is SelectorOutbound && group.outbounds!.contains(rejectTag),
    );
    if (!rejectUsed) outbounds.removeWhere((outbound) => outbound is BlockOutbound);
  }

  /// select 分组的成员对应的出站标签，去掉重复的。重名的节点都留着，都能选到。
  Set<String> _selectMembers(String group, bool Function(String?) toProxy) => {
    for (final name in _membersOf(group)) ...[
      if (_resolve(name, {group}, toProxy) case final target?)
        target['outbound'] as String? ?? rejectTag,
      ...?renamed[name],
    ],
  };

  /// 第一个成员没能导入的 select 分组：默认选中的顺延到了直连或拦截时，改选第一个走代理的
  /// 成员，没有就清空成员。成员里的组先定。[resolveToProxy] 和 [_selectMembers] 用的是同一个，
  /// 两处找到的去向才一样。
  void _fixDefaults(List<Outbound> outbounds, bool Function(String?) resolveToProxy) {
    final pending = {for (final outbound in outbounds) outbound.tag: outbound};
    void fix(String tag) {
      final group = pending.remove(tag);
      if (group is UrltestOutbound) group.outbounds?.forEach(fix);
      if (group is! SelectorOutbound) return;
      final members = group.outbounds!..forEach(fix);
      final first = _membersOf(tag).firstOrNull;
      if (first == null || _resolve(first, {tag}, resolveToProxy) != null) return;
      final toProxy = _follower(outbounds);
      if (toProxy(tag)) return;
      group.default_ = members.where(toProxy).firstOrNull;
      if (group.default_ == null) members.clear();
    }

    pending.keys.toList().forEach(fix);
  }

  /// 去掉绕回自己的成员：[groups] 是组的标签 → 成员，两个组共用一个组不算。
  static void _breakCycles(Map<String, List<String>> groups) {
    final path = <String>{}, visited = <String>{};
    bool closesCycle(String tag) {
      if (path.contains(tag)) return true;
      final members = groups[tag];
      if (members != null && visited.add(tag)) {
        path.add(tag);
        members.removeWhere(closesCycle);
        path.remove(tag);
      }
      return false;
    }

    groups.keys.forEach(closesCycle);
  }

  /// 按现在选中的成员走下去，会不会走代理。测速组要成员都走代理：有一个落到直连，测速就会
  /// 选中它。不存在的去向当作不会。
  static bool leadsToProxy(List<Outbound> outbounds, String tag) => _follower(outbounds)(tag);

  static bool Function(String?) _follower(List<Outbound> outbounds) {
    final byTag = {for (final outbound in outbounds) outbound.tag: outbound};
    final known = <String, bool>{};
    bool visit(String? tag) {
      if (tag == null) return false;
      if (known[tag] case final result?) return result;
      known[tag] = false; // 绕回来的当作不会
      return known[tag] = switch (byTag[tag]) {
        SelectorOutbound(:final default_, :final outbounds) => visit(
          default_ ?? outbounds?.firstOrNull,
        ),
        UrltestOutbound(:final outbounds?) when outbounds.isNotEmpty => outbounds.every(visit),
        null || UrltestOutbound() || DirectOutbound() || BlockOutbound() => false,
        _ => true,
      };
    }

    return visit;
  }

  /// [tag] 走到的节点里有没有支持 UDP 的，组的成员全算。直连和拦截不是节点，不算。
  static bool Function(String) _udpSupport(List<Outbound> outbounds) {
    final byTag = {for (final outbound in outbounds) outbound.tag: outbound};
    final known = <String, bool>{};
    bool visit(String tag) {
      if (known[tag] case final result?) return result;
      known[tag] = false;
      return known[tag] = switch (byTag[tag]) {
        SelectorOutbound(:final outbounds) ||
        UrltestOutbound(:final outbounds) => outbounds?.any(visit) ?? false,
        null || DirectOutbound() || BlockOutbound() || HttpOutbound() => false,
        final node => switch (node.toJson()['network']) {
          null => true,
          final List<dynamic> networks => networks.contains('udp'),
          final network => network == 'udp',
        },
      };
    }

    return visit;
  }

  /// 把规则写进 [singBox]，替换模板里两种模式之后的那些。出站和默认出站要先定好
  /// （见 [fixGroups]）。
  /// 返回的 [ClashRulesReport.applied] 为 false 时 [singBox] 没有改动。
  ClashRulesReport apply(SingBox singBox) {
    final skipped = <SkippedClashRule>[];
    var converted = <Map<String, dynamic>>[];
    List<Map<String, dynamic>>? beforeGoogle;
    Map<String, dynamic>? matchTarget;
    var broadSkipped = false, proxySkipped = false;
    final toProxy = _follower(singBox.outbounds), udpSupported = _udpSupport(singBox.outbounds);
    var matchTcpOnly = !udpSupported(singBox.route.final_!); // 没写 MATCH 时去向是默认出站

    for (final rule in _rules) {
      final target = _resolve(rule.target, {}, toProxy);
      final outbound = target?['outbound'] as String?;
      final isTcpOnly =
          _tcpGroups.contains(rule.target) || (toProxy(outbound) && !udpSupported(outbound!));
      final reason =
          rule.skipReason ?? (target == null ? ClashRuleSkipReason.targetNotFound : null);
      if (reason != null) {
        skipped.add(SkippedClashRule(rule: rule.text, reason: reason));
        broadSkipped |= rule.isBroad;
        if (rule.isBroad && beforeGoogle == null && (target == null || toProxy(outbound))) {
          beforeGoogle = converted;
          converted = [];
        }
        // 去向没能导入：它多半是走代理的
        proxySkipped |= target == null
            ? rule.isBroad || rule.skipReason == null
            : rule.isBroad && toProxy(outbound);
      } else if (rule.isMatch) {
        matchTarget = target;
        matchTcpOnly = isTcpOnly;
      } else {
        isTcpOnly
            ? _addTcpOnly(converted, rule.condition!, target!)
            : _add(converted, rule.condition!, target!);
      }
    }

    final matchProxied = matchTarget == null || toProxy(matchTarget['outbound'] as String?);
    final matchBlocked =
        matchTarget != null && _isBlocked(singBox.outbounds, matchTarget['outbound'] as String?);
    if (proxySkipped && !matchProxied && !matchBlocked) {
      return ClashRulesReport(total: _rules.length, skipped: skipped, applied: false);
    }

    final template = singBox.route.rules ?? const <Rule>[];
    final modes = template.lastIndexWhere((rule) => rule.clashMode != null) + 1;
    final rest = template.sublist(modes);
    bool isReject(Rule rule) => rule.action == RuleAction.reject;
    // 内置的国内域名里有 Google Play 下载等域名。走代理的大范围规则没转时，在它后面的国内规则之前把它们
    // 单独拿出来，去向同 MATCH；MATCH 是拦截时订阅只放行写明的，不补
    final china = converted.indexWhere(
      (rule) =>
          (rule['rule_set'] as List?)?.contains(_geositeCn) == true ||
          (rule['domain_suffix'] as List?)?.contains('cn') == true,
    );
    final beforeChina = china < 0 ? converted.length : china;
    final ordered = [
      ...?beforeGoogle?.map(Rule.fromJson),
      ...converted.take(beforeChina).map(Rule.fromJson),
      if (beforeGoogle != null && matchProxied)
        for (final rule in rest)
          if (rule.outbound != null && rule.outbound != OutboundType.direct)
            Rule.fromJson({
              'type': 'logical',
              'mode': 'and',
              'rules': [
                {
                  'domain_suffix': rule.domainSuffix,
                  if (matchTcpOnly) 'network': ['tcp'],
                },
                {
                  'rule_set': [_geositeCn],
                },
              ],
              'action': RuleAction.route,
              'outbound': matchTarget?['outbound'] ?? rule.outbound,
            }),
      ...converted.skip(beforeChina).map(Rule.fromJson),
    ];
    // MATCH 只管 TCP 时，UDP 留给默认出站；它也不支持时不分开
    final splitUdp = matchTcpOnly && matchProxied && udpSupported(singBox.route.final_!);
    singBox.route.rules = [
      ...template.take(modes),
      ...ordered,
      if (broadSkipped && !matchBlocked)
        ...rest.where((rule) => rule.outbound == OutboundType.direct),
      // 模板对没匹配到的代理流量拦 QUIC，让它改用 TCP；直连的不拦
      if (matchProxied) ...rest.where(isReject),
      if (matchTarget != null)
        Rule.fromJson({
          'network': ['tcp', if (!splitUdp) 'udp'],
          ...matchTarget,
        }),
    ];
    return ClashRulesReport(
      total: _rules.length,
      skipped: skipped,
      applied: true,
      routeRules: ordered.length,
    );
  }

  /// 去向按默认选中的成员走下去是不是拦截。[tag] 为 null 时规则直接写的就是拦截。
  static bool _isBlocked(List<Outbound> outbounds, String? tag) {
    final outbound = outbounds.where((outbound) => outbound.tag == tag).firstOrNull;
    return outbound is SelectorOutbound
        ? _isBlocked(outbounds, outbound.default_ ?? outbound.outbounds?.firstOrNull)
        : outbound == null || outbound is BlockOutbound;
  }

  /// 订阅里写的名字对应的最终名字，没改过名的就是它自己。
  List<String> _named(String name) => renamed[name] ?? [name];

  /// 标签是 [tag] 的组在订阅里写的成员。
  List<String> _membersOf(String tag) =>
      _groups[tag] ??
      [
        for (final MapEntry(:key, :value) in renamed.entries)
          if (value.contains(tag)) ...?_groups[key],
      ];

  /// 规则或 select 分组成员的去向。组没有转换（类型没有对应）或被删掉时，用它的第一个能用的
  /// 成员。[seen] 里的组不再走，[toProxy] 判断出站默认走不走代理。
  Map<String, dynamic>? _resolve(String name, Set<String> seen, bool Function(String?) toProxy) {
    switch (_builtins[name] ?? name) {
      case _directName:
        return {'action': RuleAction.route, 'outbound': OutboundType.direct};
      case rejectTag:
        return {'action': RuleAction.reject};
      case _dropName:
        return {'action': RuleAction.reject, 'method': 'drop'};
    }
    if (!seen.add(name)) return null;
    for (final tag in _named(name)) {
      if (_tags.contains(tag)) return {'action': RuleAction.route, 'outbound': tag};
    }
    // 前面有成员没能导入时，不顺延到默认直连、拦截的：订阅要的是走代理
    var lost = false;
    for (final member in _groups[name] ?? const <String>[]) {
      final target = _resolve(member, seen, toProxy);
      if (target == null) {
        lost = true;
      } else if (!lost || toProxy(target['outbound'] as String?)) {
        return target;
      }
    }
    return null;
  }

  /// 同 [_add]，但只管 TCP。和 mihomo 一样：去向不支持 UDP 时，UDP 接着比后面的规则。
  static void _addTcpOnly(
    List<Map<String, dynamic>> rules,
    Map<String, dynamic> condition,
    Map<String, dynamic> target,
  ) {
    const tcp = {
      'network': ['tcp'],
    };
    condition.containsKey('network') || condition['type'] == 'logical'
        ? rules.add({
            'type': 'logical',
            'mode': 'and',
            'rules': [tcp, condition],
            ...target,
          })
        // 算进去向里：都只管 TCP 的才会合并
        : _add(rules, condition, {...target, ...tcp});
  }

  /// 加一条规则；和上一条去向相同、都只按域名或 IP 比的，合进上一条：订阅常有几百到几千条，
  /// 一条一条比很慢。`cn` 后缀另起一条：[apply] 可能要在它前面补规则。
  static void _add(
    List<Map<String, dynamic>> rules,
    Map<String, dynamic> condition,
    Map<String, dynamic> target,
  ) {
    final last = rules.lastOrNull;
    final isCn = (condition['domain_suffix'] as List?)?.contains('cn') == true;
    if (last != null && !isCn && condition.keys.every(_mergeable.contains)) {
      final lastCondition = last.keys.where((key) => !target.containsKey(key));
      final sameTarget =
          target.entries.every((entry) => last[entry.key] == entry.value) &&
          lastCondition.every(_mergeable.contains);
      if (sameTarget) {
        for (final MapEntry(:key, :value) in condition.entries) {
          (last[key] ??= <String>[]).addAll(value as List<String>);
        }
        return;
      }
    }
    rules.add({...condition, ...target});
  }
}

/// 拆开的一条规则。[condition] 是 sing-box 规则的条件部分。
class _ClashRule {
  _ClashRule(
    this.text,
    this.type,
    this.target, {
    this.condition,
    this.skipReason,
    this.isBroad = false,
  });

  final String text;
  final String type;
  final String target;
  final Map<String, dynamic>? condition;
  final ClashRuleSkipReason? skipReason;

  /// 见 [ClashRules._broadTypes]。
  final bool isBroad;

  bool get isMatch => type == 'MATCH';

  static _ClashRule parse(String text) {
    final comma = text.indexOf(',');
    final name = comma < 0 ? text : text.substring(0, comma);
    final rest = comma < 0 ? '' : text.substring(comma + 1).trim();
    final parts = rest.split(',');
    final type = _typeOf(name, parts.skip(2));
    if (type == 'MATCH') return _ClashRule(text, type, parts.first.trim());

    // 组合规则的条件里有逗号，去向是最后一段，后面不能再带参数
    final String value, target;
    final bool isBroad;
    if (_logicalModes.containsKey(type)) {
      value = parts.take(parts.length - 1).join(',').trim();
      target = parts.last.trim();
      isBroad = _conditionStart
          .allMatches(value)
          .any(
            (match) =>
                ClashRules._broadTypes.contains(_typeOf(match[1]!, match[2]!.split(',').skip(1))),
          );
    } else {
      value = parts.first.trim();
      target = parts.length > 1 ? parts[1].trim() : '';
      isBroad = ClashRules._broadTypes.contains(type);
    }
    final (condition, reason) = _condition(
      type,
      value,
      noResolve: _hasParam(parts.skip(2), 'no-resolve'),
    );
    return _ClashRule(
      text,
      type,
      target,
      condition: condition,
      skipReason: reason ?? (target.isEmpty ? ClashRuleSkipReason.invalidValue : null),
      isBroad: isBroad,
    );
  }

  /// 组合规则里每个条件的开头：`(类型,值…`，值到下一个括号为止。
  static final _conditionStart = RegExp(r'\(([^(),]+),([^()]*)');

  /// 规则的类型。[params] 里有 `src` 的 IP 规则按源地址匹配，当作对应的 `SRC-` 类型。
  static String _typeOf(String name, Iterable<String> params) {
    final type = name.trim().toUpperCase();
    final isSource =
        const {'IP-CIDR', 'IP-CIDR6', 'GEOIP'}.contains(type) && _hasParam(params, 'src');
    return isSource ? 'SRC-$type' : type;
  }

  static bool _hasParam(Iterable<String> params, String name) =>
      params.any((param) => param.trim() == name);

  static const _logicalModes = {'AND': 'and', 'OR': 'or', 'NOT': 'or'};

  static (Map<String, dynamic>?, ClashRuleSkipReason?) _condition(
    String type,
    String value, {
    bool noResolve = false,
  }) {
    (Map<String, dynamic>?, ClashRuleSkipReason?) of(String key, String? checked) => checked == null
        ? (null, ClashRuleSkipReason.invalidValue)
        : (
            {
              key: <String>[checked],
            },
            null,
          );
    switch (type) {
      case 'DOMAIN':
        return of('domain', _domain(value));
      case 'DOMAIN-SUFFIX':
        // mihomo 留着开头的点来比，匹配不到任何域名
        return of('domain_suffix', value.startsWith('.') ? null : _domain(value));
      case 'DOMAIN-KEYWORD':
        return of('domain_keyword', _domain(value));
      case 'IP-CIDR' || 'IP-CIDR6':
        return of('ip_cidr', _cidr(value));
      case 'NETWORK':
        final network = value.toLowerCase();
        return of('network', const {'tcp', 'udp'}.contains(network) ? network : null);
      case 'DST-PORT':
        final ports = _ports(value);
        return ports == null ? (null, ClashRuleSkipReason.invalidValue) : (ports, null);
      case 'GEOIP':
        return switch (value.toUpperCase()) {
          'CN' => (
            {
              // 写了 no-resolve 的只比 IP，不比域名
              'rule_set': <String>[ClashRules._geoipCn, if (!noResolve) ClashRules._geositeCn],
            },
            null,
          ),
          'LAN' || 'PRIVATE' => ({'ip_is_private': true}, null),
          _ => (null, ClashRuleSkipReason.unsupportedType),
        };
      case 'GEOSITE' when value.toUpperCase() == 'CN':
        return of('rule_set', ClashRules._geositeCn);
      case 'RULE-SET':
        return (null, ClashRuleSkipReason.ruleSet);
      case 'AND' || 'OR' || 'NOT':
        return _logical(type, value);
      default:
        return (null, ClashRuleSkipReason.unsupportedType);
    }
  }

  /// `((类型,值),(类型,值))`。有一个条件转不了，整条就不转。
  static (Map<String, dynamic>?, ClashRuleSkipReason?) _logical(String type, String value) {
    const invalid = (null, ClashRuleSkipReason.invalidValue);
    if (_closing(value, 0) != value.length - 1) return invalid;
    final inner = value.substring(1, value.length - 1);
    final conditions = <Map<String, dynamic>>[];
    for (var at = 0; at < inner.length;) {
      if (', '.contains(inner[at])) {
        at++;
        continue;
      }
      final end = _closing(inner, at);
      if (end == null) return invalid;
      final item = inner.substring(at + 1, end);
      final comma = item.indexOf(',');
      if (comma < 0) return invalid;
      final itemValue = item.substring(comma + 1).trim();
      final itemType = _typeOf(item.substring(0, comma), itemValue.split(',').skip(1));
      final (condition, reason) = _condition(
        itemType,
        // 单个条件后面可以带 no-resolve 一类的参数
        _logicalModes.containsKey(itemType) ? itemValue : itemValue.split(',').first.trim(),
        noResolve: _hasParam(itemValue.split(',').skip(1), 'no-resolve'),
      );
      if (condition == null) return (null, reason);
      conditions.add(condition);
      at = end + 1;
    }
    if (conditions.isEmpty || (type == 'NOT' && conditions.length != 1)) return invalid;
    return (
      {
        'type': 'logical',
        'mode': _logicalModes[type],
        'rules': conditions,
        if (type == 'NOT') 'invert': true,
      },
      null,
    );
  }

  /// [start] 处的左括号对应的右括号在哪里。那里不是左括号、或括号没有配对时返回 null。
  static int? _closing(String text, int start) {
    if (start >= text.length || text[start] != '(') return null;
    var depth = 0;
    for (var i = start; i < text.length; i++) {
      if (text[i] == '(') depth++;
      if (text[i] == ')' && --depth == 0) return i;
    }
    return null;
  }

  static final _domainPattern = RegExp(r'^[a-z0-9._-]+$');

  static String? _domain(String value) {
    final domain = value.toLowerCase();
    return _domainPattern.hasMatch(domain) ? domain : null;
  }

  static String? _cidr(String value) {
    final parts = value.split('/');
    final address = InternetAddress.tryParse(parts.first);
    if (address == null || parts.length != 2 || parts.first.contains('%')) return null;
    final prefix = RegExp(r'^(0|[1-9]\d*)$').hasMatch(parts.last) ? int.tryParse(parts.last) : null;
    final max = address.type == InternetAddressType.IPv4 ? 32 : 128;
    return prefix != null && prefix <= max ? '${parts.first}/$prefix' : null;
  }

  /// `443`、`8000-8100`，几段用 `/` 隔开。和 mihomo 一样：空段跳过，数字两端的方括号和空格
  /// 去掉，范围倒着写时两端交换。
  static Map<String, dynamic>? _ports(String value) {
    int? port(String text) {
      final digits = text.replaceAll(RegExp(r'^[\[ \]]+|[\[ \]]+$'), '');
      final number = RegExp(r'^\d+$').hasMatch(digits) ? int.tryParse(digits) : null;
      return number != null && number <= 65535 ? number : null;
    }

    final ports = <int>[], ranges = <String>[];
    for (final part in value.split('/')) {
      if (part.trim().isEmpty) continue;
      final ends = part.split('-');
      final from = port(ends.first), to = port(ends.last);
      if (from == null || to == null || ends.length > 2) return null;
      ends.length == 1 ? ports.add(from) : ranges.add(from > to ? '$to:$from' : '$from:$to');
    }
    if (ports.isEmpty && ranges.isEmpty) return null;
    return {if (ports.isNotEmpty) 'port': ports, if (ranges.isNotEmpty) 'port_range': ranges};
  }
}
