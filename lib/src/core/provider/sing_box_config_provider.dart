import 'dart:convert';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
// 旧拍平模型已删除，gen 生成模型经包级 barrel 导出，直接引入即可
import 'package:flutter_sing_box/flutter_sing_box.dart';
import 'package:yaml/yaml.dart';

import 'node_tags.dart';
import 'sing_box_legacy_upgrader.dart';

/// Builds a normalized [SingBox] config from raw subscription content.
class SingBoxConfigProvider {
  /// Parses [data] into a [SingBox] config.
  ///
  /// [data] may be a [Map], a JSON string, a YAML string, or a Base64 string.
  /// Throws an [Exception] if the content cannot be parsed.
  static Future<SingBox> provide(final dynamic data) async =>
      (await provideWithSkipped(data)).singBox;

  /// 同 [provide]，另外返回导入时跳过的节点（内核会拒收的节点，见 [OutboundValidator]）。
  ///
  /// 传了 [kernelInput]、而且当前平台能检查时，再用内核检查整份配置（见 [KernelCheck]）；
  /// 配置有错时抛 [ConfigRejectedException]。
  ///
  /// 更新订阅时，[selected] 传各分组现在选着的出站（分组标签 → 出站标签）：选着的要被跳过、
  /// 分组接下来会用直连的，抛 [SelectedNodeRejectedException]。
  static Future<({SingBox singBox, List<SkippedOutbound> skipped})> provideWithSkipped(
    final dynamic data, {
    final KernelInput? kernelInput,
    final Map<String, String> selected = const {},
  }) async {
    final List<SkippedOutbound> skipped = [];
    SingBox? singBox;
    Exception? exception;
    var canSkip = true;

    // 原生 sing-box 配置：先把旧版写法升级成当前内核认的写法。模型读得进时走主路径，在模型
    // 输出上去掉坏节点（订阅自己的分组、路由、DNS 原样保留）；读不进时整份交给回退路径，
    // 与改动前一样不跳过节点：回退路径会换掉路由、删掉只剩一个成员的分组，去掉坏节点后
    // 默认出站可能改成直连，交给内核判定
    Future<SingBox?> fromNative(Map<String, dynamic> raw) async {
      final config = SingBoxLegacyUpgrader.upgrade(raw);
      final SingBox parsed;
      try {
        parsed = SingBox.fromJson(config);
      } catch (e) {
        exception = e is Error ? Exception('Error: $e') : e as Exception;
        canSkip = false;
        return _fixSingBoxConfig(config, skipped, skipInvalid: false);
      }
      final json = jsonDecode(jsonEncode(parsed.toJson())) as Map<String, dynamic>;
      final cleaned = _dropInvalidOutbounds(json, skipped, selected: selected);
      return identical(cleaned, json) ? parsed : SingBox.fromJson(cleaned);
    }

    try {
      if (data is Map<String, dynamic>) {
        singBox = await fromNative(data);
      } else if (data is String) {
        // 开头的 BOM 会让 YAML 第一行多缩进一格
        final String text = data.startsWith('\uFEFF') ? data.substring(1) : data;
        final String content = text.trim();
        if (content.startsWith("{") && content.endsWith("}")) {
          // 可能是 json (sing-box) 格式
          singBox = await fromNative(jsonDecode(text));
        } else if (_looksLikeYaml(content)) {
          // 可能是 yaml 格式
          final YamlMap yamlMap = loadYaml(text);
          final (outbounds, dns) = ClashProvider.provide(yamlMap);
          final List<Map<String, dynamic>> outboundsMap = outbounds
              .map((element) => element.toJson())
              .toList();
          final Map<String, dynamic> singBoxMap = {
            "outbounds": outboundsMap,
            if (dns != null) "dns": dns.toJson(),
          };
          singBox = await _fixSingBoxConfig(singBoxMap, skipped);
        } else {
          // 可能是 base64 格式
          final outbounds = Base64Provider.provide(text);
          if (outbounds.isEmpty) {
            throw Exception("Invalid base64 string");
          }
          // 下面生成的两个分组和回退时补的 direct 要用这几个 tag
          NodeTags.uniquify(
            outbounds,
            reserved: {FlutterSingBoxConstants.defaultGroup, 'Auto', OutboundType.direct},
          );
          outbounds.insert(
            0,
            UrltestOutbound(tag: 'Auto')
              ..outbounds = outbounds.map((element) => element.tag).toList(),
          );
          outbounds.insert(
            0,
            SelectorOutbound(tag: FlutterSingBoxConstants.defaultGroup)
              ..outbounds = outbounds.map((element) => element.tag).toList(),
          );
          final List<Map<String, dynamic>> listMap = outbounds
              .map((element) => element.toJson())
              .toList();
          singBox = await _fixSingBoxConfig({"outbounds": listMap}, skipped);
        }
      }
    } catch (e) {
      exception = e is Error ? Exception('Error: $e') : e as Exception;
      debugPrint(e.toString());
    }
    if (singBox != null) {
      // 调试版导入即校验：三路格式（JSON/YAML/Base64）在此汇合，放行式记日志
      if (kDebugMode && debugValidateSchema) await validateOrLog(singBox);
      if (skipped.isNotEmpty) debugPrint('导入时跳过内核不认的节点: ${skipped.join('; ')}');
      if (kernelInput == null) return (singBox: singBox, skipped: skipped);
      return KernelCheck.run(
        singBox,
        skipped,
        kernelInput: kernelInput,
        drop: _dropFor(selected),
        canSkip: canSkip,
      );
    } else {
      singBox = throw exception ?? Exception("Invalid content");
    }
  }

