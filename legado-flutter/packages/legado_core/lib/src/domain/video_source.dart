import 'dart:convert';

import 'row_utils.dart';
import 'source_kind.dart';
import 'source_login.dart';

/// 视频源登录回执在 `source_login` 表里的键。
///
/// 加 `video:` 前缀：同一地址完全可能同时是书源与视频源（站点既给书又给课），
/// 不带前缀会让两边的粘贴请求头互相覆盖。
String videoLoginKey(String videoSourceUrl) =>
    sourceLoginKey(SourceKind.video, videoSourceUrl);

/// 视频源脚本变量键（`java.put/get` 与 WebView 回导 token 共用）。
///
/// 用 `v_video_<url>_` 而不是书源同款的 `v_<url>_`：同一 URL 同时是书源与
/// 视频源时两边各有独立键空间，删源清理不会误删另一方的变量。
String videoVarKey(String videoSourceUrl, String key) =>
    'v_video_${videoSourceUrl}_$key';

/// v1 的旧脚本变量键（未分 kind）；读取时作为回落，写入一律用 [videoVarKey]。
String videoVarLegacyKey(String videoSourceUrl, String key) =>
    'v_${videoSourceUrl}_$key';

/// 视频源分组分隔符，与书源一致（`[,;，；]`）。
final RegExp splitVideoGroupRegex = RegExp('[,;，；]');

/// 视频源实体。
///
/// 与 [BookSource] 同构：规则块以**原始 JSON 字符串**存 TEXT，
/// `fromJson`/`toJson` 在 domain 层完成「整源 JSON ↔ 列」转换。
/// 表 `video_sources` 由 schema v4 建立，主键 `videoSourceUrl`。
class VideoSource {
  VideoSource({
    this.videoSourceUrl = '',
    this.videoSourceName = '',
    this.videoSourceGroup,
    this.enabled = true,
    this.enabledExplore = true,
    this.customOrder = 0,
    this.header,
    this.jsLib,
    this.loginUrl,
    this.loginUi,
    this.loginCheckJs,
    this.concurrentRate,
    this.searchUrl,
    this.exploreUrl,
    this.ruleVideoSearch,
    this.ruleVideoDetail,
    this.ruleVideoEpisodes,
    this.ruleVideoPlay,
    this.videoSourceComment,
    this.variableComment,
    this.lastUpdateTime = 0,
    this.respondTime = 180000,
  });

  static const String tableVideoSources = 'video_sources';

  static const String createSql = '''
CREATE TABLE IF NOT EXISTS `video_sources` (
  `videoSourceUrl` TEXT NOT NULL PRIMARY KEY,
  `videoSourceName` TEXT NOT NULL,
  `videoSourceGroup` TEXT,
  `enabled` INTEGER NOT NULL DEFAULT 1,
  `enabledExplore` INTEGER NOT NULL DEFAULT 1,
  `customOrder` INTEGER NOT NULL DEFAULT 0,
  `header` TEXT, `jsLib` TEXT,
  `loginUrl` TEXT, `loginUi` TEXT, `loginCheckJs` TEXT,
  `concurrentRate` TEXT,
  `searchUrl` TEXT, `exploreUrl` TEXT,
  `ruleVideoSearch` TEXT, `ruleVideoDetail` TEXT,
  `ruleVideoEpisodes` TEXT, `ruleVideoPlay` TEXT,
  `videoSourceComment` TEXT, `variableComment` TEXT,
  `lastUpdateTime` INTEGER NOT NULL DEFAULT 0,
  `respondTime` INTEGER NOT NULL DEFAULT 180000
)''';

  static const String createIndexSql =
      'CREATE INDEX IF NOT EXISTS `index_video_sources_group` '
      'ON `video_sources` (`videoSourceGroup`)';

  String videoSourceUrl;
  String videoSourceName;
  String? videoSourceGroup;
  bool enabled;
  bool enabledExplore;
  int customOrder;
  String? header;
  String? jsLib;

  /// 预留：v1 只存字段与声明式脚本可读，不接入 `SourceLogin.*`。
  String? loginUrl;
  String? loginUi;
  String? loginCheckJs;
  String? concurrentRate;
  String? searchUrl;
  String? exploreUrl;
  String? ruleVideoSearch;
  String? ruleVideoDetail;
  String? ruleVideoEpisodes;
  String? ruleVideoPlay;
  String? videoSourceComment;
  String? variableComment;

  /// Unix 毫秒，与书源一致。
  int lastUpdateTime;

  /// 超时阈值（毫秒），与书源一致。
  int respondTime;

  List<String> get groups {
    final raw = videoSourceGroup;
    if (raw == null) return const [];
    return raw
        .split(splitVideoGroupRegex)
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
  }

  String get displayNameGroup =>
      (videoSourceGroup == null || videoSourceGroup!.isEmpty)
          ? videoSourceName
          : '$videoSourceName ($videoSourceGroup)';

