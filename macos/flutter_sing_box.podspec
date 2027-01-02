#
# CocoaPods 兜底配置；macOS 端默认推荐使用 Swift Package Manager（见 macos/flutter_sing_box/Package.swift）。
# Libbox 版本从 Package.swift 自动读取，无需单独维护。
#
package_swift = File.read(File.expand_path('flutter_sing_box/Package.swift', __dir__))
libbox_version = package_swift[/let\s+libboxVersion(?:\s*:\s*Version)?\s*=\s*"([^"]+)"/, 1] ||
                 raise('未在 flutter_sing_box/Package.swift 中找到 libboxVersion 声明')

Pod::Spec.new do |s|
  s.name             = 'flutter_sing_box'
  s.version          = '4.4.1'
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
  s.frameworks       = 'NetworkExtension', 'SystemExtensions', 'SystemConfiguration', 'IOUSBHost', 'AppKit'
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