  // 单独写成函数：闭包要送进 isolate，写在 provideWithSkipped 里会连它的局部变量一起带过去
  static DropOutbounds _dropFor(Map<String, String> selected) =>
      (config, skipped, {refused = const {}}) =>
          _dropInvalidOutbounds(config, skipped, refused: refused, selected: selected);

  /// 第一行，或跳过空行、注释和 `---` 之后的第一行，有冒号的当作 YAML；Base64 里没有冒号。
  static bool _looksLikeYaml(String content) {
    final lines = const LineSplitter().convert(content);
    bool isContent(String line) =>
        line.isNotEmpty && !line.startsWith('#') && !line.startsWith('---');
    return content.split('\n').first.contains(':') ||
        (lines.map((line) => line.trim()).where(isContent).firstOrNull ?? '').contains(':');
  }

  /// 调试版导入订阅时做不做 schema 校验，测试用。
  ///
  /// 正式版不做：结果只写调试日志，校验又在界面线程上运行，5,000 个节点要停几百毫秒。
  @visibleForTesting
  static bool debugValidateSchema = true;

  /// 调试版导入订阅后对生成的配置做 schema 校验，问题只记日志、不阻断导入。
  ///
  /// 故意放行而非报错：schema 的 additionalProperties 很严格，订阅携带
  /// 新版内核字段或订阅商私有扩展字段时会被判不合法，而内核本身宽容
  /// 忽略这些字段——校验的价值在于暴露结构问题，不应挡住现在能用的
  /// 订阅。校验器自身故障（asset 加载失败等）同样只记日志跳过。
  ///
  /// [validatorSource] 仅供测试注入校验器构建方式。
  @visibleForTesting
  static Future<void> validateOrLog(
    SingBox singBox, {
    Future<SingBoxSchemaValidator> Function()? validatorSource,
  }) async {
    try {
      final validator = await (validatorSource?.call() ?? SingBoxSchemaValidator.instance());
      final config = singBox.toJson();
      final errors = validator.validateSync(config);
      if (errors.isNotEmpty) {
        // 节点多的订阅错误可能成片，截断输出避免刷屏
        const maxShown = 10;
        debugPrint(
          '订阅配置未通过 sing-box schema 校验'
          '（共 ${errors.length} 处，仅记录不阻断）:',
        );
        for (final error in errors.take(maxShown)) {
          debugPrint('  ${error.toErrorString()}');
          // oneOf/anyOf 汇总错误只有一句 "matched 0"，附二次诊断展开原因
          for (final line in validator.diagnoseCombinatorError(config, error)) {
            debugPrint('      ↳ $line');
          }
        }
        if (errors.length > maxShown) {
          debugPrint('  ...其余 ${errors.length - maxShown} 处略');
        }
      }
    } catch (e) {
      debugPrint('schema 校验器不可用，跳过校验: $e');
    }
  }

  /// DNS 规则（含逻辑规则的子规则）引用到的规则集标签。
  static Iterable<String> _referencedRuleSets(dynamic rule) sync* {
    if (rule is! Map) return;
    final ruleSet = rule['rule_set'];
    if (ruleSet is String) yield ruleSet;
    if (ruleSet is List) yield* ruleSet.whereType<String>();
    final subRules = rule['rules'];
    if (subRules is List) {
      for (final subRule in subRules) {
        yield* _referencedRuleSets(subRule);
      }
    }
  }

