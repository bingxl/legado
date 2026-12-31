import 'dart:convert';

import 'import_failure.dart';
import 'row_utils.dart';
import 'video_source.dart';

/// 视频观看历史。
///
/// 主键 `(sourceUrl, workId)`；切集只更新 `epId`，`positionSec` 单位是**秒**
/// （与书籍阅读进度不同，后者是章节下标）。
class VideoHistoryEntry {
  VideoHistoryEntry({
    required this.sourceUrl,
    required this.workId,
    this.title,
    this.cover,
    this.epId,
    this.epTitle,
    this.positionSec = 0,
    this.durationSec = 0,
    required this.updatedAt,
  });

  static const String tableVideoHistory = 'video_history';

  static const String createSql = '''
CREATE TABLE IF NOT EXISTS `video_history` (
  `sourceUrl` TEXT NOT NULL,
  `workId` TEXT NOT NULL,
  `title` TEXT, `cover` TEXT,
  `epId` TEXT, `epTitle` TEXT,
  `positionSec` INTEGER NOT NULL DEFAULT 0,
  `durationSec` INTEGER NOT NULL DEFAULT 0,
  `updatedAt` INTEGER NOT NULL,
  PRIMARY KEY (`sourceUrl`, `workId`)
)''';

  static const String createIndexSql =
      'CREATE INDEX IF NOT EXISTS `index_video_history_updatedAt` '
      'ON `video_history` (`updatedAt`)';

  final String sourceUrl;
  final String workId;
  final String? title;
  final String? cover;
  final String? epId;
  final String? epTitle;
  final int positionSec;
  final int durationSec;
  final int updatedAt;

  factory VideoHistoryEntry.fromRow(Map<String, Object?> row) =>
      VideoHistoryEntry(
        sourceUrl: asString(row['sourceUrl']),
        workId: asString(row['workId']),
        title: asStringOrNull(row['title']),
        cover: asStringOrNull(row['cover']),
        epId: asStringOrNull(row['epId']),
        epTitle: asStringOrNull(row['epTitle']),
        positionSec: asInt(row['positionSec']),
        durationSec: asInt(row['durationSec']),
        updatedAt: asInt(row['updatedAt']),
      );

  Map<String, Object?> toRow() => {
        'sourceUrl': sourceUrl,
        'workId': workId,
        'title': title,
        'cover': cover,
        'epId': epId,
        'epTitle': epTitle,
        'positionSec': positionSec,
        'durationSec': durationSec,
        'updatedAt': updatedAt,
      };

  Map<String, Object?> toJson() => toRow();
}

/// 选集缓存（详情抓取后落盘，避免每次进详情页都重抓）。
class VideoEpisodeEntry {
  VideoEpisodeEntry({
    required this.sourceUrl,
    required this.workId,
    required this.epId,
    required this.idx,
    this.name,
    this.groupName,
    required this.updatedAt,
  });

  static const String tableVideoEpisodes = 'video_episodes';

  static const String createSql = '''
CREATE TABLE IF NOT EXISTS `video_episodes` (
  `sourceUrl` TEXT NOT NULL, `workId` TEXT NOT NULL, `epId` TEXT NOT NULL,
  `idx` INTEGER NOT NULL, `name` TEXT, `groupName` TEXT,
  `updatedAt` INTEGER NOT NULL,
  PRIMARY KEY (`sourceUrl`, `workId`, `epId`)
)''';

  final String sourceUrl;
  final String workId;
  final String epId;
  final int idx;
  final String? name;
  final String? groupName;
  final int updatedAt;

  factory VideoEpisodeEntry.fromRow(Map<String, Object?> row) =>
      VideoEpisodeEntry(
        sourceUrl: asString(row['sourceUrl']),
        workId: asString(row['workId']),
        epId: asString(row['epId']),
        idx: asInt(row['idx']),
        name: asStringOrNull(row['name']),
        groupName: asStringOrNull(row['groupName']),
        updatedAt: asInt(row['updatedAt']),
      );

  Map<String, Object?> toRow() => {
        'sourceUrl': sourceUrl,
        'workId': workId,
        'epId': epId,
        'idx': idx,
        'name': name,
        'groupName': groupName,
        'updatedAt': updatedAt,
      };
}

