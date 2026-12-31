import 'dart:convert';

import '../../domain/domain.dart';
import '../../kernel/errors.dart';
import '../../net/net.dart';
import '../../rules/video_source_rules.dart';
import '../../store/store.dart';
import '../../util/net_guard.dart';
import '../source/source_import_core.dart';
import 'video_explore_kinds.dart';

/// 视频源本地管理：增删改查、校验、导入导出、开关。
///
/// 导入解析（宽松 JSON、包装键、逐行 URL、多文件）与书源共用
/// [SourceTextParser] / [fetchSourceTextFromUrl]；`importText` / `importManyBase64`
/// / `importFromUrl` 与书源 `SourceIoService` 同一形态。
class VideoSourceService {
  VideoSourceService(
    this._daos, {
    this.allowLocal = false,
    NetClient? net,
    this.importMaxBytes = 8 * 1024 * 1024,
  })  : _net = net ?? NetClient(),
        _ownsNet = net == null;

  final StoreDaos _daos;

  /// 仅用于本地假站单测 / 开发验流；生产路径恒为 false。
  final bool allowLocal;

  final NetClient _net;
  final bool _ownsNet;

  /// URL 导入正文大小上限（字节）；防止订阅地址返回超大文件打爆内存。
  final int importMaxBytes;

  void close() {
    if (_ownsNet) _net.close();
  }

  List<VideoSourceView> list(String group) {
    var sources = _daos.videoSource.all;
    final g = group.trim();
    if (g.isNotEmpty) {
      sources = sources.where((s) => s.groups.contains(g)).toList();
    }
    return [for (final s in sources) VideoSourceView.of(s)];
  }

  /// 返回整源 JSON 字符串（`Video.Source.Get`）。不存在抛 [ErrorCode.notFound]。
  String get(String url) {
    final source = _require(url);
    return jsonEncode(source.toJson());
  }

  VideoSourceView save(String raw) {
    final source = _parse(raw);
    final errors = validateSource(source);
    if (errors.isNotEmpty) {
      throw LegadoException(ErrorCode.invalid, errors.join('; '));
    }
    final old = _daos.videoSource.getByUrl(source.videoSourceUrl);
    source.lastUpdateTime = DateTime.now().millisecondsSinceEpoch;
    _daos.videoSource.upsert(source);
    // 发现分类缓存按 md5(源地址 + exploreUrl) 落盘；规则或地址变了旧键就再也读不到。
    if (old != null) {
      for (final url in <String?>[old.exploreUrl, source.exploreUrl]) {
        final rule = (url ?? '').trim();
        if (rule.isEmpty) continue;
        _daos.cache.delete(VideoKindCache.keyOf(old.videoSourceUrl, rule));
        if (old.videoSourceUrl != source.videoSourceUrl) {
          _daos.cache.delete(VideoKindCache.keyOf(source.videoSourceUrl, rule));
        }
      }
    }
    return VideoSourceView.of(source);
  }

  /// 删除源并清理它留下的持久化数据（选集缓存、脚本变量、源变量、发现分类
  /// 缓存、登录回执）。
  ///
  /// 与书源 `SourceService._purge` 对齐；视频源 v1 漏了后几项，统一后补上。
  void delete(String url) {
    final source = _require(url);
    final key = source.videoSourceUrl;
    _daos.db.execute('BEGIN');
    try {
      _daos.videoSource.delete(key);
      _daos.videoEpisode.deleteBySource(key);
      _daos.db.execute('COMMIT');
    } catch (e) {
      _daos.db.execute('ROLLBACK');
      rethrow;
    }
    // 本 kind 的脚本变量（v_video_<url>_*）。旧键 v_<url>_* 与书源共享命名空间，
    // 仅当同地址不是书源时才清，避免误删书源变量。
    _daos.cache.deleteTextPrefix('v_video_${key}_');
    if (_daos.bookSource.getBookSource(key) == null) {
      _daos.cache.deleteTextPrefix('v_${key}_');
    }
    _daos.cache.delete('videoSourceVariable_$key');
    final explore = (source.exploreUrl ?? '').trim();
    if (explore.isNotEmpty) {
      _daos.cache.delete(VideoKindCache.keyOf(key, explore));
    }
    _daos.sourceLogin.deleteFor(SourceKind.video, key);
  }