  /// 主路径（订阅自带完整的 sing-box 配置）：去掉内核会拒收的节点，订阅自己的分组、
  /// 路由、DNS 原样保留（不换成模板）。
  ///
  /// 只处理「坏节点只出现在分组成员里」的情况，不替订阅另选出站：
  /// - 一并去掉：经被去掉的节点转发（detour）的节点与 endpoint；去掉坏节点后不再有能走
  ///   代理的成员的分组（原本就只有直连的分组不算）；成员全被去掉的分组。分组成员里去掉它们。
  /// - 导入失败（报错写明节点、原因和引用位置）：被去掉的出站还被分组成员以外的地方引用
  ///   （route.final、路由规则的 outbound，以及任意位置的 detour / external_ui_download_detour，
  ///   入站自己的 detour 和 services 里指向同名入站的 detour 除外）；selector 的默认选中项
  ///   （default，没写或为空时是第一个成员）被去掉而剩下的第一个成员默认不走代理；没写
  ///   route.final 时第一个出站（内核的默认出站）被去掉而新的第一个出站默认不走代理；能走
  ///   代理的出站全被去掉。这些情况下留下来的配置会把原来经代理的流量改走直连，或指向
  ///   不存在的出站。「默认不走代理」对 selector 沿它的默认项往下看（成环也算），对 urltest
  ///   看有没有能走代理的成员（按测速选，不看默认项）。
  /// - 没有标签（tag 缺失或为空串）的项没法去掉：本该一并去掉的（经被去掉的出站转发、
  ///   分组去掉成员后不再能走代理或成员全被去掉）改为导入失败，报错用 outbounds[下标] /
  ///   endpoints[下标] 指明位置；没有标签的 selector 的默认项按同样规则检查。
  ///
  /// 没有标签的坏节点本身不处理，交给内核判定。
  ///
  /// [refused] 是内核检查指明的坏节点（标签 → 原因），和按规则查出的一样处理。
  ///
  /// [selected] 是各分组现在选着的出站，见 [provideWithSkipped]。内核记着用户选的，选着的不在了
  /// 就用默认项；默认项不走代理时流量会改走直连。
  static Map<String, dynamic> _dropInvalidOutbounds(
    Map<String, dynamic> config,
    List<SkippedOutbound> skipped, {
    Map<String, String> refused = const {},
    Map<String, String> selected = const {},
  }) {
    final outbounds = config['outbounds'];
    if (outbounds is! List) return config;
    bool hasTag(Object? item) =>
        item is Map && item['tag'] is String && (item['tag'] as String).isNotEmpty;
    final Map<String, String> reasons = {};
    for (final outbound in outbounds) {
      if (!hasTag(outbound)) continue;
      final reason =
          OutboundValidator.rejectReason(outbound as Map<String, dynamic>) ??
          refused[outbound['tag']];
      if (reason != null) {
        reasons[outbound['tag']] = reason;
        skipped.add(
          SkippedOutbound(tag: outbound['tag'], type: '${outbound['type']}', reason: reason),
        );
      }
    }
    if (reasons.isEmpty) return config;

    final copy = jsonDecode(jsonEncode(config)) as Map<String, dynamic>;
    final List<dynamic> copyOutbounds = copy['outbounds'];
    final List<dynamic> copyEndpoints = copy['endpoints'] is List ? copy['endpoints'] : [];
    final byTag = {
      for (final item in [...copyOutbounds, ...copyEndpoints])
        if (hasTag(item)) (item as Map)['tag'] as String: item,
    };
    const groupTypes = {'selector', 'urltest'};
    const nonProxyTypes = {'direct', 'block', 'dns'};
    // 去掉的出站 → 原因（分组写成「它的成员里有哪个坏节点」）
    final Map<String, String> dropped = {};
    String describe(String tag) => '$tag: ${dropped[tag]}';
    bool isDropped(Object? item) => hasTag(item) && dropped.containsKey((item as Map)['tag']);
    // 报错里指明出站：有标签写标签，没有标签写所在列表和下标
    String label(Object? item, String list, int index) =>
        hasTag(item) ? (item as Map)['tag'] : '$list[$index]';
    // 非分组项能走代理：type 是非空字符串，且不是直连、拦截、DNS
    bool isProxyType(Object? type) =>
        type is String &&
        type.isNotEmpty &&
        !groupTypes.contains(type) &&
        !nonProxyTypes.contains(type);

    // 能走代理：分组看清理后的成员（visiting 按分组本身防环），找不到的标签按能走代理算
    bool itemIsProxy(Map item, Set<Object?> visiting) {
      if (!groupTypes.contains(item['type'])) return isProxyType(item['type']);
      if (!visiting.add(item)) return false;
      final members = item['outbounds'];
      return members is List &&
          members.any((member) {
            if (dropped.containsKey(member)) return false;
            final memberItem = byTag[member];
            return memberItem is! Map || itemIsProxy(memberItem, visiting);
          });
    }

    bool isProxy(Object? tag) {
      if (dropped.containsKey(tag)) return false;
      final item = byTag[tag];
      return item is! Map || itemIsProxy(item, {});
    }

    // 默认选中的出站能不能走代理：selector 沿默认项（default，没写、为空或被去掉时是清理后的
    // 第一个成员）往下找，成环按不能算；其余按 itemIsProxy（urltest 按测速选，不看默认项）。
    // chosen 是用户在各分组选着的，还在的话先用它，和内核一样
    bool itemDefaultIsProxy(
      Map item,
      Set<Object?> visiting, {
      Map<String, String> chosen = const {},
    }) {
      if (item['type'] != 'selector') return itemIsProxy(item, {});
      if (!visiting.add(item)) return false;
      final members = item['outbounds'];
      final defaultTag = item['default'];
      final chosenTag = chosen[item['tag']];
      final selected =
          members is List && members.contains(chosenTag) && !dropped.containsKey(chosenTag)
          ? chosenTag
          : defaultTag is String && defaultTag.isNotEmpty && !dropped.containsKey(defaultTag)
          ? defaultTag
          : (members is List
                ? members.where((member) => !dropped.containsKey(member)).firstOrNull
                : null);
      if (selected == null || dropped.containsKey(selected)) return false;
      final selectedItem = byTag[selected];
      return selectedItem is! Map || itemDefaultIsProxy(selectedItem, visiting, chosen: chosen);
    }

    // 分组原本能不能走代理（按分组本身记，没有标签的分组也在内）
    final Map<Object?, bool> originallyProxy = {
      for (final item in copyOutbounds)
        if (item is Map && groupTypes.contains(item['type'])) item: itemIsProxy(item, {}),
    };
    // 用户选过的 selector 里，去掉之前走代理的
    final Set<Object?> proxiedBefore = {
      for (final item in copyOutbounds)
        if (item is Map &&
            item['type'] == 'selector' &&
            selected.containsKey(item['tag']) &&
            itemDefaultIsProxy(item, {}, chosen: selected))
          item,
    };
    dropped.addAll(reasons);

    // 分组该不该一并去掉：原本能走代理、去掉成员后不能了，或成员全被去掉
    bool groupLost(Map item) {
      final members = item['outbounds'];
      return (originallyProxy[item] == true && !itemIsProxy(item, {})) ||
          (members is List && members.isNotEmpty && members.every(dropped.containsKey));
    }

    // 导致分组不再能走代理的成员：被去掉的，以及原本能走代理、现在不能的成员分组（与排列顺序无关）
    String lostMembers(Map item) => (item['outbounds'] as List)
        .where(
          (member) =>
              dropped.containsKey(member) ||
              (originallyProxy[byTag[member]] == true && !isProxy(member)),
        )
        .join(', ');

    // 不动点：经被去掉的出站转发的节点、去掉成员后不再能走代理或成员全被去掉的分组一并去掉
    var changed = true;
    while (changed) {
      changed = false;
      for (final MapEntry(key: tag, value: item) in byTag.entries) {
        if (dropped.containsKey(tag)) continue;
        final detour = item['detour'];
        if (detour is String && dropped.containsKey(detour)) {
          dropped[tag] = 'detour outbound skipped: ${describe(detour)}';
          skipped.add(
            SkippedOutbound(
              tag: tag,
              type: '${item['type']}',
              reason: 'detour outbound skipped: $detour',
            ),
          );
          changed = true;
        } else if (groupTypes.contains(item['type']) && groupLost(item)) {
          dropped[tag] = 'no usable member left after skipping ${lostMembers(item)}';
          changed = true;
        }
      }
    }

    Never fail(String message) => _cannotSkip(message, skipped);

    // 没有标签的项：本该一并去掉的改为导入失败
    for (final (list, entries) in [('outbounds', copyOutbounds), ('endpoints', copyEndpoints)]) {
      for (final (index, item) in entries.indexed) {
        if (item is! Map || hasTag(item)) continue;
        final detour = item['detour'];
        if (detour is String && dropped.containsKey(detour)) {
          fail('$list[$index] has detour outbound skipped: ${describe(detour)}');
        }
        if (groupTypes.contains(item['type']) && groupLost(item)) {
          fail('$list[$index] has no usable member left after skipping ${lostMembers(item)}');
        }
      }
    }

    // 分组成员以外的引用：route.final、路由规则的 outbound，以及配置里任意位置（去掉的出站除外）
    // 的 detour / external_ui_download_detour。入站自己的 detour 指向入站，不算；services 里值同时
    // 是某个入站标签的 detour 也不算（部分服务的 detour 指向入站）
    final route = copy['route'];
    final inboundTags = {
      for (final item in copy['inbounds'] is List ? copy['inbounds'] as List : const [])
        if (hasTag(item)) (item as Map)['tag'],
    };
    void checkReference(String where, Object? tag) {
      if (dropped.containsKey(tag)) fail('$where references ${describe(tag as String)}');
    }

    void walk(Object? node, String path) {
      if (node is List) {
        for (final (index, child) in node.indexed) {
          if ((path == 'outbounds' || path == 'endpoints') && isDropped(child)) continue;
          walk(child, '$path[$index]');
        }
      } else if (node is Map) {
        for (final MapEntry(:key, :value) in node.entries) {
          final where = path.isEmpty ? '$key' : '$path.$key';
          if ((key == 'detour' && !RegExp(r'^inbounds\[\d+\]$').hasMatch(path)) ||
              key == 'external_ui_download_detour') {
            if (!(key == 'detour' && path.startsWith('services[') && inboundTags.contains(value))) {
              checkReference(where, value);
            }
          } else {
            walk(value, where);
          }
        }
      }
    }

    checkReference('route.final', route is Map ? route['final'] : null);
    if (route is Map && route['rules'] is List) {
      for (final (index, rule) in (route['rules'] as List).indexed) {
        if (rule is Map) checkReference('route.rules[$index].outbound', rule['outbound']);
      }
    }
    walk(copy, '');

    // selector 的默认选中项（没有标签的 selector 也在内）
    for (final (index, item) in copyOutbounds.indexed) {
      if (item is! Map || item['type'] != 'selector' || isDropped(item)) continue;
      final members = item['outbounds'];
      if (members is! List) continue;
      final defaultTag = item['default'];
      final selected = defaultTag is String && defaultTag.isNotEmpty
          ? defaultTag
          : members.firstOrNull;
      if (!dropped.containsKey(selected)) continue;
      if (!itemDefaultIsProxy(item, {})) {
        final next = members.where((member) => !dropped.containsKey(member)).firstOrNull;
        fail(
          'default of selector ${label(item, 'outbounds', index)} is ${describe(selected)}'
          '${next == null ? '' : ', and the next member $next does not use a proxy by default'}',
        );
      }
      item.remove('default');
    }

    // 没写 route.final 时内核用第一个出站
    final finalTag = route is Map ? route['final'] : null;
    if ((finalTag is! String || finalTag.isEmpty) &&
        hasTag(copyOutbounds.firstOrNull) &&
        dropped.containsKey(copyOutbounds.first['tag'])) {
      final index = copyOutbounds.indexWhere((item) => !isDropped(item));
      final first = index < 0 ? null : copyOutbounds[index];
      if (first is! Map || !itemDefaultIsProxy(first, {})) {
        fail(
          'route.final (default: first outbound) is ${describe(copyOutbounds.first['tag'])}'
          '${first == null ? '' : ', and the next outbound ${label(first, 'outbounds', index)} does not use a proxy by default'}',
        );
      }
    }

    final anyProxyLeft = [
      ...copyOutbounds,
      ...copyEndpoints,
    ].any((item) => item is Map && isProxyType(item['type']) && !isDropped(item));
    if (!anyProxyLeft) fail('no usable proxy outbound left');

    // 放在最后：只有换选别的节点就能解决时才报这个。选着的也可能是上一次调用去掉的，
    // 这时它不在 dropped 里，在传进来的 skipped 里
    for (final item in copyOutbounds) {
      if (item is! Map || item['type'] != 'selector' || isDropped(item)) continue;
      final current = selected[item['tag']];
      if (proxiedBefore.contains(item) &&
          (dropped.containsKey(current) || skipped.any((s) => s.tag == current)) &&
          !itemDefaultIsProxy(item, {}, chosen: selected)) {
        throw SelectedNodeRejectedException(item['tag'] as String);
      }
    }

    copyOutbounds.removeWhere(isDropped);
    copyEndpoints.removeWhere(isDropped);
    for (final item in copyOutbounds) {
      final members = item is Map ? item['outbounds'] : null;
      if (members is List) members.removeWhere(dropped.containsKey);
    }
    return copy;
  }

