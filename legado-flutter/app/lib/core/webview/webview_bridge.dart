import 'dart:convert';
import 'dart:io';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';

/// 内置浏览器的跨平台能力封装。
///
/// 各平台 WebView 引擎不同（Android = 系统 WebView / Windows = WebView2），
/// 但业务侧只关心四件事：**读 cookie（含 HttpOnly）、读 UA、取页面 HTML、
/// 判断是不是 Cloudflare 挑战页**。这里把它们收敛成同一组函数。
///
/// 为什么必须用 `CookieManager` 而不是 `document.cookie`：
/// Cloudflare 的 `cf_clearance` 是 HttpOnly —— 页面 JS 读不到它，
/// 只有引擎原生的 cookie store 才有。Android 的
/// `android.webkit.CookieManager.getCookie` 与 WebView2 的
/// `ICoreWebView2CookieManager::GetCookies` 都能拿到 HttpOnly 项。
///
/// Windows 上有一个已知坑（inappwebview 6.2.0-beta.2 修复）：WebView2 的
/// cookie 按顶级站点分区存储，`CookieManager` 不绑定具体 WebView 实例时
/// 只能看到未分区的 cookie，登录态会全部读空。所以 [cookies] 必须把
/// `webViewController` 一起传下去。
class WebViewBridge {
  WebViewBridge._();

  /// 当前平台是否有可用的内置浏览器。
  ///
  /// Android / Windows 已接入并验证；iOS 走 inappwebview 的 WKWebView 实现，
  /// 能力理论上等价但尚未实测，暂按可用处理（失败会退回 `document.cookie`）。
  ///
  /// Linux 桌面不打包内嵌 WebView（上游 flutter_inappwebview_linux 依赖的 WPE WebKit
  /// 在 Ubuntu 24.04 官方源已移除，用 third_party/flutter_inappwebview_linux_stub 占位）；
  /// macOS 桌面尚未接入验证，暂按不支持处理。两者需要网页验证 / 网页登录时走
  /// 「复制地址 + 粘贴请求头」兜底，HTTP 请求本身不受影响。
  static bool get supported =>
      Platform.isAndroid || Platform.isWindows || Platform.isIOS;

  /// 读一个地址在浏览器里的完整 cookie 串（`a=1; b=2`）；读不到返回 null。
  static Future<String?> cookies(
    InAppWebViewController controller,
    Uri uri,
  ) async {
    final jar = await cookieJar(controller, uri);
    if (jar.isNotEmpty) return jarToHeader(jar);
    return _evalString(controller, 'document.cookie');
  }

  /// 读一个地址在浏览器里的结构化 cookie 列表。
  ///
  /// 为什么不只用扁平串：`getCookies` 的每一项都带 `domain` / `path` /
  /// `isSecure` / `isHttpOnly` / `expiresDate`，而扁平串把这些全丢了。
  /// 内核按扁平串只能把整串按「书源地址 + 根路径 + host-only」落地，
  /// 父域 cookie（`.example.com`）会因此变成 `www.example.com` 的 host-only，
  /// 子域 / API 子域的请求就再也带不上登录态。
  ///
  /// 每一项的 `hostOnly` 在这里判定：域等于当前页面 host 才算 host-only，
  /// 其余按域 cookie（能覆盖子域）。部分引擎（Android 未开 GET_COOKIE_INFO）
  /// 不返回 domain，此时退回页面 host。
  static Future<List<Map<String, Object?>>> cookieJar(
    InAppWebViewController controller,
    Uri uri,
  ) async {
    final pageHost = uri.host.toLowerCase();
    try {
      final list = await CookieManager.instance().getCookies(
        url: WebUri(uri.toString()),
        webViewController: controller,
      );
      final out = <Map<String, Object?>>[];
      for (final c in list) {
        final item = _jarItem(c, pageHost);
        if (item != null) out.add(item);
      }
      return out;
    } catch (_) {
      // 引擎 cookie store 不可用（页面已销毁 / 平台未实现）：交给扁平串兜底。
      return const [];
    }
  }

  /// 把结构化 cookie 拼回 `a=1; b=2`（兼容只认扁平串的契约与兜底路径）。
  static String jarToHeader(List<Map<String, Object?>> jar) => jar
      .map((c) => '${c['name']}=${c['value']}')
      .where((pair) => !pair.startsWith('='))
      .join('; ');

