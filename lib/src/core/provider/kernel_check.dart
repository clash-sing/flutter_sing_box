import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_sing_box/flutter_sing_box.dart';

import '../../../flutter_sing_box_platform_interface.dart';

/// 把插件产出的配置换成最后交给内核的样子。
///
/// 在 isolate 里调用：只能是同步函数，要用的数据事先放进闭包。入参是一份副本，可以直接改。
/// 已有的出站只能原位替换，不能增删或换顺序（可以在末尾追加）：内核报错只给出站的下标。
typedef KernelInput = Map<String, dynamic> Function(Map<String, dynamic> config);

/// 内核检查一份配置的结果。
sealed class ConfigCheckResult {
  const ConfigCheckResult();
}

/// 内核接受这份配置。
class ConfigCheckPassed extends ConfigCheckResult {
  /// 构造「通过」。
  const ConfigCheckPassed();
}

/// 内核拒收这份配置。
class ConfigCheckRefused extends ConfigCheckResult {
  /// 内核的报错原文。可能带出订阅内容和本机文件内容，不能显示，也不能写日志。
  final String error;

  /// 构造「拒收」。
  const ConfigCheckRefused(this.error);
}

/// 检查没有做完（超时、检查进程退出、程序不在等），不能说明配置有没有错。
class ConfigCheckIncomplete extends ConfigCheckResult {
  /// 原因，写日志用，不含订阅内容。
  final String reason;

  /// 构造「没有做完」。
  const ConfigCheckIncomplete(this.reason);
}

/// 内核拒收订阅的配置，而且没法靠跳过坏节点解决。不带内核的报错原文和节点名。
class ConfigRejectedException implements Exception {
  /// 构造异常。
  const ConfigRejectedException();

  @override
  String toString() => 'The subscription config is rejected by the kernel';
}

/// 用户在某个分组里选着的节点要被跳过，分组接下来会用直连。换选别的节点以后就能更新。
class SelectedNodeRejectedException extends ConfigRejectedException {
  /// 构造异常。
  const SelectedNodeRejectedException(this.group);

  /// 选着这个节点的分组的标签。
  final String group;

  @override
  String toString() => 'The selected node is rejected by the kernel';
}

/// 去掉 [refused] 指明的节点（标签 → 原因），返回新的配置，并把去掉的节点记进 [skipped]。
/// 没法去掉时抛异常。
typedef DropOutbounds =
    Map<String, dynamic> Function(
      Map<String, dynamic> config,
      List<SkippedOutbound> skipped, {
      Map<String, String> refused,
    });

typedef _Skipped = List<SkippedOutbound>;

/// 待检查的一份配置：[config] 是插件产出的，[bytes] 是交给内核的；不能检查时 [bytes] 为空，
/// [notChecked] 写原因。
typedef _Candidate = ({
  Map<String, dynamic> config,
  _Skipped skipped,
  Uint8List? bytes,
  String digest,
  String notChecked,
});

/// 保存订阅之前用内核检查整份配置。
///
/// - 内核指明某个代理节点有错：去掉它再查，和导入时跳过节点一样处理。
/// - 错在别处，或去掉后流量可能改走直连：抛 [ConfigRejectedException]。
/// - 检查没有做完：不拦导入，只去掉已经查出的坏节点。
class KernelCheck {
  KernelCheck._();

  /// 交给内核的配置超过这个大小时不检查。
  static const int maxBytes = 8 << 20;

  /// 一份订阅的全部检查合起来的时限，不含 [FlutterSingBoxPlatform.prepareCheck] 等的时间。
  static const Duration budget = Duration(seconds: 3);

  static const int _maxRuns = 10;
  static const int _maxDepth = 64;
  static const int _maxRegexes = 2000;
  static const int _maxEndpoints = 100;
  static const int _maxRemembered = 16;
  static const String _reason = 'rejected by the kernel config check';

  /// 检查过的配置 → 要去掉的节点。只在本次运行中有效。
  static final Map<String, Set<String>> _remembered = {};
  static Future<void> _tail = Future.value();

  /// 清掉记住的结果。
  @visibleForTesting
  static void resetForTest() => _remembered.clear();

