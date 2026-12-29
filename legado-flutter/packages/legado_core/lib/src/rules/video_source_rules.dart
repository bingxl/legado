/// 视频源规则块（与书源 `JsonRuleBlock` 同风格）。
///
/// 四个规则块都以原始 JSON 字符串落库，解析一律宽松：
/// 缺失、非对象、非字符串不抛异常，按空串处理；数字/布尔按 Gson 语义转字符串。
library;

import 'dart:convert';

import 'source_rules.dart' show JsonRuleBlock, jsonString;

Map<String, Object?> _decodeRuleMap(String? raw) {
  final text = (raw ?? '').trim();
  if (text.isEmpty) return const <String, Object?>{};
  try {
    final decoded = jsonDecode(text);
    return decoded is Map ? decoded.cast<String, Object?>() : <String, Object?>{};
  } on FormatException {
    return <String, Object?>{};
  }
}

/// 搜索 / 发现条目规则（`ruleVideoSearch`）。
class VideoSearchRule extends JsonRuleBlock {
  const VideoSearchRule({
    this.list = '',
    this.name = '',
    this.cover = '',
    this.intro = '',
    this.tags = '',
    this.url = '',
    this.remark = '',
    this.checkKeyWord = '',
  });

  factory VideoSearchRule.fromJson(Map<String, Object?> json) => VideoSearchRule(
        list: jsonString(json['list']) ?? '',
        name: jsonString(json['name']) ?? '',
        cover: jsonString(json['cover']) ?? '',
        intro: jsonString(json['intro']) ?? '',
        tags: jsonString(json['tags']) ?? '',
        url: jsonString(json['url']) ?? '',
        remark: jsonString(json['remark']) ?? '',
        checkKeyWord: jsonString(json['checkKeyWord']) ?? '',
      );

  factory VideoSearchRule.fromJsonText(String? raw) =>
      VideoSearchRule.fromJson(_decodeRuleMap(raw));

  final String list;
  final String name;
  final String cover;
  final String intro;
  final String tags;
  final String url;
  final String remark;
  final String checkKeyWord;

  @override
  Map<String, Object?> toJson() => {
        'list': list,
        'name': name,
        'cover': cover,
        'intro': intro,
        'tags': tags,
        'url': url,
        'remark': remark,
        'checkKeyWord': checkKeyWord,
      };
}

/// 作品详情规则（`ruleVideoDetail`）。
class VideoDetailRule extends JsonRuleBlock {
  const VideoDetailRule({
    this.init = '',
    this.name = '',
    this.cover = '',
    this.intro = '',
    this.tags = '',
    this.actor = '',
    this.director = '',
    this.year = '',
    this.area = '',
    this.remark = '',
  });

  factory VideoDetailRule.fromJson(Map<String, Object?> json) => VideoDetailRule(
        init: jsonString(json['init']) ?? '',
        name: jsonString(json['name']) ?? '',
        cover: jsonString(json['cover']) ?? '',
        intro: jsonString(json['intro']) ?? '',
        tags: jsonString(json['tags']) ?? '',
        actor: jsonString(json['actor']) ?? '',
        director: jsonString(json['director']) ?? '',
        year: jsonString(json['year']) ?? '',
        area: jsonString(json['area']) ?? '',
        remark: jsonString(json['remark']) ?? '',
      );

  factory VideoDetailRule.fromJsonText(String? raw) =>
      VideoDetailRule.fromJson(_decodeRuleMap(raw));

  final String init;
  final String name;
  final String cover;
  final String intro;
  final String tags;
  final String actor;
  final String director;
  final String year;
  final String area;
  final String remark;

  @override
  Map<String, Object?> toJson() => {
        'init': init,
        'name': name,
        'cover': cover,
        'intro': intro,
        'tags': tags,
        'actor': actor,
        'director': director,
        'year': year,
        'area': area,
        'remark': remark,
      };
}

/// 选集规则（`ruleVideoEpisodes`）。
class VideoEpisodesRule extends JsonRuleBlock {
  const VideoEpisodesRule({
    this.list = '',
    this.name = '',
    this.url = '',
    this.group = '',
  });

  factory VideoEpisodesRule.fromJson(Map<String, Object?> json) =>
      VideoEpisodesRule(
        list: jsonString(json['list']) ?? '',
        name: jsonString(json['name']) ?? '',
        url: jsonString(json['url']) ?? '',
        group: jsonString(json['group']) ?? '',
      );

  factory VideoEpisodesRule.fromJsonText(String? raw) =>
      VideoEpisodesRule.fromJson(_decodeRuleMap(raw));

  final String list;
  final String name;
  final String url;
  final String group;

  @override
  Map<String, Object?> toJson() => {
        'list': list,
        'name': name,
        'url': url,
        'group': group,
      };
}

/// 取流规则（`ruleVideoPlay`）。
class VideoPlayRule extends JsonRuleBlock {
  const VideoPlayRule({
    this.streams = '',
    this.webView = '',
  });

  factory VideoPlayRule.fromJson(Map<String, Object?> json) => VideoPlayRule(
        streams: jsonString(json['streams']) ?? '',
        webView: jsonString(json['webView']) ?? '',
      );

  factory VideoPlayRule.fromJsonText(String? raw) =>
      VideoPlayRule.fromJson(_decodeRuleMap(raw));

  /// 候选流规则：可求值为 URL 字符串、数组、包装对象或 `@js:`/`<js>` 脚本。
  final String streams;

  /// 预留 V4：`webView` 兜底。
  final String webView;

  @override
  Map<String, Object?> toJson() => {
        'streams': streams,
        'webView': webView,
      };
}