  static Future<SingBox?> _fixSingBoxConfig(
    Map<String, dynamic> data,
    List<SkippedOutbound> skipped, {
    bool skipInvalid = true,
  }) async {
    final defaultConfig = await rootBundle.loadString(FlutterSingBoxConstants.templateConfig);
    final jsonConfig = jsonDecode(defaultConfig);
    final defaultSingBox = SingBox.fromJson(jsonConfig);
    // 内置远程规则集本地兜底（clash_sing_app#27）：模板里的 geoip-cn /
    // geosite-cn 无缓存时会被内核同步下载，失败则整份配置起不来。
    // 这里给可识别的官方规则集写上本地 initial_path；失败静默跳过。
    await RuleSetAssets.applyInitialPaths(defaultSingBox);
    final dns = data['dns'];
    if (dns is Map) {
      // servers 和 rules 都可以不写
      final List<DNSServer> subscriptionServers = (dns['servers'] as List<dynamic>? ?? [])
          .map((e) => DNSServer.fromJson(e as Map<String, dynamic>))
          .toList();
      // 与模板按 tag 合并去重，订阅同名时顶替模板项（即 sing-box 1.14.2
      // “后加覆盖前一个”的历史行为）：1.14.3 起内核对重名 tag 直接报
      // duplicate DNS server tag，不去重会让整份配置起不来。
      defaultSingBox.dns.servers = <String, DNSServer>{
        for (final server in [...?defaultSingBox.dns.servers, ...subscriptionServers])
          server.tag: server,
      }.values.toList();
      // 内核只允许一个 fakeip，多了拒收整份配置：订阅自己有时去掉模板的，模板规则改指订阅的
      final own = subscriptionServers.whereType<FakeipDNSServer>().firstOrNull;
      final builtIn = defaultSingBox.dns.servers!
          .whereType<FakeipDNSServer>()
          .where((server) => !subscriptionServers.contains(server))
          .firstOrNull;
      if (own != null && builtIn != null) {
        defaultSingBox.dns.servers!.remove(builtIn);
        for (final rule in defaultSingBox.dns.rules ?? <DNSRule>[]) {
          if (rule.server == builtIn.tag) rule.server = own.tag;
        }
      }
      // 回退路径用模板的 route，订阅自己定义的规则集不会带过来：引用了模板里
      // 没有的规则集的 DNS 规则不并入，否则内核报 rule-set not found 拒收整份配置
      final ruleSetTags = {...?defaultSingBox.route.ruleSet?.map((ruleSet) => ruleSet.tag)};
      (defaultSingBox.dns.rules ??= []).insertAll(
        0,
        (dns['rules'] as List<dynamic>? ?? [])
            .where((e) => _referencedRuleSets(e).every(ruleSetTags.contains))
            .map((e) => DNSRule.fromJson(e as Map<String, dynamic>))
            .toList(),
      );
    }
    // 回退路径用模板的 route；订阅的 route 里指定了默认域名解析器（例如旧写法
    // outbound: any 的 DNS 规则迁移得到的），且它指向的服务器在合并后存在时，
    // 用它顶替模板的值。指向不存在的服务器时保留模板的值，避免内核报找不到服务器
    final route = data['route'];
    final resolver = route is Map ? route['default_domain_resolver'] : null;
    final resolverServer = resolver is Map ? resolver['server'] : resolver;
    if (resolverServer is String &&
        (defaultSingBox.dns.servers ?? []).any((server) => server.tag == resolverServer)) {
      defaultSingBox.route.defaultDomainResolver = resolver;
    }

    final List<String> errorTags = [];
    List<dynamic> outbounds = data['outbounds'];
    for (var outbound in outbounds) {
      Outbound? sbOutbound;
      try {
        // 以 gen 注册表 kOutboundTypeNames（与 OutboundType 常量表经对齐测试
        // 锁定同步）为放行依据：已建模类型全量放行，未建模类型仍静默丢弃
        // （不透传 UnknownOutbound 进配置）；block 已被 sing-box 废弃，显式排除
        final type = outbound['type'];
        if (type is String && type != OutboundType.block && kOutboundTypeNames.contains(type)) {
          // 内核会拒收的节点跳过：留着会让整份配置起不来
          final reason = skipInvalid ? OutboundValidator.rejectReason(outbound) : null;
          if (reason == null) {
            sbOutbound = Outbound.fromJson(outbound);
          } else {
            errorTags.add(outbound['tag']);
            skipped.add(SkippedOutbound(tag: outbound['tag'], type: type, reason: reason));
          }
        }
      } catch (e) {
        errorTags.add(outbound["tag"]);
      }
      if (sbOutbound != null) {
        defaultSingBox.outbounds.add(sbOutbound);
      }
    }
    final allTags = defaultSingBox.outbounds.map((outbound) => outbound.tag).toList();
    final knownTags = allTags.toSet();
    final groups = defaultSingBox.outbounds.takeWhile(_isGroupOutbound).toList();
    for (var group in groups) {
      if (group is SelectorOutbound) {
        final defaultTag = group.default_;
        if (defaultTag?.isNotEmpty == true && errorTags.contains(defaultTag)) {
          // 移除错误的 默认 tag
          group.default_ = null;
        }
      }
      final members = _groupMembers(group);
      members?.removeWhere((tag) => !knownTags.contains(tag));
    }
    // 按原来的规则删组：没有成员或只剩一个成员的组都删。按这个规则删完后
    // 既没有 route.final 指向的出站、也没有 selector 时（例如只有一个节点的
    // 订阅），后面 [_fixOutboundInRoute] 找不到默认出站（Clash、Base64 订阅改为
    // 补一个默认分组；补不出时报错：节点全被跳过时写明跳过的节点，否则报
    // Bad state: No element），这时改为只删
    // [_isRemovableGroup] 判定的组：sing-box 接受只有一个成员的 selector /
    // urltest，留下的组也是补出的默认分组的成员。只在这种情况下放宽，原来能
    // 导入的订阅删组结果不变
    bool removableByOldRule(Outbound group, List<String> members) => members.length <= 1;
    final removedByOldRule = _groupsRemovedBy(groups, removableByOldRule);
    final oldRuleImports = defaultSingBox.outbounds.any(
      (outbound) =>
          !removedByOldRule.contains(outbound.tag) &&
          (outbound is SelectorOutbound || outbound.tag == defaultSingBox.route.final_),
    );
    final bool Function(Outbound, List<String>) removable = oldRuleImports
        ? removableByOldRule
        : (group, members) => _isRemovableGroup(group, members, defaultSingBox.outbounds);
    final List<String> emptyGroups = [
      for (final group in groups)
        if (_groupMembers(group) case final members? when removable(group, members)) group.tag,
    ];
    if (emptyGroups.isNotEmpty) {
      _removeEmptyGroup(
        emptyGroups: emptyGroups,
        allGroups: groups,
        singBox: defaultSingBox,
        removable: removable,
      );
    }
    // 默认成员被删（空组、被丢弃的出站）后不再指向它：内核 check 不查，
    // 启动时报 default outbound not found
    for (final group in groups.whereType<SelectorOutbound>()) {
      if (group.default_ != null && !(group.outbounds?.contains(group.default_) ?? false)) {
        group.default_ = null;
      }
    }

    if (defaultSingBox.outbounds.indexWhere((outbound) => outbound.type == OutboundType.direct) ==
        -1) {
      // 查找最后一个 group 的索引
      final index = defaultSingBox.outbounds.lastIndexWhere(_isGroupOutbound);
      final directOutbound = DirectOutbound(tag: OutboundType.direct);
      defaultSingBox.outbounds.insert(index + 1, directOutbound);
    }
    // 删组按标签删，同名的出站会一起被删掉（例如与空分组同名的节点），之后
    // 再查重复就看不到了；删组之前标签已有重复时不补默认分组，照旧报错
    final hasDuplicateTags = knownTags.length != allTags.length;
    _fixOutboundInRoute(defaultSingBox, skipped, insertSelector: skipInvalid && !hasDuplicateTags);
    _fixDnsServerDetour(defaultSingBox);
    return defaultSingBox;
  }