  void setEnabled(String url, bool enabled) {
    _require(url);
    _daos.videoSource.setEnabled(url, enabled);
  }

  void setExploreEnabled(String url, bool enabled) {
    _require(url);
    _daos.videoSource.setExploreEnabled(url, enabled);
  }

  VideoValidationResult validate(String raw) {
    try {
      final source = _parse(raw);
      final errors = validateSource(source);
      return VideoValidationResult(ok: errors.isEmpty, errors: errors);
    } on LegadoException catch (e) {
      return VideoValidationResult(ok: false, errors: [e.message]);
    }
  }

  /// 检查规则块 JSON 可解析、源地址为公网 HTTPS、`ruleVideoPlay.streams` 非空。
  List<String> validateSource(VideoSource source) {
    final errors = <String>[];
    if (source.videoSourceUrl.isEmpty) {
      errors.add('缺少 videoSourceUrl');
    } else if (!isPublicHttpsUrl(source.videoSourceUrl, allowLocal: allowLocal)) {
      errors.add('videoSourceUrl 必须是公网 HTTPS 地址');
    }
    for (final entry in {
      'ruleVideoSearch': source.ruleVideoSearch,
      'ruleVideoDetail': source.ruleVideoDetail,
      'ruleVideoEpisodes': source.ruleVideoEpisodes,
      'ruleVideoPlay': source.ruleVideoPlay,
    }.entries) {
      if (entry.value == null || entry.value!.trim().isEmpty) continue;
      final text = entry.value!.trim();
      if (!(text.startsWith('{') && text.endsWith('}'))) {
        errors.add('${entry.key} 必须是 JSON 对象');
        continue;
      }
      try {
        final decoded = jsonDecode(text);
        if (decoded is! Map) errors.add('${entry.key} 必须是 JSON 对象');
      } on FormatException {
        errors.add('${entry.key} JSON 解析失败');
      }
    }
    final play = VideoPlayRule.fromJsonText(source.ruleVideoPlay);
    if (play.streams.trim().isEmpty) {
      errors.add('ruleVideoPlay.streams 不能为空');
    }
    return errors;
  }

  /// 契约入口：base64 编码的源文本导入（JSON 数组 / 单对象 / 包装对象）。
  ///
  /// 默认 [overwrite]=true 保持 v1 行为（同地址已存在则更新）；传 false 时跳过。
  /// 同步返回以兼容既有契约与单测（落库本身是同步的）。
  VideoImportResult importBase64(
    String data, {
    bool overwrite = true,
  }) {
    final decodedText = _decodeBase64(data.trim());
    if (decodedText == null) {
      return const VideoImportResult(
        failed: 1,
        errors: ['base64 解码失败'],
        failures: [ImportFailure(reason: 'base64 解码失败')],
      );
    }
    return importManyTexts([decodedText], overwrite: overwrite);
  }

  /// 导入一段视频源文本（与书源 `SourceIoService.importText` 同一解析器）。
  VideoImportResult importText(
    String text, {
    bool overwrite = true,
  }) =>
      importManyTexts([text], overwrite: overwrite);

  /// 多段文本一次导入（多文件场景），整批一个事务。
  VideoImportResult importManyTexts(
    List<String> texts, {
    bool overwrite = true,
    List<String> labels = const [],
  }) {
    final parsed = SourceTextParser.parseMany(
      texts,
      labels: labels,
      wrapperKeys: SourceTextParser.videoWrapperKeys,
    );
    final maps = parsed.maps;
    final failures = [...parsed.failures];
    final lineSkipped = parsed.skippedUrlLines;
    if (maps.isEmpty && failures.isEmpty && lineSkipped == 0) {
      return const VideoImportResult(
        failed: 1,
        errors: ['没有找到任何视频源'],
        failures: [ImportFailure(reason: '没有找到任何视频源')],
      );
    }
    return _persist(
      maps,
      overwrite: overwrite,
      lineSkipped: lineSkipped,
      failures: failures,
    );
  }

