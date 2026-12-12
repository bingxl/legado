import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:legado_core/legado_core.dart';

/// 系统代理检测的宿主实现。
///
/// 桌面端不需要它：内核 `SystemProxyDetector` 自己会读 Windows 注册表或环境变量。
/// Android 不一样——代理配置存在 ConnectivityManager 里，进程只能通过
/// `ProxySelector.getDefault()` 拿到，而那是 Java API，纯 Dart 内核够不到，
/// 所以必须走平台通道（`MainActivity.configureProxyChannel`）。
///
/// 注入的时机有讲究：要在 `LegadoClient.connect()` **之前**，因为内核 init 会
/// 立刻装 `HttpOverrides` 并探测一次系统代理。晚注入会让第一次探测落空，
/// 表现为「刚启动时走了直连、过一会儿才走代理」。
class SystemProxyPlatform {
  const SystemProxyPlatform._();

  static const MethodChannel _channel = MethodChannel('flutter.legado/proxy');

  /// 把平台实现交给内核。非 Android 平台保持内核默认实现。
  static void install() {
    if (defaultTargetPlatform == TargetPlatform.android) {
      ProxyRegistry.setSystemResolver(_detect);
    }
  }

  /// 返回原始地址串（`host:port`），没有系统代理时返回 null。
  ///
  /// 通道层任何异常都按"没有代理"处理：代理拿不到只该降级成直连，
  /// 不该让应用起不来。
  static Future<String?> _detect() async {
    try {
      return await _channel.invokeMethod<String>('systemProxy');
    } on PlatformException {
      return null;
    } on MissingPluginException {
      // 测试环境与旧版本 APK 没有这个通道。
      return null;
    }
  }
}