  factory VideoSource.fromRow(Map<String, Object?> row) => VideoSource(
        videoSourceUrl: asString(row['videoSourceUrl']),
        videoSourceName: asString(row['videoSourceName']),
        videoSourceGroup: asStringOrNull(row['videoSourceGroup']),
        enabled: asBool(row['enabled'], fallback: true),
        enabledExplore: asBool(row['enabledExplore'], fallback: true),
        customOrder: asInt(row['customOrder']),
        header: asStringOrNull(row['header']),
        jsLib: asStringOrNull(row['jsLib']),
        loginUrl: asStringOrNull(row['loginUrl']),
        loginUi: asStringOrNull(row['loginUi']),
        loginCheckJs: asStringOrNull(row['loginCheckJs']),
        concurrentRate: asStringOrNull(row['concurrentRate']),
        searchUrl: asStringOrNull(row['searchUrl']),
        exploreUrl: asStringOrNull(row['exploreUrl']),
        ruleVideoSearch: asStringOrNull(row['ruleVideoSearch']),
        ruleVideoDetail: asStringOrNull(row['ruleVideoDetail']),
        ruleVideoEpisodes: asStringOrNull(row['ruleVideoEpisodes']),
        ruleVideoPlay: asStringOrNull(row['ruleVideoPlay']),
        videoSourceComment: asStringOrNull(row['videoSourceComment']),
        variableComment: asStringOrNull(row['variableComment']),
        lastUpdateTime: asInt(row['lastUpdateTime']),
        respondTime: asInt(row['respondTime'], 180000),
      );

  Map<String, Object?> toRow() => {
        'videoSourceUrl': videoSourceUrl,
        'videoSourceName': videoSourceName,
        'videoSourceGroup': videoSourceGroup,
        'enabled': boolToInt(enabled),
        'enabledExplore': boolToInt(enabledExplore),
        'customOrder': customOrder,
        'header': header,
        'jsLib': jsLib,
        'loginUrl': loginUrl,
        'loginUi': loginUi,
        'loginCheckJs': loginCheckJs,
        'concurrentRate': concurrentRate,
        'searchUrl': searchUrl,
        'exploreUrl': exploreUrl,
        'ruleVideoSearch': ruleVideoSearch,
        'ruleVideoDetail': ruleVideoDetail,
        'ruleVideoEpisodes': ruleVideoEpisodes,
        'ruleVideoPlay': ruleVideoPlay,
        'videoSourceComment': videoSourceComment,
        'variableComment': variableComment,
        'lastUpdateTime': lastUpdateTime,
        'respondTime': respondTime,
      };

  static String? _jsonText(Object? value) {
    if (value == null) return null;
    if (value is String) return value;
    return jsonEncode(value);
  }

  factory VideoSource.fromJson(Map<String, Object?> json) => VideoSource(
        videoSourceUrl: asString(json['videoSourceUrl']),
        videoSourceName: asString(json['videoSourceName']),
        videoSourceGroup: asStringOrNull(json['videoSourceGroup']),
        enabled: asBool(json['enabled'], fallback: true),
        enabledExplore: asBool(json['enabledExplore'], fallback: true),
        customOrder: asInt(json['customOrder']),
        header: _jsonText(json['header']),
        jsLib: asStringOrNull(json['jsLib']),
        loginUrl: asStringOrNull(json['loginUrl']),
        loginUi: _jsonText(json['loginUi']),
        loginCheckJs: asStringOrNull(json['loginCheckJs']),
        concurrentRate: asStringOrNull(json['concurrentRate']),
        searchUrl: asStringOrNull(json['searchUrl']),
        exploreUrl: _jsonText(json['exploreUrl']),
        ruleVideoSearch: _jsonText(json['ruleVideoSearch']),
        ruleVideoDetail: _jsonText(json['ruleVideoDetail']),
        ruleVideoEpisodes: _jsonText(json['ruleVideoEpisodes']),
        ruleVideoPlay: _jsonText(json['ruleVideoPlay']),
        videoSourceComment: asStringOrNull(json['videoSourceComment']),
        variableComment: asStringOrNull(json['variableComment']),
        lastUpdateTime: asInt(json['lastUpdateTime']),
        respondTime: asInt(json['respondTime'], 180000),
      );

  Map<String, Object?> toJson() {
    Object? decode(String? text) {
      if (text == null) return null;
      try {
        return jsonDecode(text);
      } on FormatException {
        return text;
      }
    }

    return {
      'videoSourceUrl': videoSourceUrl,
      'videoSourceName': videoSourceName,
      'videoSourceGroup': videoSourceGroup,
      'enabled': enabled,
      'enabledExplore': enabledExplore,
      'customOrder': customOrder,
      'header': decode(header),
      'jsLib': jsLib,
      'loginUrl': loginUrl,
      'loginUi': decode(loginUi),
      'loginCheckJs': loginCheckJs,
      'concurrentRate': concurrentRate,
      'searchUrl': searchUrl,
      'exploreUrl': decode(exploreUrl),
      'ruleVideoSearch': decode(ruleVideoSearch),
      'ruleVideoDetail': decode(ruleVideoDetail),
      'ruleVideoEpisodes': decode(ruleVideoEpisodes),
      'ruleVideoPlay': decode(ruleVideoPlay),
      'videoSourceComment': videoSourceComment,
      'variableComment': variableComment,
      'lastUpdateTime': lastUpdateTime,
      'respondTime': respondTime,
    };
  }

  @override
  bool operator ==(Object other) =>
      other is VideoSource && other.videoSourceUrl == videoSourceUrl;

  @override
  int get hashCode => videoSourceUrl.hashCode;
}