  /// 契约入口：多段 base64 文本一次导入（App 多文件导入）。
  VideoImportResult importManyBase64(
    List<String> dataList, {
    bool overwrite = true,
    List<String> labels = const [],
  }) {
    final texts = <String>[];
    final keptLabels = <String>[];
    final failures = <ImportFailure>[];
    final errors = <String>[];
    for (var i = 0; i < dataList.length; i++) {
      final raw = i < labels.length ? labels[i].trim() : '';
      final label = raw.isEmpty ? '第 ${i + 1} 个文件' : raw;
      final text = _decodeBase64(dataList[i].trim());
      if (text == null) {
        const reason = 'base64 解码失败';
        failures.add(ImportFailure(name: label, reason: reason));
        errors.add('$label: $reason');
        continue;
      }
      texts.add(text);
      keptLabels.add(label);
    }
    if (texts.isEmpty) {
      return VideoImportResult(
        failed: failures.length,
        errors: errors,
        failures: failures,
      );
    }
    final merged = importManyTexts(
      texts,
      overwrite: overwrite,
      labels: keptLabels,
    );
    return VideoImportResult(
      added: merged.added,
      updated: merged.updated,
      failed: merged.failed + failures.length,
      skipped: merged.skipped,
      errors: [...errors, ...merged.errors],
      failures: [...failures, ...merged.failures],
      sources: merged.sources,
    );
  }

  /// 从 URL 拉取并导入（视频源的 `视频源 JSON 地址` / 订阅地址）。
  Future<VideoImportResult> importFromUrl(
    String url, {
    bool overwrite = true,
  }) async {
    final text = await fetchSourceTextFromUrl(
      _net,
      url,
      maxBytes: importMaxBytes,
    );
    return importText(text, overwrite: overwrite);
  }

  VideoImportResult _persist(
    List<Map<String, Object?>> maps, {
    required bool overwrite,
    required int lineSkipped,
    required List<ImportFailure> failures,
  }) {
    var added = 0, updated = 0, skipped = 0;
    final touched = <VideoSource>[];
    final now = DateTime.now().millisecondsSinceEpoch;
    _daos.db.execute('BEGIN');
    try {
      for (var i = 0; i < maps.length; i++) {
        final map = maps[i];
        final fallbackName = _textOf(map['videoSourceName']);
        final fallbackUrl = _textOf(map['videoSourceUrl']);
        try {
          final source = _sourceFrom(map);
          if (source.videoSourceUrl.trim().isEmpty) {
            failures.add(ImportFailure(
              name: fallbackName,
              url: fallbackUrl,
              reason: '缺少 videoSourceUrl',
            ));
            continue;
          }
          final validation = validateSource(source);
          if (validation.isNotEmpty) {
            failures.add(ImportFailure(
              name: fallbackName,
              url: fallbackUrl,
              reason: validation.join('; '),
            ));
            continue;
          }
          final exists = _daos.videoSource.getByUrl(source.videoSourceUrl) != null;
          if (exists && !overwrite) {
            skipped++;
            continue;
          }
          source.lastUpdateTime = now;
          _daos.videoSource.upsert(source);
          touched.add(source);
          if (exists) {
            updated++;
          } else {
            added++;
          }
        } catch (e) {
          failures.add(ImportFailure(
            name: fallbackName,
            url: fallbackUrl,
            reason: '$e',
          ));
        }
      }
      _daos.db.execute('COMMIT');
    } catch (e) {
      _daos.db.execute('ROLLBACK');
      rethrow;
    }
    return VideoImportResult(
      added: added,
      updated: updated,
      failed: failures.length,
      skipped: skipped + lineSkipped,
      errors: [for (final f in failures) '${f.name.isEmpty ? f.url : f.name}: ${f.reason}'],
      failures: failures,
      sources: [for (final s in touched) VideoSourceView.of(s)],
    );
  }