/// 离线下载任务（V4 启用）。
class VideoDownloadEntry {
  VideoDownloadEntry({
    this.id = 0,
    required this.sourceUrl,
    required this.workId,
    required this.epId,
    this.title,
    this.format,
    this.status = 'queued',
    this.totalBytes = 0,
    this.doneBytes = 0,
    this.path,
    this.error,
    required this.createdAt,
    required this.updatedAt,
  });

  static const String tableVideoDownloads = 'video_downloads';

  static const String createSql = '''
CREATE TABLE IF NOT EXISTS `video_downloads` (
  `id` INTEGER PRIMARY KEY AUTOINCREMENT,
  `sourceUrl` TEXT NOT NULL, `workId` TEXT NOT NULL, `epId` TEXT NOT NULL,
  `title` TEXT, `format` TEXT,
  `status` TEXT NOT NULL DEFAULT 'queued',
  `totalBytes` INTEGER NOT NULL DEFAULT 0, `doneBytes` INTEGER NOT NULL DEFAULT 0,
  `path` TEXT, `error` TEXT,
  `createdAt` INTEGER NOT NULL, `updatedAt` INTEGER NOT NULL
)''';

  int id;
  final String sourceUrl;
  final String workId;
  final String epId;
  final String? title;
  final String? format;
  String status;
  int totalBytes;
  int doneBytes;
  String? path;
  String? error;
  final int createdAt;
  int updatedAt;

  factory VideoDownloadEntry.fromRow(Map<String, Object?> row) =>
      VideoDownloadEntry(
        id: asInt(row['id']),
        sourceUrl: asString(row['sourceUrl']),
        workId: asString(row['workId']),
        epId: asString(row['epId']),
        title: asStringOrNull(row['title']),
        format: asStringOrNull(row['format']),
        status: asString(row['status'], 'queued'),
        totalBytes: asInt(row['totalBytes']),
        doneBytes: asInt(row['doneBytes']),
        path: asStringOrNull(row['path']),
        error: asStringOrNull(row['error']),
        createdAt: asInt(row['createdAt']),
        updatedAt: asInt(row['updatedAt']),
      );

  Map<String, Object?> toRow() => {
        if (id != 0) 'id': id,
        'sourceUrl': sourceUrl,
        'workId': workId,
        'epId': epId,
        'title': title,
        'format': format,
        'status': status,
        'totalBytes': totalBytes,
        'doneBytes': doneBytes,
        'path': path,
        'error': error,
        'createdAt': createdAt,
        'updatedAt': updatedAt,
      };

  Map<String, Object?> toJson() => {
        'id': id,
        ...toRow(),
      };
}

/// 视频源精简视图（`Video.Source.List`，不含 raw）。
class VideoSourceView {
  const VideoSourceView({
    required this.videoSourceUrl,
    required this.videoSourceName,
    this.videoSourceGroup,
    required this.enabled,
    required this.enabledExplore,
    required this.customOrder,
    required this.hasExploreUrl,
    required this.hasSearchUrl,
    required this.hasLoginUrl,
    required this.lastUpdateTime,
    required this.respondTime,
  });

  final String videoSourceUrl;
  final String videoSourceName;
  final String? videoSourceGroup;
  final bool enabled;
  final bool enabledExplore;
  final int customOrder;
  final bool hasExploreUrl;
  final bool hasSearchUrl;
  final bool hasLoginUrl;
  final int lastUpdateTime;
  final int respondTime;

  factory VideoSourceView.of(VideoSource s) => VideoSourceView(
        videoSourceUrl: s.videoSourceUrl,
        videoSourceName: s.videoSourceName,
        videoSourceGroup: s.videoSourceGroup,
        enabled: s.enabled,
        enabledExplore: s.enabledExplore,
        customOrder: s.customOrder,
        hasExploreUrl: (s.exploreUrl ?? '').trim().isNotEmpty,
        hasSearchUrl: (s.searchUrl ?? '').trim().isNotEmpty,
        hasLoginUrl: (s.loginUrl ?? '').trim().isNotEmpty,
        lastUpdateTime: s.lastUpdateTime,
        respondTime: s.respondTime,
      );

