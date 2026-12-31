/// Linux 桌面端的 flutter_inappwebview 空占位实现。
///
/// 上游 Linux 实现需要 WPE WebKit，GitHub Actions 的 Ubuntu 24.04 运行器无法安装
/// 对应开发包（官方源已移除 wpewebkit）。本包只满足 Flutter 插件注册的格式要求，
/// 不注册任何平台实现、不提供内嵌 WebView 能力。
///
/// Dart 侧由 `WebViewBridge.supported`（不含 Linux）拦截，调用方不应在 Linux 上
/// 触碰 InAppWebView 相关组件与平台接口。
library;

/// 空注册入口：由 `dart_plugin_registrant.dart` 在应用启动时调用。
class LegadoLinuxInAppWebViewStub {
  static void registerWith() {}
}
