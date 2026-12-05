/// Windows 端口绑定错误识别。
///
/// helper 会把 sing-box 的原始 FATAL 文本透传给调用方，Windows 上的错误
/// 消息为英文。本文件只做纯字符串判断，不做任何 IO，供启动 / 重启失败后
/// 判断是否需要换端口重试。
library;

/// 端口绑定错误的特征描述（已转小写，便于与 lower-case 后的消息比较）。
const List<String> _bindErrorMarkers = <String>[
  // Windows WSAEACCES：端口落在系统保留 / 排除段。
  'an attempt was made to access a socket in a way forbidden by its access permissions',
  // Windows WSAEADDRINUSE：端口已被占用。
  'only one usage of each socket address',
  // Unix 风格端口占用描述。
  'address already in use',
  // 权限不足（低端口或受限环境）。
  'permission denied',
];

/// 从 `:8890: bind:` 形式中提取失败端口的正则。
final RegExp _bindPortPattern = RegExp(
  r':(\d{1,5}):\s*bind:',
  caseSensitive: false,
);

/// 判断 [message] 是否为端口绑定失败。
///
/// 命中条件：包含 `bind:`（不区分大小写），且不区分大小写地包含以下任一
/// 错误描述：
/// - `An attempt was made to access a socket in a way forbidden by its
///   access permissions`（WSAEACCES，端口位于系统保留段）
/// - `Only one usage of each socket address`（WSAEADDRINUSE，端口被占用）
/// - `address already in use`
/// - `permission denied`
///
/// 其它启动错误（如规则集加载失败）返回 false。
bool isPortBindError(String message) {
  final String lower = message.toLowerCase();
  if (!lower.contains('bind:')) {
    return false;
  }
  return _bindErrorMarkers.any(lower.contains);
}

/// 从端口绑定错误中提取失败端口。
///
/// 取消息中第一个匹配 `:(\d{1,5}):\s*bind:`（不区分大小写）的端口；
/// 未匹配到（如 `listen tcp: bind: ...` 未带端口）时返回 null。
int? failedPortFromError(String message) {
  final RegExpMatch? match = _bindPortPattern.firstMatch(message);
  if (match == null) {
    return null;
  }
  return int.tryParse(match.group(1)!);
}
