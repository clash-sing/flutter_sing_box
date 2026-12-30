/// Android 通知栏的文字，由 App 按界面语言给出（见 `CsSettingsStorage.setNotificationLabels`）。
///
/// Kotlin 侧是 `cs/models/NotificationLabels.kt`，两边一起改。
class NotificationLabels {
  const NotificationLabels({
    required this.stop,
    required this.nextNode,
    required this.chooseNode,
    required this.switchedTo,
    required this.starting,
    required this.started,
    required this.channel,
    required this.direct,
    this.hiddenInNodeName = const [],
    this.notNodeWords = const [],
    this.lostTitle,
    this.lostText,
    this.lostChannel,
  });

  /// 断开。
  final String stop;

  /// 换到默认组的下一个节点。
  final String nextNode;

  /// 没有下一个可换时（正在用自动选择、只有一个节点、默认出站不是分组）代替 [nextNode]：
  /// 打开 App，启动 intent 带 Boolean extra `com.clashsing.flutter_sing_box.CHOOSE_NODE`。
  /// 直连模式时没有这颗按钮。
  final String chooseNode;

  /// 换好以后的提示，`{node}` 换成节点名。
  final String switchedTo;

  /// 正在启动、已启动（还没有网速可写时）的正文。
  final String starting;
  final String started;

  /// 系统通知设置里这一类通知的名字。
  final String channel;

  /// 直连模式时的标题，这时不经过节点。
  final String direct;

  /// 节点名里不显示的文字。
  final List<String> hiddenInNodeName;

  /// 名字里带这些字的条目不算节点，[nextNode] 跳过它们（不分大小写）。
  final List<String> notNodeWords;

  /// 重启服务以后没有启动成功、界面又不在前台时发的通知：标题、正文、系统通知设置里这一类的名字。
  /// 点它打开 App，启动 intent 带 Boolean extra `com.clashsing.flutter_sing_box.SHOW_HOME`。
  /// 不给时用插件自带的英文。
  final String? lostTitle;
  final String? lostText;
  final String? lostChannel;

  Map<String, dynamic> toJson() => {
    'stop': stop,
    'nextNode': nextNode,
    'chooseNode': chooseNode,
    'switchedTo': switchedTo,
    'starting': starting,
    'started': started,
    'channel': channel,
    'direct': direct,
    'hiddenInNodeName': hiddenInNodeName,
    'notNodeWords': notNodeWords,
    'lostTitle': ?lostTitle,
    'lostText': ?lostText,
    'lostChannel': ?lostChannel,
  };
}