  /// 检查 [singBox]，返回可以保存的配置和跳过的节点。[canSkip] 为 false 时不跳过节点。
  static Future<({SingBox singBox, List<SkippedOutbound> skipped})> run(
    SingBox singBox,
    List<SkippedOutbound> skipped, {
    required KernelInput kernelInput,
    required DropOutbounds drop,
    required bool canSkip,
  }) async {
    if (!FlutterSingBoxPlatform.instance.canCheckConfig) {
      return (singBox: singBox, skipped: skipped);
    }
    // 同一时间只查一份：每次检查都要占一份配置和内核的内存
    final previous = _tail;
    final done = Completer<void>();
    _tail = done.future;
    await previous;
    _Candidate? dropped;
    try {
      await _check(singBox, skipped, kernelInput, drop, canSkip, (rest) => dropped = rest);
    } on ConfigRejectedException {
      debugPrint('内核检查: 配置有错，不保存');
      rethrow;
    } on _Incomplete catch (e) {
      debugPrint('内核检查没有完成，照常保存: ${e.reason}');
    } catch (e) {
      // 只写类型：异常的文字里可能有订阅内容
      debugPrint('内核检查没有完成，照常保存: ${e.runtimeType}');
    } finally {
      done.complete();
    }
    final rest = dropped;
    if (rest == null) return (singBox: singBox, skipped: skipped);
    debugPrint('内核检查去掉了 ${rest.skipped.length - skipped.length} 个节点');
    return (singBox: SingBox.fromJson(rest.config), skipped: rest.skipped);
  }

  /// 每去掉一次坏节点，把剩下的那一份交给 [onDropped]；没有坏节点时不调用。
  static Future<void> _check(
    SingBox singBox,
    _Skipped skipped,
    KernelInput kernelInput,
    DropOutbounds drop,
    bool canSkip,
    void Function(_Candidate rest) onDropped,
  ) async {
    await FlutterSingBoxPlatform.instance.prepareCheck();
    final watch = Stopwatch()..start();
    final original = await _prepareModel(singBox, skipped, kernelInput);
    final remembered = _remembered[original.digest];
    if (remembered != null && (canSkip || remembered.isEmpty)) {
      if (remembered.isNotEmpty) onDropped(await _without(original, remembered, drop, kernelInput));
      return;
    }
    var candidate = original;
    final Set<String> bad = {};
    for (var i = 0; i < _maxRuns; i++) {
      final bytes = candidate.bytes;
      if (bytes == null) throw _Incomplete(candidate.notChecked);
      final left = budget - watch.elapsed;
      if (left <= Duration.zero) throw const _Incomplete('timeout');
      final result = await FlutterSingBoxPlatform.instance
          .checkConfig(bytes, timeout: left)
          // 平台层自己会按时限返回；这里防它漏掉回复，后面的导入会一直排队
          .timeout(
            left + const Duration(seconds: 1),
            onTimeout: () => const ConfigCheckIncomplete('no reply'),
          );
      switch (result) {
        case ConfigCheckPassed():
          if (_remembered.length >= _maxRemembered) _remembered.remove(_remembered.keys.first);
          _remembered[original.digest] = bad;
          return;
        case ConfigCheckIncomplete(:final reason):
          throw _Incomplete(reason);
        case ConfigCheckRefused(:final error):
          if (_libraryError.hasMatch(error)) throw const _Incomplete('cronet library not loaded');
          final found = canSkip ? await _findBad(candidate.config, error) : const <String>{};
          if (found.isEmpty) throw const ConfigRejectedException();
          bad.addAll(found);
          candidate = await _without(original, bad, drop, kernelInput);
          onDropped(candidate);
      }
    }
    throw const _Incomplete('too many bad nodes');
  }

  // 下面三个函数只把参数带进 isolate：闭包写在 _check 里会连它的全部局部变量一起带过去
  static Future<_Candidate> _prepareModel(SingBox singBox, _Skipped skipped, KernelInput input) =>
      Isolate.run(
        () => _prepare(
          jsonDecode(jsonEncode(singBox.toJson())) as Map<String, dynamic>,
          skipped,
          input,
        ),
      );

  static Future<Set<String>> _findBad(Map<String, dynamic> config, String error) =>
      Isolate.run(() => badOutbounds(config, error));

