/// 图片地址 + 请求头解析（对齐原版 `AnalyzeUrl` 的 `,{...}` 选项语义）。
///
/// 原版 `ruleHelp.md`「图片链接支持修改headers」：
/// ```
/// let options = {"headers": {"User-Agent": "xxx", "Referer": baseUrl}};
/// '<img src="'+src+","+JSON.stringify(options)+'">'
/// ```
/// 即图片 URL 可以在尾部带一个 `,{"headers":{...}}` 选项，加载图片时把其中的
/// 头合并进请求。App 的 NetworkImage 与内核的 Downloader 必须与它同口径，
/// 否则「在线能看、缓存下来 403」会极难排查 —— 因此把解析放在纯 Dart 内核，
/// 两端共用一份实现。
library;

import 'dart:convert';

/// 默认浏览器 UA：所有图片请求都带，书源可用 `headers` 覆盖。
const String imageDefaultUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36';

/// 一条图片 URL 的解析结果。
class ParsedImageUrl {
  const ParsedImageUrl({
    required this.url,
    required this.headers,
  });

  /// 归一化后的纯地址（已去掉 `,{...}` 选项、实体、协议相对前缀）。
  /// null 表示这不是可加载的 http(s) 地址。
  final String? url;

  /// 请求头：默认 UA + 图片自身 origin 的 Referer，再叠加书源 `headers`。
  ///
  /// 头按内容缓存以保持 Map 实例稳定（NetworkImage 的缓存键对 headers 取
  /// 身份哈希，同内容不同实例会反复重新下载）。
  final Map<String, String> headers;

  /// 不含 headers 的缓存键：同内容的头必须是同一个字符串。
  String get headerKey {
    final keys = headers.keys.toList()..sort();
    return keys.map((k) => '$k:${headers[k]}').join('\n');
  }
}

/// 从 `raw` 中切出 `,{...}` 选项部分。
({String url, Object? option}) _splitOption(String raw) {
  // 与原版 `AnalyzeUrl.paramPattern = \s*,\s*(?=\{)` 一致：只在逗号后紧跟
  // `{` 时切分，避免误伤查询串里的逗号。
  final m = RegExp(r'\s*,\s*(?=\{)').firstMatch(raw);
  if (m == null) return (url: raw, option: null);
  final urlPart = raw.substring(0, m.start);
  final optionPart = raw.substring(m.end).trim();
  Object? option;
  try {
    option = jsonDecode(optionPart);
  } on FormatException {
    // 宽松解析：书源里常见末尾多余逗号。
    try {
      option = jsonDecode(
        optionPart.replaceAllMapped(RegExp(r',\s*([\]}])'), (mm) => mm[1]!),
      );
    } on FormatException {
      option = null;
    }
  }
  return (url: urlPart, option: option);
}

/// 把 [extra] 按**大小写不敏感**合并进 [target]：同名的旧键先删除再写入。
///
/// 书源里既有 `Referer` 也有 `referer` 的写法，直接 putAll 会在 Map 里留下
/// 两个键，最终发出两条同名头（后端按其中一条校验，表现为「改了不生效」）。
void _mergeHeaders(Map<String, String> target, Map<String, String> extra) {
  for (final entry in extra.entries) {
    final lower = entry.key.toLowerCase();
    final same = target.keys
        .where((k) => k.toLowerCase() == lower)
        .toList(growable: false);
    for (final k in same) {
      target.remove(k);
    }
    target[entry.key] = entry.value;
  }
}

/// 解析一条图片地址（可带 `,{"headers":{...}}` 后缀）。
///
/// 三层请求头，优先级由低到高（与原版 `AnalyzeUrl.headerMap` 一致）：
/// 1. 软件默认：默认 UA + 图片自身 origin 的 Referer；
/// 2. [baseHeaders]：书源 `header` 字段（静态 JSON + `@js:` 求值结果）；
/// 3. URL 尾部 `,{"headers":{...}}`：书源在图片地址处声明的头，最高。
ParsedImageUrl parseImageUrl(
  String? raw, {
  Map<String, String> baseHeaders = const <String, String>{},
}) {
  if (raw == null) {
    return ParsedImageUrl(url: null, headers: const <String, String>{});
  }
  var text = raw.trim();
  if (text.isEmpty) {
    return ParsedImageUrl(url: null, headers: const <String, String>{});
  }

  Object? option;
  final split = _splitOption(text);
  text = split.url.trim();
  option = split.option;

  // HTML 实体：JSON 里偶尔会把 & 写成 &amp;（DOM 规则更容易遇到）。
  text = text
      .replaceAll('&amp;', '&')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>');

  // 协议相对：//host/path —— 图片 CDN 基本都支持 https。
  if (text.startsWith('//')) text = 'https:$text';

  final uri = Uri.tryParse(text);
  String? url;
  if (uri != null && uri.hasScheme) {
    final scheme = uri.scheme.toLowerCase();
    if ((scheme == 'http' || scheme == 'https') && uri.host.isNotEmpty) {
      url = text;
    }
  }

  // 默认 Referer = 图片自身 origin（浏览器行为）：对绝大多数 CDN 有效，
  // 又不把书站 Cookie 泄漏给第三方域名。站点专属的取值由书源 headers 覆盖。
  final referer = uri != null && uri.host.isNotEmpty
      ? '${uri.scheme}://${uri.host}/'
      : '';
  final headers = <String, String>{
    'User-Agent': imageDefaultUserAgent,
    if (referer.isNotEmpty) 'Referer': referer,
  };
  // 第 2 层：书源 `header` 字段。UA 常写成小写，统一走大小写不敏感合并。
  if (baseHeaders.isNotEmpty) _mergeHeaders(headers, baseHeaders);

  // 第 3 层：URL 处 `,{"headers":{...}}`，优先级最高。
  if (option is Map) {
    final custom = option['headers'];
    if (custom is Map) {
      _mergeHeaders(headers, <String, String>{
        for (final e in custom.entries) '${e.key}': '${e.value ?? ''}',
      });
    }
  }

  return ParsedImageUrl(url: url, headers: Map.unmodifiable(headers));
}

/// 只取归一化后的纯地址（equivalent to app/core 各自的 normalizeImageUrl）。
String? normalizeImageUrl(String? raw) => parseImageUrl(raw).url;
