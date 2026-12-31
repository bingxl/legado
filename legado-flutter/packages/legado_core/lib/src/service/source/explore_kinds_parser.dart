import 'dart:convert';

import 'source_import_core.dart' show lenientJson;

/// 发现分类的公共解析结果（书源与视频源共用）。
///
/// `style` 保持原始 Map（五个 flex 字段），由各自视图按类型转换
/// （书源 `ExploreKindStyle.fromJson` / 视频源直接传 Map）。
class ExploreKindEntry {
  const ExploreKindEntry({
    required this.title,
    required this.url,
    this.paged = true,
    this.style = const {},
  });

  final String title;
  final String url;
  final bool paged;
  final Map<String, Object?> style;
}

/// 把 `exploreUrl` 规则文本（JSON 数组 / 对象 / `标题::URL&&...` / 文本行）
/// 统一解析为分组列表。
///
/// 书源 `SourceFetchService._parseExploreKinds` 与视频源
/// `parseVideoExploreKinds` 都走这里，避免两份解析各自演进。
List<ExploreKindEntry> parseExploreKindsEntries(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return const [];
  if (text.startsWith('[') || text.startsWith('{')) {
    Object? decoded;
    try {
      decoded = jsonDecode(lenientJson(text));
    } on FormatException {
      decoded = null;
    }
    if (decoded is Map && decoded['sources'] is List) {
      decoded = decoded['sources'];
    }
    if (decoded is List) {
      final out = <ExploreKindEntry>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        final title = '${item['title'] ?? item['name'] ?? ''}'.trim();
        final url = '${item['url'] ?? ''}'.trim();
        // 原版不过滤空 url：`{"title":"排行榜","url":""}` 就是分组标题。
        // 只跳过整条都空的项。
        if (title.isEmpty && url.isEmpty) continue;
        final style = item['style'];
        out.add(ExploreKindEntry(
          title: title.isEmpty ? '全部' : title,
          url: url,
          paged: item['paged'] == null ? true : _flag(item['paged']),
          style: style is Map
              ? style.map((k, v) => MapEntry('$k', v))
              : const {},
        ));
      }
      return out;
    }
  }

  // 多行分类：按 `(&&|\n)+` 切分，每行按 `::` 切成 [标题, URL]。
  final segments = text
      .split(RegExp(r'(&&|\n)+'))
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toList();
  if (segments.length > 1 || text.contains('::')) {
    final out = <ExploreKindEntry>[];
    for (final seg in segments) {
      final cfg = seg.split('::');
      final title = cfg.first.trim();
      final url = cfg.length > 1 ? cfg.sublist(1).join('::').trim() : '';
      if (title.isEmpty && url.isEmpty) continue;
      out.add(ExploreKindEntry(
        title: title.isEmpty ? '全部' : title,
        url: url,
      ));
    }
    if (out.isNotEmpty) return out;
  }

  // `标题,URL` 或纯 URL；也接受中文逗号。
  final parts = text.split(RegExp(r'[,，]'));
  if (parts.length >= 2 && parts.first.trim().isNotEmpty) {
    final url = parts.sublist(1).join(',').trim();
    if (url.isNotEmpty) {
      return [ExploreKindEntry(title: parts.first.trim(), url: url)];
    }
  }
  return [ExploreKindEntry(title: '全部', url: text)];
}

bool _flag(Object? value) {
  if (value is bool) return value;
  if (value is num) return value != 0;
  if (value is String) {
    final v = value.trim().toLowerCase();
    return v == 'true' || v == '1';
  }
  return false;
}