  static Future<_Candidate> _without(
    _Candidate original,
    Set<String> tags,
    DropOutbounds drop,
    KernelInput input,
  ) {
    final config = original.config;
    final skipped = original.skipped;
    return Isolate.run(() {
      final all = [...skipped];
      final Map<String, dynamic> rest;
      try {
        rest = drop(config, all, refused: {for (final tag in tags) tag: _reason});
      } on SelectedNodeRejectedException {
        rethrow;
      } on Exception {
        // 原异常带节点名
        throw const ConfigRejectedException();
      }
      return _prepare(rest, all, input);
    });
  }

  static _Candidate _prepare(Map<String, dynamic> config, _Skipped skipped, KernelInput input) {
    final kernelConfig = input(jsonDecode(jsonEncode(config)) as Map<String, dynamic>);
    final reason = _whyNotCheck(kernelConfig, 1) ?? _tooHeavy(kernelConfig);
    final bytes = reason == null ? utf8.encode(jsonEncode(kernelConfig)) : Uint8List(0);
    final tooBig = bytes.length > maxBytes;
    return (
      config: config,
      skipped: skipped,
      bytes: reason == null && !tooBig ? bytes : null,
      digest: '${sha256.convert(bytes)}',
      notChecked: reason ?? 'config too big',
    );
  }

  /// 不能检查的原因。内核检查时会打开配置里写的本机文件，报错里可能带出文件内容，路径是管道时
  /// 还会卡住；嵌套很深的规则要用几十秒。
  static String? _whyNotCheck(Object? node, int depth) {
    if (depth > _maxDepth) return 'nested too deep';
    if (node is List) {
      for (final child in node) {
        if (_whyNotCheck(child, depth + 1) case final reason?) return reason;
      }
    } else if (node is Map) {
      final type = node['type'];
      for (final MapEntry(:key, :value) in node.entries) {
        if (_isLocalFile(_foldKey('$key'), value, type)) return 'local file in config';
        if (_whyNotCheck(value, depth + 1) case final reason?) return reason;
      }
    }
    return null;
  }

  /// 几个字的正则、一个 WireGuard 端点，在内核里都能占到几十 KB 到 1 MB：不限个数的话，几百 KB 的配置
  /// 能让检查占用几 GB 内存。
  static String? _tooHeavy(Map<String, dynamic> config) {
    if (_endpoints(config).length > _maxEndpoints) return 'too many endpoints';
    return _regexes(config) > _maxRegexes ? 'too many regexes' : null;
  }

  static List<Object?> _endpoints(Map<String, dynamic> config) => [
    for (final MapEntry(:key, :value) in config.entries)
      if (_foldKey(key) == 'endpoints' && value is List) ...value,
  ];

  static int _regexes(Object? node) => switch (node) {
    List() => node.fold(0, (sum, child) => sum + _regexes(child)),
    Map() => node.entries.fold(
      0,
      (sum, e) =>
          sum +
          (_foldKey('${e.key}').endsWith('_regex')
              ? (e.value is List ? (e.value as List).length : 1)
              : _regexes(e.value)),
    ),
    _ => 0,
  };

  static bool _isLocalFile(String key, Object? value, Object? type) {
    final written = value is String && value.isNotEmpty || value is List && value.isNotEmpty;
    if (!written) return false;
    return switch (key) {
      // 要匹配的进程路径；插件自己写的规则集初始文件
      'process_path' || 'initial_path' => false,
      'external_ui' || 'directory' => true,
      'masquerade' => value is String && value.toLowerCase().startsWith('file:'),
      'path' => type == 'local' || type == 'hosts',
      _ => _localFileKey.hasMatch(key),
    };
  }

  static final _localFileKey = RegExp(r'_(path|directory|files?)$');

  /// 内核认键名不分大小写，`ſ` 当作 `s`，开尔文符号当作 `k`。
  static String _foldKey(String key) =>
      key.toLowerCase().replaceAll('\u017f', 's').replaceAll('\u212a', 'k');

