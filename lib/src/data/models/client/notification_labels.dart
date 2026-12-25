/// Android 通知栏的文字，由 App 按界面语言给出（见 `CsSettingsStorage.setNotificationLabels`）。
///
/// Kotlin 侧是 `cs/models/NotificationLabels.kt`，两边一起改。
class NotificationLabels {
  const NotificationLabels({
    required this.stop,
    required this.nextNode,
    required this.chooseNode,
    required this.switchedTo,
    this.hiddenInNodeName = const [],
  });

  /// 断开。
  final String stop;

  /// 换到默认组的下一个节点。
  final String nextNode;

  /// 没有下一个可换时（正在用自动选择、只有一个节点、直连模式）代替 [nextNode]：打开 App，
  /// 启动 intent 带 Boolean extra `com.clashsing.flutter_sing_box.CHOOSE_NODE`。
  final String chooseNode;

  /// 换好以后的提示，`{node}` 换成节点名。
  final String switchedTo;

  /// 提示里的节点名不显示的文字。
  final List<String> hiddenInNodeName;

  Map<String, dynamic> toJson() => {
    'stop': stop,
    'nextNode': nextNode,
    'chooseNode': chooseNode,
    'switchedTo': switchedTo,
    'hiddenInNodeName': hiddenInNodeName,
  };
}
