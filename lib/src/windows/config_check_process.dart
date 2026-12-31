import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:flutter_sing_box/flutter_sing_box.dart';

/// 运行 `sing-box check` 检查 [config]，不启动代理。[exe] 是内核的完整路径。
///
/// 以当前用户的权限运行，配置从标准输入传，不落盘。内核没有自己的时限，到 [timeout] 时结束它
/// （启动进程用掉的时间也算在内，没有剩余时间时不启动）；
/// 它不写任何东西，没有要收尾的状态。
Future<ConfigCheckResult> runConfigCheck(
  String exe,
  Uint8List config, {
  required Duration timeout,
}) async {
  if (timeout <= Duration.zero) return const ConfigCheckIncomplete('timeout');
  final watch = Stopwatch()..start();
  final process = await io.Process.start(exe, const ['check', '-c', 'stdin', '--disable-color']);
  var timedOut = false;
  final timer = Timer(timeout - watch.elapsed, () {
    timedOut = true;
    process.kill();
  });
  try {
    unawaited(process.stdout.drain<void>().catchError((_) {}));
    final errorOutput = _firstBytes(process.stderr);
    process.stdin.add(config);
    // 内核没读完就退出时这里报错，结果看退出码
    unawaited(process.stdin.close().catchError((_) {}));
    final exitCode = await process.exitCode;
    if (timedOut) return const ConfigCheckIncomplete('timeout');
    if (exitCode == 0) return const ConfigCheckPassed();
    // 拒收时退出码是 1，报错在 FATAL 开头的一行，前面可能有 WARN 行；内核崩溃时退出码是 2
    final fatal = _fatalLine.firstMatch(await errorOutput)?.group(0);
    if (exitCode == 1 && fatal != null) return ConfigCheckRefused(fatal);
    return ConfigCheckIncomplete('exit code $exitCode');
  } finally {
    timer.cancel();
  }
}

final _fatalLine = RegExp(r'^FATAL\[[^\r\n]*', multiLine: true);

/// 报错只要开头：后面可能是整个文件的内容。其余读掉不留，否则内核会卡在写错误输出上。
Future<String> _firstBytes(Stream<List<int>> stream) async {
  const limit = 64 << 10;
  final kept = BytesBuilder();
  await for (final chunk in stream) {
    final room = limit - kept.length;
    if (room > 0) kept.add(chunk.length > room ? chunk.sublist(0, room) : chunk);
  }
  return utf8.decode(kept.takeBytes(), allowMalformed: true);
}