  // 从开头匹配：后面的文字来自订阅，里面也可能出现 outbounds[0]
  static final _decodeError = RegExp(
    r'^(?:FATAL\[\d+\]\s*)?decode config(?: at [^:\s]+)?: outbounds\[(\d{1,9})\](?:\.([^\s.:\[\]]+)([^\s:]*))?: (unknown \S+ type: )?',
  );
  static final _initializeError = RegExp(
    // `default domain resolver` 是全局设置，写错时在第一个用域名的节点上报错
    r'^(?:FATAL\[\d+\]\s*)?initialize outbound\[(\d{1,9})\]: (?!default domain resolver )',
  );

  /// 电脑上加载不了 libcronet（比如被安全软件拦下）：报错写的是用它的节点，但节点没有错。
  static final _libraryError = RegExp(
    r'^(?:FATAL\[\d+\]\s*)?initialize outbound\[\d{1,9}\]: cronet: ',
  );

  /// 内核报错指明的坏节点，以及一定会报同样错的节点。报错不是说某个能去掉的代理节点时返回空集。
  @visibleForTesting
  static Set<String> badOutbounds(Map<String, dynamic> config, String error) {
    final decode = _decodeError.firstMatch(error);
    final index = int.tryParse((decode ?? _initializeError.firstMatch(error))?.group(1) ?? '');
    final outbounds = config['outbounds'];
    if (index == null || outbounds is! List || index >= outbounds.length) return const {};
    final bad = outbounds[index];
    if (!_isProxyNode(bad)) return const {};

    final tags = [
      for (final item in [...outbounds, ..._endpoints(config)]) item is Map ? item['tag'] : null,
    ];
    // 内核用下标给没有标签的出站起名，去掉前面的节点会让它换名字，引用它的地方就指到别处
    if (tags.any((tag) => tag is! String || tag.isEmpty)) return const {};
    // 按标签去掉，重名时会多去掉
    final counts = <Object?, int>{};
    for (final tag in tags) {
      counts[tag] = (counts[tag] ?? 0) + 1;
    }
    if (counts[bad['tag']] != 1) return const {};

    final field = decode?.group(2);
    final unknownType = decode?.group(3) == '' && decode?.group(4) != null;
    final key = _errorKey(bad, field, unknownType);
    return {
      bad['tag'] as String,
      for (final item in outbounds)
        if (_isProxyNode(item) &&
            counts[item['tag']] == 1 &&
            key != null &&
            _errorKey(item, field, unknownType) == key)
          item['tag'] as String,
    };
  }

  static bool _isProxyNode(Object? item) =>
      item is Map &&
      item['type'] is String &&
      !const {'', 'selector', 'urltest', 'direct', 'block', 'dns'}.contains(item['type']);

  /// 两个节点的这个值相同时，内核对它们报同样的错。[field] 是报错指明的字段：类型和这个字段的整个值都相同，
  /// 解码结果就相同；报错说的是不认识它的 `type` 时（[unknownType]），只看 `type`，
  /// 读不到时（例如键名写成 `Type`）仍比较整个值。
  /// 没有指明字段时比较整个节点，地址类的几项只看写没写、是不是 IP；写了 `spoof` 时内核会拿它和
  /// `server_name` 比，`server_name` 按原值比较。节点里找不到 [field] 时返回 null。
  static String? _errorKey(Map item, String? field, bool unknownType) {
    if (field != null) {
      if (!item.containsKey(field)) return null;
      final value = item[field];
      final typeOnly = unknownType && value is Map && value['type'] is String;
      return jsonEncode([item['type'], typeOnly ? value['type'] : value]);
    }
    String kind(Object? value) => switch (value) {
      null || '' || 0 => 'empty',
      String() when InternetAddress.tryParse(value) != null => 'ip',
      _ => 'set',
    };
    final tls = item['tls'];
    return jsonEncode({
      for (final MapEntry(:key, :value) in item.entries)
        if (key != 'tag') '$key': key == 'server' || key == 'server_port' ? kind(value) : value,
      if (tls is Map)
        'tls': {
          for (final MapEntry(:key, :value) in tls.entries)
            '$key': key == 'server_name' && tls['spoof'] == null ? kind(value) : value,
        },
    });
  }
}

class _Incomplete implements Exception {
  final String reason;
  const _Incomplete(this.reason);
}
