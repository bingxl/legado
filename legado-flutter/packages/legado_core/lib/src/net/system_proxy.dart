/// 系统代理检测。
///
/// 分平台：Windows 读 Internet Settings 注册表项，其余桌面平台读环境变量，
/// Android 由宿主注入（系统代理只存在 ConnectivityManager 里，纯 Dart 拿不到）。
///
/// 为什么不在 `proxy.dart` 里：这一层是**平台 IO**（会 fork 进程、读环境），
/// 与「配置模型 + 全局注册表」是两件事，分开后前者可以在测试里整体替换。
library;

import 'dart:io';

/// 宿主注入的系统代理检测器。
///
/// 返回值是「原始地址串」（`127.0.0.1:7890`、`http://host:port` 都可以），
/// `null` 表示没有系统代理。**不要在这里解析成败**：解析统一由
/// `parseProxyEndpoint` 做，否则每个平台各写一套格式判断，行为必然漂移。
typedef SystemProxyResolver = Future<String?> Function();

/// 系统代理检测的默认实现（桌面端）。
///
/// 只做「读」，不做「解析」，也不缓存 —— 缓存与生效由 `ProxyRegistry` 管。
class SystemProxyDetector {
  const SystemProxyDetector._();

  static Future<String?> detect() async {
    if (Platform.isWindows) return _windows();
    return _environment();
  }

  /// Linux / macOS：环境变量。
  ///
  /// 顺序有讲究：`https_proxy` 优先于 `http_proxy` —— 书源与 RSS 绝大多数是
  /// HTTPS，代理客户端通常只设 https 或两者都设；反过来取会让 HTTPS 请求
  /// 落到 http 代理上（多数代理不接受 CONNECT 时会直接失败）。
  static Future<String?> _environment() async {
    const keys = <String>[
      'https_proxy',
      'HTTPS_PROXY',
      'http_proxy',
      'HTTP_PROXY',
      'all_proxy',
      'ALL_PROXY',
    ];
    for (final key in keys) {
      final value = Platform.environment[key]?.trim();
      if (value != null && value.isNotEmpty) return value;
    }
    return null;
  }

  /// Windows：`HKCU\...\Internet Settings` 的 `ProxyEnable` + `ProxyServer`。
  ///
  /// 必须两个都看：`ProxyEnable=0` 时 `ProxyServer` 往往还留着上次的地址，
  /// 只看后者会把「已关闭的代理」当成生效配置，表现为「关掉代理后一部分
  /// 请求仍然超时」。
  static Future<String?> _windows() async {
    try {
      final enable = await _query('ProxyEnable');
      if (enable == null) return null;
      final flag = enable.toLowerCase().startsWith('0x')
          ? int.tryParse(enable.substring(2), radix: 16)
          : int.tryParse(enable);
      if (flag != 1) return null;
      return pickServer(await _query('ProxyServer'));
    } on ProcessException {
      // 极端环境（受限沙箱、reg.exe 被策略禁用）下不抛给调用方：
      // 检测失败等价「没有系统代理」，与用户预期一致。
      return null;
    }
  }

  static Future<String?> _query(String name) async {
    final result = await Process.run('reg', <String>[
      'query',
      r'HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings',
      '/v',
      name,
    ]);
    if (result.exitCode != 0) return null;
    final out = result.stdout;
    if (out is! String) return null;
    // 行形态：`    ProxyEnable    REG_DWORD    0x1`
    // 用正则而不是 split(' ') —— REG_SZ 的值里可能带空格。
    final pattern = RegExp(
      '^\\s*${RegExp.escape(name)}\\s+REG_\\w+\\s+(.*?)\\s*\$',
      caseSensitive: false,
    );
    for (final line in out.split('\n')) {
      final match = pattern.firstMatch(line.replaceAll('\r', ''));
      if (match != null) return match.group(1)?.trim();
    }
    return null;
  }

  /// `ProxyServer` 有两种形态：
  ///
  /// - `127.0.0.1:7890` —— 全协议共用；
  /// - `http=h:1;https=h:2;ftp=h:3` —— 分协议。
  ///
  /// 分协议时优先 https（见 [_environment] 的理由），其次 http。
  /// `socks=` 明确跳过：`dart:io` 的 `findProxy` 只支持 HTTP CONNECT。
  static String? pickServer(String? raw) {
    final text = raw?.trim();
    if (text == null || text.isEmpty) return null;
    if (!text.contains('=')) return text;
    final byScheme = <String, String>{};
    for (final part in text.split(';')) {
      final eq = part.indexOf('=');
      if (eq <= 0) continue;
      final key = part.substring(0, eq).trim().toLowerCase();
      final value = part.substring(eq + 1).trim();
      if (value.isNotEmpty) byScheme[key] = value;
    }
    return byScheme['https'] ?? byScheme['http'];
  }
}
