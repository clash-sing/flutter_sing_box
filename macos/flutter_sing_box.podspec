#
# CocoaPods 兜底配置；macOS 端默认推荐使用 Swift Package Manager（见 macos/flutter_sing_box/Package.swift）。
# Libbox.xcframework 同步版本声明由 singbox_version_sync_test 校验。
#
libbox_version = '1.14.10'

Pod::Spec.new do |s|
  s.name             = 'flutter_sing_box'
  s.version          = '4.3.0'
  s.summary          = 'A Flutter plugin project for sing-box.'
  s.description      = <<-DESC
A Flutter plugin project for sing-box (macOS NetworkExtension + Libbox #{libbox_version}).
                       DESC
  s.homepage         = 'https://github.com/clash-sing/flutter_sing_box'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'Clash Sing' => 'dev@clashsing.local' }
  s.source           = { :path => '.' }
  s.source_files     = 'flutter_sing_box/Sources/flutter_sing_box/**/*.swift'
  s.dependency 'FlutterMacOS'
  s.platform         = :osx, '13.0'
  s.frameworks       = 'NetworkExtension', 'SystemConfiguration', 'IOUSBHost', 'AppKit'
  s.libraries        = 'resolv'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }
  s.swift_version    = '5.9'

  # 隐私清单同时供 CocoaPods 与 SwiftPM 使用
  s.resource_bundles = {
    'flutter_sing_box_privacy' => [
      'flutter_sing_box/Sources/flutter_sing_box/PrivacyInfo.xcprivacy'
    ]
  }
end
