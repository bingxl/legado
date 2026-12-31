/// macOS 桌面端的 flutter_inappwebview 空占位实现。
///
/// 上游 flutter_inappwebview_macos 6.2.0-beta.3 在当前 Xcode / macOS SDK 下编译失败，
/// 且 macOS 桌面尚未接入内置 WebView（WebViewBridge.supported 不含 macOS）。
/// 本包只满足 Flutter 插件注册的格式要求，不注册任何平台实现、不提供内嵌 WebView 能力。
library;

/// 空注册入口：由 `dart_plugin_registrant.dart` 在应用启动时调用。
class LegadoMacOSInAppWebViewStub {
  static void registerWith() {}
}