  static Map<String, Object?>? _jarItem(Cookie cookie, String pageHost) {
    final name = cookie.name.trim();
    if (name.isEmpty) return null;
    final rawDomain = (cookie.domain ?? '').trim().toLowerCase();
    final normalized =
        rawDomain.startsWith('.') ? rawDomain.substring(1) : rawDomain;
    final domain = normalized.isEmpty ? pageHost : normalized;
    if (domain.isEmpty) return null;
    final rawPath = (cookie.path ?? '').trim();
    final expires = cookie.expiresDate;
    return <String, Object?>{
      'name': name,
      'value': '${cookie.value ?? ''}',
      'domain': domain,
      'hostOnly': domain == pageHost,
      'path': rawPath.startsWith('/') ? rawPath : '/',
      'secure': cookie.isSecure == true,
      'httpOnly': cookie.isHttpOnly == true,
      if (expires != null && expires > 0) 'expiresMs': expires,
    };
  }

  /// 浏览器真实 UA。
  ///
  /// `cf_clearance` 与 UA 绑定，回填内核时必须是这一个；用 JS 读
  /// `navigator.userAgent` 在所有引擎上都拿得到引擎的真实值。
  static Future<String?> userAgent(InAppWebViewController controller) =>
      _evalString(controller, 'navigator.userAgent');

  /// 当前页面的 `outerHTML`（原版 `saveVerificationResult` 的
  /// `refetchAfterSuccess=false` 分支）。
  static Future<String?> html(InAppWebViewController controller) =>
      _evalString(controller, 'document.documentElement.outerHTML');

  /// 当前页是否是 Cloudflare 挑战页（原版 `!!window._cf_chl_opt`）。
  static Future<bool> isCloudflareChallenge(
    InAppWebViewController controller,
  ) async {
    final value = await _eval(controller, '!!(window._cf_chl_opt)');
    return jsBooleanValue(value);
  }

  /// 读当前页 localStorage 的**全部字符串键值**（通用能力，不认识任何站点的键名）。
  ///
  /// 站点把登录凭证放 localStorage 的键名千差万别（`access_token`、`token`、
  /// `jwt`、自定义名……），软件侧不得假设或硬编码其中任何一个。这里把整页
  /// localStorage 读回，交给内核原样落到书源变量表（`v_<书源URL>_<键>`）；
  /// 具体取哪个键、怎么拼进请求头，由书源自己的 `@js:` header 用
  /// `java.get('键名')` 决定。新增站点无需改代码，只需改书源。
  ///
  /// 只收字符串值：对象/数组等由站点程序自身使用，不是可直传的凭证，跳过。
  /// 返回「键 → 值」；读不到、为空或脚本被 CSP 拦时返回空 map，由调用方兜底。
  static Future<Map<String, String>> localStorageEntries(
    InAppWebViewController controller,
  ) async {
    const script = '(function(){'
        'var o={};'
        'try{'
        'for(var i=0;i<localStorage.length;i++){'
        'var k=localStorage.key(i);'
        'if(k===null)continue;'
        'try{var v=localStorage.getItem(k);'
        'if(v!==null&&typeof v==="string")o[k]=v;}catch(e){}'
        '}'
        '}catch(e){}'
        'return JSON.stringify(o);'
        '})()';
    final raw = await _evalString(controller, script);
    if (raw == null || raw.isEmpty) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const {};
      return {for (final e in decoded.entries) '${e.key}': '${e.value}'};
    } on Object catch (_) {
      return const {};
    }
  }

  static Future<Object?> _eval(
    InAppWebViewController controller,
    String script,
  ) async {
    try {
      return await controller.evaluateJavascript(source: script);
    } catch (_) {
      // 页面还在导航、被销毁、或脚本被 CSP 拦了：当作读不到，由调用方兜底。
      return null;
    }
  }

  static Future<String?> _evalString(
    InAppWebViewController controller,
    String script,
  ) async =>
      jsStringValue(await _eval(controller, script));
}

/// 把 JS 求值结果归一成 Dart 字符串。
///
/// 不同引擎的返回形态不一致：Android 的 `evaluateJavascript` 走 JSON，
/// 字符串带引号、换行写成 `\n`；Windows / iOS 多半直接给 Dart 字符串。
/// 不归一的话 `outerHTML` 会带着一层引号进正文，后续规则一律解析不到正文。
String? jsStringValue(Object? value) {
  if (value == null) return null;
  if (value is! String) return '$value';
  if (value.length >= 2 && value.startsWith('"') && value.endsWith('"')) {
    try {
      final decoded = jsonDecode(value);
      if (decoded is String) return decoded;
    } catch (_) {
      // 不是合法 JSON（含裸引号的普通文本），按原样去掉首尾引号。
    }
    return value.substring(1, value.length - 1);
  }
  return value;
}

/// 把 JS 布尔结果归一。
///
/// Android 走 JSON：`true` / `false`；部分引擎给字符串 `"true"`。
/// Cloudflare 挑战判定就靠这个值，归一错了表现为「验证页一直不自动完成」。
bool jsBooleanValue(Object? value) {
  if (value is bool) return value;
  final text = (jsStringValue(value) ?? '').trim().toLowerCase();
  return text == 'true' || text == '1';
}
