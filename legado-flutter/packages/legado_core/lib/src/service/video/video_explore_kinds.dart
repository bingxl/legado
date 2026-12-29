import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../domain/domain.dart';
import '../../store/dao/cache_dao.dart';

/// 视频源发现分类缓存。
///
/// key 加 `video_explore_` 前缀，与书源的 `explore_` 完全隔离（否则两套源
/// 用同一个 URL 与规则时会串数据）。仅缓存 `<js>`/`@js:` 的输出文本。
class VideoKindCache {
  VideoKindCache(this._cache);

  final CacheDao _cache;

  static const String prefix = 'video_explore_';

  static String keyOf(String videoSourceUrl, String exploreUrl) =>
      '$prefix${md5.convert(utf8.encode('$videoSourceUrl$exploreUrl'))}';

  String? read(String key) {
    final text = _cache.getValid(key, DateTime.now().millisecondsSinceEpoch);
    return (text == null || text.isEmpty) ? null : text;
  }

  void write(String key, String text) => _cache.put(key, text);

  void clear(String key) => _cache.delete(key);
}

/// 把 `exploreUrl` 的解析结果（JSON 数组 / `标题::URL&&...` / 文本行）切成分组列表。
///
/// `url` 为空表示分组标题，不可点击；"style" 五字段由 App 的 `explore_kind_flex` 排版。
List<VideoExploreKindView> parseVideoExploreKinds(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return const [];
  if (text.startsWith('[') || text.startsWith('{')) {
    Object? decoded;
    try {
      decoded = jsonDecode(_looseJson(text));
    } on FormatException {
      decoded = null;
    }
    if (decoded is Map && decoded['sources'] is List) {
      decoded = decoded['sources'];
    }
    if (decoded is List) {
      final out = <VideoExploreKindView>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        final title = '${item['title'] ?? item['name'] ?? ''}'.trim();
        final url = '${item['url'] ?? ''}'.trim();
        if (title.isEmpty && url.isEmpty) continue;
        final style = item['style'];
        out.add(VideoExploreKindView(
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

  final segments = text
      .split(RegExp(r'(&&|\n)+'))
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toList();
  if (segments.length > 1 || text.contains('::')) {
    final out = <VideoExploreKindView>[];
    for (final seg in segments) {
      final cfg = seg.split('::');
      final title = cfg.first.trim();
      final url = cfg.length > 1 ? cfg.sublist(1).join('::').trim() : '';
      if (title.isEmpty && url.isEmpty) continue;
      out.add(VideoExploreKindView(
        title: title.isEmpty ? '全部' : title,
        url: url,
      ));
    }
    if (out.isNotEmpty) return out;
  }

  final parts = text.split(RegExp(r'[,，]'));
  if (parts.length >= 2 && parts.first.trim().isNotEmpty) {
    final url = parts.sublist(1).join(',').trim();
    if (url.isNotEmpty) {
      return [VideoExploreKindView(title: parts.first.trim(), url: url)];
    }
  }
  return [VideoExploreKindView(title: '全部', url: text)];
}

bool _flag(Object? value) {
  if (value is bool) return value;
  if (value is num) return value != 0;
  return '$value'.toLowerCase() == 'true';
}

/// 宽松 JSON：容忍字符串里的裸引号与尾逗号（与书源 `_looseJson` 同语义）。
String _looseJson(String input) {
  final buffer = StringBuffer();
  var inString = false;
  var escaped = false;
  var i = 0;
  while (i < input.length) {
    final ch = input[i];
    if (inString) {
      buffer.write(ch);
      if (escaped) {
        escaped = false;
      } else if (ch == r'\') {
        escaped = true;
      } else if (ch == '"') {
        final next = i + 1 < input.length ? input[i + 1] : '';
        if (next == ',' || next == '}' || next == ']' || next == ':') {
          inString = false;
        }
      }
      i++;
      continue;
    }
    if (ch == '"') {
      inString = true;
      buffer.write(ch);
      i++;
      continue;
    }
    buffer.write(ch);
    i++;
  }
  return buffer.toString().replaceAll(RegExp(r',\s*([}\]])'), r'$1');
}