  /// 原来的规则一个 selector 都留不下时要删的组：没有成员的组。只剩一个
  /// 成员的组保留，只有一个节点的订阅靠它导入；以下两种仍删：唯一成员是
  /// 直连出站（保留的话默认出站可能落到这个组上，原本走代理的流量变成
  /// 直连），组名是 direct（和回退时补进来的 direct 出站撞名）。
  static bool _isRemovableGroup(Outbound group, List<String> members, List<Outbound> outbounds) {
    if (members.isEmpty) return true;
    if (members.length > 1) return false;
    return group.tag == OutboundType.direct ||
        outbounds.any((outbound) => outbound.tag == members.single && outbound is DirectOutbound);
  }

  /// 按 [removable] 反复判定（删掉的组从其他组的成员里去掉后再判定），
  /// 返回会被删的组，结果和 [_removeEmptyGroup] 一致。只读，不改 [groups]。
  static Set<String> _groupsRemovedBy(
    List<Outbound> groups,
    bool Function(Outbound group, List<String> members) removable,
  ) {
    final removed = <String>{};
    var changed = true;
    while (changed) {
      changed = false;
      for (final group in groups) {
        final members = _groupMembers(group);
        if (members == null || removed.contains(group.tag)) continue;
        if (removable(group, members.where((tag) => !removed.contains(tag)).toList())) {
          removed.add(group.tag);
          changed = true;
        }
      }
    }
    return removed;
  }