  Map<String, Object?> toJson() => {
        'videoSourceUrl': videoSourceUrl,
        'videoSourceName': videoSourceName,
        'videoSourceGroup': videoSourceGroup,
        'enabled': enabled,
        'enabledExplore': enabledExplore,
        'customOrder': customOrder,
        'hasExploreUrl': hasExploreUrl,
        'hasSearchUrl': hasSearchUrl,
        'hasLoginUrl': hasLoginUrl,
        'lastUpdateTime': lastUpdateTime,
        'respondTime': respondTime,
      };
}

/// 发现分类项。`url` 为空表示分组标题，不可点击。
class VideoExploreKindView {
  const VideoExploreKindView({
    required this.title,
    required this.url,
    this.paged = true,
    this.style = const {},
  });

  final String title;
  final String url;
  final bool paged;
  final Map<String, Object?> style;

  bool get isGroup => url.trim().isEmpty;

  Map<String, Object?> toJson() => {
        'title': title,
        'url': url,
        'paged': paged,
        'group': isGroup,
        'style': style,
      };
}

/// 搜索 / 发现结果中的作品。
class VideoWorkView {
  const VideoWorkView({
    required this.sourceUrl,
    required this.sourceName,
    required this.workUrl,
    required this.name,
    this.cover = '',
    this.intro = '',
    this.tags = '',
    this.remark = '',
  });

  final String sourceUrl;
  final String sourceName;
  final String workUrl;
  final String name;
  final String cover;
  final String intro;
  final String tags;
  final String remark;

  Map<String, Object?> toJson() => {
        'sourceUrl': sourceUrl,
        'sourceName': sourceName,
        'workUrl': workUrl,
        'name': name,
        'cover': cover,
        'intro': intro,
        'tags': tags,
        'remark': remark,
      };
}

/// 选集项。
class VideoEpisodeView {
  const VideoEpisodeView({
    required this.epId,
    required this.name,
    this.group = '默认',
    this.index = 0,
  });

  final String epId;
  final String name;
  final String group;
  final int index;

  Map<String, Object?> toJson() => {
        'epId': epId,
        'name': name,
        'group': group,
        'index': index,
      };
}

/// 作品详情 + 选集列表。
class VideoDetailView {
  const VideoDetailView({
    required this.sourceUrl,
    required this.sourceName,
    required this.workUrl,
    required this.name,
    this.cover = '',
    this.intro = '',
    this.tags = '',
    this.actor = '',
    this.director = '',
    this.year = '',
    this.area = '',
    this.remark = '',
    this.episodes = const [],
  });

  final String sourceUrl;
  final String sourceName;
  final String workUrl;
  final String name;
  final String cover;
  final String intro;
  final String tags;
  final String actor;
  final String director;
  final String year;
  final String area;
  final String remark;
  final List<VideoEpisodeView> episodes;

  Map<String, Object?> toJson() => {
        'sourceUrl': sourceUrl,
        'sourceName': sourceName,
        'workUrl': workUrl,
        'name': name,
        'cover': cover,
        'intro': intro,
        'tags': tags,
        'actor': actor,
        'director': director,
        'year': year,
        'area': area,
        'remark': remark,
        'episodes': [for (final e in episodes) e.toJson()],
      };
}

/// 源返回的候选媒体流（内核内部，绝不直接下发给 UI）。
///
/// `manifestDecrypt` / `keyDecrypt` 是书源声明的**响应解密钩子**（规则串，
/// 通常为 `@js:`）：媒体代理拉到上游清单 / HLS 密钥后，把原文作为 `result`
/// 交给钩子求值，用返回值替换响应体。站点加密算法留在书源里，内核只提供
/// 通用执行机制；未声明钩子时走原样透传。
class VideoStream {
  const VideoStream({
    required this.url,
    this.format = 'mp4',
    this.label,
    this.quality,
    this.preferred = false,
    this.headers = const {},
    this.mirrors = const [],
    this.keys,
    this.iv,
    this.manifestDecrypt = '',
    this.keyDecrypt = '',
  });