  /// 导出逗号分隔的源；空串表示全部。返回 base64 的 JSON 数组。
  String export(String urls) {
    final all = _daos.videoSource.all;
    final wanted = urls
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet();
    final picked =
        wanted.isEmpty ? all : all.where((s) => wanted.contains(s.videoSourceUrl)).toList();
    return base64Encode(utf8.encode(jsonEncode([for (final s in picked) s.toJson()])));
  }

  /// 视频源变量（`variableComment` 对应的 JSON 文本，抓取时供 `{{变量}}` 读取）。
  ///
  /// 键沿用 v1 的 `videoSourceVariable_<url>`，与书源 `sourceVariable_<url>`
  /// 分开，同一 URL 双身份时互不覆盖。
  Map<String, Object?> getVariable(String url) {
    final source = _require(url);
    final raw = _daos.cache
            .get('videoSourceVariable_${source.videoSourceUrl}')
            ?.value ??
        '';
    return <String, Object?>{
      'sourceId': 0,
      'name': source.videoSourceName,
      'url': source.videoSourceUrl,
      'variable': raw.isEmpty ? '{}' : raw,
      'comment': source.variableComment ?? '',
    };
  }

  void setVariable(String url, String variable) {
    final source = _require(url);
    final key = 'videoSourceVariable_${source.videoSourceUrl}';
    if (variable.trim().isEmpty) {
      _daos.cache.delete(key);
    } else {
      _daos.cache.put(key, variable);
    }
  }

  VideoSource getByUrlOrThrow(String url) => _require(url);

  VideoSource _require(String url) {
    final source = _daos.videoSource.getByUrl(url.trim());
    if (source == null) {
      throw LegadoException(ErrorCode.notFound, '视频源不存在: $url');
    }
    return source;
  }

  String? _decodeBase64(String data) {
    try {
      return utf8.decode(base64Decode(data), allowMalformed: true);
    } on FormatException {
      return null;
    }
  }

  /// 单条视频源构造；兼容 `{...字段..., "raw": {...}}` 包装与顶层 `url` 兜底
  /// （与书源 `SourceIoService._sourceFrom` 同一套宽松口径）。
  VideoSource _sourceFrom(Map<String, Object?> map) {
    final raw = map['raw'];
    final base = switch (raw) {
      Map() => raw.cast<String, Object?>(),
      String() when raw.trim().startsWith('{') => _tryDecodeMap(raw),
      _ => map,
    };
    final merged = raw == null || identical(base, map) ? base : {...base, ...map};
    final source = VideoSource.fromJson(merged);
    if (source.videoSourceUrl.trim().isEmpty) {
      final fallback = _textOf(merged['url']).trim();
      source.videoSourceUrl = fallback.isEmpty ? _textOf(map['url']).trim() : fallback;
    }
    return source;
  }

  static Map<String, Object?> _tryDecodeMap(String text) {
    try {
      final decoded = jsonDecode(lenientJson(text));
      if (decoded is Map) return decoded.cast<String, Object?>();
    } on FormatException {
      // 落到空 map，调用方按「缺少 videoSourceUrl」报错。
    }
    return <String, Object?>{};
  }

  static String _textOf(Object? value) {
    if (value == null) return '';
    if (value is String) return value;
    return value.toString();
  }

  VideoSource _parse(String raw) {
    final text = raw.trim();
    if (text.isEmpty) {
      throw const LegadoException(ErrorCode.invalid, '视频源 JSON 不能为空');
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException catch (e) {
      throw LegadoException(ErrorCode.invalid, '视频源 JSON 解析失败: ${e.message}');
    }
    if (decoded is! Map) {
      throw const LegadoException(ErrorCode.invalid, '视频源 JSON 必须是对象');
    }
    return VideoSource.fromJson(decoded.cast<String, Object?>());
  }
}