  /// 删除空代理组
  static void _removeEmptyGroup({
    required List<String> emptyGroups,
    required List<Outbound> allGroups,
    required SingBox singBox,
    required bool Function(Outbound group, List<String> members) removable,
  }) {
    final List<String> tempEmptyGroups = [];
    allGroups.removeWhere((group) => emptyGroups.contains(group.tag));
    singBox.outbounds.removeWhere((group) => emptyGroups.contains(group.tag));
    for (var group in allGroups) {
      final members = _groupMembers(group);
      members?.removeWhere((tag) => emptyGroups.contains(tag));
      if (members != null && removable(group, members)) {
        tempEmptyGroups.add(group.tag);
      }
    }
    if (tempEmptyGroups.isNotEmpty) {
      emptyGroups.clear();
      emptyGroups.addAll(tempEmptyGroups);
      // 递归删除空代理组，直到没有空代理组为止
      _removeEmptyGroup(
        emptyGroups: emptyGroups,
        allGroups: allGroups,
        singBox: singBox,
        removable: removable,
      );
    }
  }

  /// 修复路由中的默认出站。节点全被跳过时导入失败，报错与主路径一致，写明跳过
  /// 的节点和原因：剩下的分组没有能走代理的成员，留下的配置内核拒收（空分组报
  /// missing tags）或只能直连。route.final 指向的出站不存在时改为第一个 selector；
  /// 没有 selector、[insertSelector] 为 true（Clash、Base64 订阅）时补一个默认分组；
  /// 补不出或不补时抛 `Bad state: No element`。
  static void _fixOutboundInRoute(
    SingBox singBox,
    List<SkippedOutbound> skipped, {
    required bool insertSelector,
  }) {
    if (skipped.isNotEmpty && !singBox.outbounds.any(_isProxyNode)) {
      _cannotSkip('no usable proxy outbound left', skipped);
    }
    List<String> tags = singBox.outbounds.map((element) => element.tag).toList();
    if (!tags.contains(singBox.route.final_)) {
      final selector = singBox.outbounds
          .where((element) => element.type == OutboundType.selector)
          .firstOrNull;
      final firstOutbound =
          selector ??
          (insertSelector ? _insertDefaultSelector(singBox) : null) ??
          (throw StateError('No element'));
      singBox.route.final_ = firstOutbound.tag;
    }
    for (var routeRule in singBox.route.rules ?? []) {
      if (routeRule.outbound?.isNotEmpty ?? false) {
        if (routeRule.outbound != OutboundType.direct &&
            routeRule.outbound != singBox.route.final_) {
          routeRule.outbound = singBox.route.final_;
        }
      }
    }
  }