  final String url;
  final String format;
  final String? label;
  final int? quality;
  final bool preferred;
  final Map<String, String> headers;
  final List<String> mirrors;
  final Map<String, String>? keys;
  final String? iv;

  /// 清单（m3u8）响应解密钩子规则串；空串=不钩。
  final String manifestDecrypt;

  /// HLS 密钥（`#EXT-X-KEY` URI）响应解密钩子规则串；空串=不钩。
  final String keyDecrypt;

  factory VideoStream.fromMap(Map<String, Object?> map) => VideoStream(
        url: asString(map['url']),
        format: asString(map['format'], 'mp4').toLowerCase().trim(),
        label: asStringOrNull(map['label']),
        quality: map['quality'] == null ? null : asInt(map['quality']),
        preferred: asBool(map['preferred']),
        headers: {
          for (final entry in map.entries)
            if (_allowedHeader(entry.key) && '${entry.value}'.trim().isNotEmpty)
              entry.key: '${entry.value}'.trim(),
        },
        mirrors: [
          for (final item in (map['mirrors'] is List ? map['mirrors'] as List : const []))
            '$item'.trim(),
        ],
        keys: map['keys'] is Map
            ? {
                for (final entry in (map['keys'] as Map).entries)
                  '${entry.key}': '${entry.value}',
              }
            : null,
        iv: asStringOrNull(map['iv']),
        manifestDecrypt: parseDecryptRule(map['decrypt'], 'manifest'),
        keyDecrypt: parseDecryptRule(map['decrypt'], 'key'),
      );

  static bool _allowedHeader(String key) {
    final lower = key.toLowerCase();
    return lower == 'referer' ||
        lower == 'user-agent' ||
        lower == 'origin' ||
        lower.startsWith('x-');
  }

  Map<String, Object?> toJson() => {
        'url': url,
        'format': format,
        'label': label,
        'quality': quality,
        'preferred': preferred,
        'headers': headers,
        'mirrors': mirrors,
        'keys': keys,
        'iv': iv,
        'decrypt': manifestDecrypt.isEmpty && keyDecrypt.isEmpty
            ? null
            : {
                if (manifestDecrypt.isNotEmpty) 'manifest': manifestDecrypt,
                if (keyDecrypt.isNotEmpty) 'key': keyDecrypt,
              },
      };
}

/// `decrypt` 钩子规则最大长度；超过视为无效（避免源内嵌超大脚本拖垮代理）。
const int maxDecryptRuleLength = 32 * 1024;

/// 从候选流的 `decrypt` 对象取某类钩子（`manifest` / `key`）；非法值返回空串。
String parseDecryptRule(Object? block, String key) {
  if (block is! Map) return '';
  final value = block[key];
  if (value is! String) return '';
  final trimmed = value.trim();
  if (trimmed.isEmpty || trimmed.length > maxDecryptRuleLength) return '';
  return trimmed;
}

/// 下发给 UI/播放页的候选流视图（剥离上游原始 URL 与密钥）。
class VideoStreamView {
  const VideoStreamView({
    required this.index,
    required this.format,
    this.label,
    this.quality,
    this.preferred = false,
  });

  final int index;
  final String format;
  final String? label;
  final int? quality;
  final bool preferred;

  Map<String, Object?> toJson() => {
        'index': index,
        'format': format,
        'label': label,
        'quality': quality,
        'preferred': preferred,
      };
}

/// `Video.Play` 返回：会话入口与候选流视图。
class VideoPlayResult {
  const VideoPlayResult({
    required this.sessionId,
    required this.entryUrl,
    required this.format,
    required this.streams,
    required this.selectedIndex,
    this.workTitle = '',
    this.epTitle = '',
    this.error,
  });

  final String sessionId;
  final String entryUrl;
  final String format;
  final List<VideoStreamView> streams;
  final int selectedIndex;
  final String workTitle;
  final String epTitle;
  final String? error;

  Map<String, Object?> toJson() => {
        'sessionId': sessionId,
        'entryUrl': entryUrl,
        'format': format,
        'streams': [for (final s in streams) s.toJson()],
        'selectedIndex': selectedIndex,
        'workTitle': workTitle,
        'epTitle': epTitle,
        'error': error,
      };
}

