import 'package:flutter_sing_box/flutter_sing_box.dart';

/// 构造订阅请求的默认 User-Agent。
class SubscribeUserAgent {
  static String? _cachedVersion;

  /// 内核版本串（sing-box / mihomo / v2ray）；内核版本首次查询后缓存。
  static Future<String> getCoresInUserAgent() async {
    _cachedVersion ??= await FlutterSingBox().getSingBoxVersion();
    const String mihomo = 'mihomo/1.19.32';
    const String v2ray = 'v2ray/5.22.0';
    return 'sing-box/$_cachedVersion $mihomo $v2ray';
  }

  /// 返回订阅请求的默认 User-Agent（当前为内核版本串）。
  static Future<String> getDefaultUserAgent() async {
    return await getCoresInUserAgent();
  }
}