  /// 订阅没有 select 分组（例如 Clash 订阅只有 url-test 分组、只有 sing-box 没有
  /// 对应类型的分组，或没写分组）时，补一个 selector 放在最前面当默认出站，与
  /// Base64 订阅生成的分组同名。成员是剩下的分组和节点（直连除外），按原来的
  /// 顺序：分组在前，默认选中订阅的第一个分组，节点也能手动选。以下情况补出的
  /// 配置内核会拒收、或默认出站可能落到直连上，不补，返回 null：没有成员；名字
  /// 已被占用；有空字符串标签；出站标签有重复；有 url-test 分组没有成员，或
  /// 成员不是现存的节点（不存在、是分组、是直连或拦截）。
  static SelectorOutbound? _insertDefaultSelector(SingBox singBox) {
    const tag = FlutterSingBoxConstants.defaultGroup;
    final tags = singBox.outbounds.map((outbound) => outbound.tag).toList();
    if (tags.contains(tag) || tags.contains('') || tags.toSet().length != tags.length) return null;
    final proxyNodes = {
      for (final outbound in singBox.outbounds)
        if (_isProxyNode(outbound)) outbound.tag,
    };
    final urltestValid = singBox.outbounds.whereType<UrltestOutbound>().every(
      (group) => group.outbounds?.isNotEmpty == true && group.outbounds!.every(proxyNodes.contains),
    );
    if (!urltestValid) return null;
    final members = [
      for (final outbound in singBox.outbounds)
        if (outbound.type == OutboundType.urltest || _isProxyNode(outbound)) outbound.tag,
    ];
    if (members.isEmpty) return null;
    final selector = SelectorOutbound(tag: tag)..outbounds = members;
    singBox.outbounds.insert(0, selector);
    return selector;
  }