/// 会话统计。
class VideoSessionStats {
  const VideoSessionStats({
    this.segments = 0,
    this.bytes = 0,
    this.cacheHits = 0,
    this.errors = 0,
  });

  final int segments;
  final int bytes;
  final int cacheHits;
  final int errors;

  Map<String, Object?> toJson() => {
        'segments': segments,
        'bytes': bytes,
        'cacheHits': cacheHits,
        'errors': errors,
      };
}

/// 历史视图。
class VideoHistoryView {
  const VideoHistoryView({
    required this.sourceUrl,
    required this.workId,
    this.title,
    this.cover,
    this.epId,
    this.epTitle,
    this.positionSec = 0,
    this.durationSec = 0,
    this.updatedAt = 0,
  });

  final String sourceUrl;
  final String workId;
  final String? title;
  final String? cover;
  final String? epId;
  final String? epTitle;
  final int positionSec;
  final int durationSec;
  final int updatedAt;

  factory VideoHistoryView.of(VideoHistoryEntry e) => VideoHistoryView(
        sourceUrl: e.sourceUrl,
        workId: e.workId,
        title: e.title,
        cover: e.cover,
        epId: e.epId,
        epTitle: e.epTitle,
        positionSec: e.positionSec,
        durationSec: e.durationSec,
        updatedAt: e.updatedAt,
      );

  Map<String, Object?> toJson() => {
        'sourceUrl': sourceUrl,
        'workId': workId,
        'title': title,
        'cover': cover,
        'epId': epId,
        'epTitle': epTitle,
        'positionSec': positionSec,
        'durationSec': durationSec,
        'updatedAt': updatedAt,
      };
}

/// 导入 / 校验结果。
///
/// `added/updated/failed/errors` 是 v1 契约字段（旧 UI/脚本照常读）；
/// `skipped` 与结构化的 `failures` 为统一导入管线新增（对齐书源 `SourceImportResult`）。
class VideoImportResult {
  const VideoImportResult({
    this.added = 0,
    this.updated = 0,
    this.failed = 0,
    this.skipped = 0,
    this.errors = const [],
    this.failures = const [],
    this.sources = const [],
  });

  final int added;
  final int updated;
  final int failed;
  final int skipped;
  final List<String> errors;

  /// 结构化失败条目（`{name,url,reason}`），与书源导入结果同形。
  final List<ImportFailure> failures;

  /// 本次成功新增/更新的视频源简报。
  final List<VideoSourceView> sources;

  Map<String, Object?> toJson() => {
        'added': added,
        'updated': updated,
        'failed': failed,
        'skipped': skipped,
        'errors': errors,
        'failures': [for (final failure in failures) failure.toJson()],
        'sources': [for (final source in sources) source.toJson()],
      };
}

class VideoValidationResult {
  const VideoValidationResult({required this.ok, this.errors = const []});

  final bool ok;
  final List<String> errors;

  Map<String, Object?> toJson() => {
        'ok': ok,
        'errors': errors,
      };
}

/// 把源返回的 `streams` 原始 JSON 文本宽松解析成 Map 列表。
List<Map<String, Object?>> decodeStreamMaps(Object? raw) {
  if (raw == null) return const [];
  Object? value = raw;
  if (value is String) {
    final text = value.trim();
    if (text.isEmpty) return const [];
    if (text.startsWith('{') || text.startsWith('[')) {
      try {
        value = jsonDecode(text);
      } on FormatException {
        return const [];
      }
    } else {
      return [{'url': text}];
    }
  }
  if (value is Map) {
    if (value.containsKey('url')) return [value.cast<String, Object?>()];
    if (value['streams'] is List) {
      value = value['streams'];
    } else {
      return const [];
    }
  }
  if (value is List) {
    final out = <Map<String, Object?>>[];
    for (final item in value) {
      if (item is Map) {
        out.add(item.cast<String, Object?>());
      } else if (item is String && item.trim().isNotEmpty) {
        out.add({'url': item.trim()});
      }
    }
    return out;
  }
  return const [];
}
