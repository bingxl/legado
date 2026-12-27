/// 后台浏览器（无界面 WebView）通用能力。
///
/// 对齐 Kotlin 原版两项能力：
/// 1. `help/http/BackstageWebView.kt` —— 书源 URL 选项 `{"webView":true}` /
///    `webJs` 时，由隐藏 WebView 加载页面、执行 JS 挑战，取回渲染后的 HTML
///    与浏览器 cookie，从而让「签发凭证」与「取正文」处在同一渲染引擎。
/// 2. `help/http/HttpHelper.kt` 的 Cronet 网络栈 —— 原版用 Chromium 网络库
///    让常规 HTTP 抓取与 WebView 共享 TLS/HTTP2/Client Hints 指纹。Dart 侧
///    没有等价的原生网络库可插拔，因此这里采用「浏览器传输层代理」：
///    对已通过浏览器验证的域名，把后续请求交给同一个后台浏览器执行 `fetch`，
///    达成与原版 Cronet 相同的指纹一致性目标，且 Android / Windows 通用。
///
/// 本文件只定义纯数据契约与宿主注册表，不含任何 Flutter 代码；宿主（App）
/// 在启动时注册实现，CLI / 单元测试不注册时全部自动退回普通 HTTP。
library;

import 'dart:convert';

import 'cloudflare.dart';

/// 后台浏览器加载页面的请求。
class BackstageRequest {
  const BackstageRequest({
    required this.uri,
    this.method = 'GET',
    this.headers = const <String, String>{},
    this.body,
    this.javaScript,
    this.delay = Duration.zero,
    this.timeout = const Duration(seconds: 60),
    this.sourceKey = '',
  });

  final Uri uri;
  final String method;

  /// 已按软件默认头 + 书源头合并后的请求头（不含 Content-Length / Host 等连接层头）。
  final Map<String, String> headers;

  /// POST 请求体（已按书源 charset 编成字符串；GET 为 null）。
  final String? body;

  /// 对齐原版 `webJs`：页面加载完成后在浏览器里执行的取数脚本。
  /// 为空时宿主取 `document.documentElement.outerHTML`。
  final String? javaScript;

  /// 对齐原版 `webViewDelayTime`：页面加载后额外等待，给 JS 挑战留时间。
  final Duration delay;

  final Duration timeout;

  /// 书源地址（用于日志与 cookie 归属）。
  final String sourceKey;

  String get host => uri.host.toLowerCase();
}

/// 后台浏览器页面加载结果。
class BackstageResult {
  const BackstageResult({
    required this.html,
    this.cookie = '',
    this.userAgent = '',
    this.finalUrl,
    this.jar = const <Map<String, Object?>>[],
    this.statusCode = 200,
  });

  final String html;

  /// 浏览器 cookie 串（含 HttpOnly 的 `cf_clearance`）。
  final String cookie;

  /// 浏览器真实 UA（`cf_clearance` 与它绑定）。
  final String userAgent;

  /// 页面最终地址（可能发生重定向）。
  final Uri? finalUrl;

  /// 结构化 cookie 列表（含 domain / path / secure / expiresMs）。
  final List<Map<String, Object?>> jar;

  final int statusCode;

  /// 转成验证守卫可复用的凭证。
  ChallengeSolution toSolution() => ChallengeSolution(
        cookie: cookie.trim().isEmpty ? null : cookie,
        userAgent: userAgent.trim().isEmpty ? null : userAgent,
        body: html,
      );
}

/// 通过后台浏览器传输层发出的 HTTP 请求。
class BackstageTransportRequest {
  const BackstageTransportRequest({
    required this.uri,
    this.method = 'GET',
    this.headers = const <String, String>{},
    this.body,
    this.timeout = const Duration(seconds: 60),
    this.sourceKey = '',
  });

  final Uri uri;
  final String method;
  final Map<String, String> headers;
  final List<int>? body;
  final Duration timeout;
  final String sourceKey;

  String get host => uri.host.toLowerCase();

  /// 请求体按 UTF-8 还原成 JS 字符串；二进制 body 用 latin1 保留逐字节。
  String? get bodyAsText {
    final bytes = body;
    if (bytes == null || bytes.isEmpty) return null;
    final ct = headers.entries
        .firstWhere(
          (e) => e.key.toLowerCase() == 'content-type',
          orElse: () => const MapEntry('', ''),
        )
        .value
        .toLowerCase();
    if (ct.contains('application/json') ||
        ct.contains('text/') ||
        ct.contains('charset=') ||
        ct.contains('xml')) {
      return utf8.decode(bytes, allowMalformed: true);
    }
    return String.fromCharCodes(bytes);
  }
}

/// 后台浏览器传输层的 HTTP 响应。
class BackstageHttpResponse {
  const BackstageHttpResponse({
    required this.statusCode,
    required this.headers,
    required this.bodyBytes,
    required this.finalUri,
    this.cookie = '',
    this.userAgent = '',
  });

  final int statusCode;

  /// 响应头，key 一律小写，value 保留多值（`Set-Cookie` 靠这个）。
  final Map<String, List<String>> headers;

  final List<int> bodyBytes;
  final Uri finalUri;
  final String cookie;
  final String userAgent;
}

/// 宿主注册：用无界面 WebView 加载页面并取回 HTML + Cookie。
typedef BackstagePageHandler = Future<BackstageResult?> Function(
  BackstageRequest request,
);

/// 宿主注册：用无界面 WebView 的网络栈代发一个 HTTP 请求。
///
/// 返回 null 表示宿主无法完成（未支持 / 超时 / 异常），调用方回退普通 HTTP。
typedef BackstageTransportHandler = Future<BackstageHttpResponse?> Function(
  BackstageTransportRequest request,
);

/// 宿主后台浏览器能力注册表（进程级单例，理由同 [HostVerification]）。
class HostBackstage {
  HostBackstage._();

  static BackstagePageHandler? _page;
  static BackstageTransportHandler? _transport;

  static void registerPage(BackstagePageHandler? handler) => _page = handler;

  static void registerTransport(BackstageTransportHandler? handler) =>
      _transport = handler;

  static BackstagePageHandler? get page => _page;

  static BackstageTransportHandler? get transport => _transport;

  static bool get canRunPage => _page != null;

  static bool get canTransport => _transport != null;

  /// 注销（测试 / 热重载用）。
  static void dispose() {
    _page = null;
    _transport = null;
  }
}