  /// 能走代理的节点：不是分组，也不是直连、拦截。
  static bool _isProxyNode(Outbound outbound) => !const {
    OutboundType.selector,
    OutboundType.urltest,
    OutboundType.direct,
    OutboundType.block,
  }.contains(outbound.type);

  /// 坏节点没法跳过时导入失败，报错写明原因和跳过的节点（「节点 (类型): 原因」，
  /// 用分号隔开）。
  static Never _cannotSkip(String message, List<SkippedOutbound> skipped) =>
      throw Exception('Invalid nodes cannot be skipped: $message (skipped: ${skipped.join('; ')})');

  /// 修正 DNS 服务器的 detour：删组后订阅原文写的、或升级器补写的 detour 可能
  /// 指向已不存在的出站，内核启动时报 outbound detour not found。与路由规则的
  /// 处理一致，改为修正后的 route.final；route.final 是空 direct 时去掉 detour
  /// （内核对指向空 direct 的 detour 报错，不写 detour 就是直连）。detour 指向的
  /// 出站存在、但是空 direct（例如订阅没有 direct，回退时补进来的那个）时同样去掉。
  static void _fixDnsServerDetour(SingBox singBox) {
    final byTag = {for (final outbound in singBox.outbounds) outbound.tag: outbound};
    bool isEmptyDirect(Outbound? outbound) =>
        outbound != null && SingBoxLegacyUpgrader.isEmptyDirect(outbound.toJson());
    final finalTag = singBox.route.final_;
    final dropDetour = isEmptyDirect(byTag[finalTag]);
    singBox.dns.servers = singBox.dns.servers?.map((server) {
      final json = server.toJson();
      final detour = json['detour'];
      if (detour is! String || detour.isEmpty) return server;
      if (byTag.containsKey(detour)) {
        if (!isEmptyDirect(byTag[detour])) return server;
        json.remove('detour');
        return DNSServer.fromJson(json);
      }
      if (dropDetour) {
        json.remove('detour');
      } else {
        json['detour'] = finalTag;
      }
      return DNSServer.fromJson(json);
    }).toList();
  }

  /// 组出站（selector/urltest）的成员列表；判别基类未收敛 outbounds 字段，
  /// 经模式收窄读取，非组出站返回 null。
  static List<String>? _groupMembers(Outbound outbound) => switch (outbound) {
    SelectorOutbound(:final outbounds) => outbounds,
    UrltestOutbound(:final outbounds) => outbounds,
    _ => null,
  };

  /// 是否为带非空成员列表的组出站。
  static bool _isGroupOutbound(Outbound outbound) => _groupMembers(outbound)?.isNotEmpty == true;
}
