import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../domain/domain.dart';
import '../../store/dao/cache_dao.dart';
import '../source/explore_kinds_parser.dart';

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
/// 解析逻辑统一在 [parseExploreKindsEntries]（与书源共用）；这里只把结果转成
/// 视频域视图类型。`url` 为空表示分组标题，不可点击；"style" 五字段由 App 的
/// `explore_kind_flex` 排版。
List<VideoExploreKindView> parseVideoExploreKinds(String raw) {
  return [
    for (final entry in parseExploreKindsEntries(raw))
      VideoExploreKindView(
        title: entry.title,
        url: entry.url,
        paged: entry.paged,
        style: entry.style,
      ),
  ];
}
