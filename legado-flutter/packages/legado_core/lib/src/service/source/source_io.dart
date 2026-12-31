import 'dart:convert';

import '../../domain/domain.dart';
import '../../store/dao/book_source_dao.dart';
import '../../store/database.dart';
import '../../store/store.dart';
import 'source_import_core.dart';

export 'source_import_core.dart'
    show ImportFailure, ParsedImportText, SourceTextParser, fetchSourceTextFromUrl;

/// 书源简报，对应契约 `SourceView`（列表场景 `raw` 恒为空串）。
class SourceView {
  const SourceView({
    required this.id,
    required this.name,
    required this.group,
    required this.url,
    required this.enabled,
    required this.order,
    required this.comment,
    required this.raw,
    required this.type,
    required this.enabledExplore,
    required this.hasExploreUrl,
    required this.hasLoginUrl,
    required this.hasSearchUrl,
    required this.enabledCookieJar,
    required this.weight,
    required this.respondTime,
    required this.variableComment,
    this.lastUpdateAt,
    this.createdAt = '',
  });

  /// `book_sources` 的 SQLite rowid。
  ///
  /// 原版 Kotlin 用 `bookSourceUrl` 作文本主键，没有 int 主键；契约里的 `id` 只能映射到
  /// 隐式 rowid。`update` 不会改变它，删除后重新导入会变。详见 `docs/进度-store.md`。
  final int id;
  final String name;
  final String group;
  final String url;
  final bool enabled;
  final int order;
  final String comment;
  final String raw;
  final int type;
  final bool enabledExplore;
  final bool hasExploreUrl;
  final bool hasLoginUrl;

  /// 是否配置了搜索地址（纯发现源为 false）。
  final bool hasSearchUrl;

  final bool? enabledCookieJar;
  final int weight;
  final int respondTime;
  final String variableComment;
  final String? lastUpdateAt;
  final String createdAt;

  factory SourceView.brief(BookSource source, {required int id}) => SourceView(
        id: id,
        name: source.bookSourceName,
        group: source.bookSourceGroup ?? '',
        url: source.bookSourceUrl,
        enabled: source.enabled,
        order: source.customOrder,
        comment: source.bookSourceComment ?? '',
        raw: '',
        type: source.bookSourceType,
        enabledExplore: source.enabledExplore,
        hasExploreUrl: (source.exploreUrl ?? '').trim().isNotEmpty,
        hasLoginUrl: (source.loginUrl ?? '').trim().isNotEmpty,
        hasSearchUrl: (source.searchUrl ?? '').trim().isNotEmpty,
        enabledCookieJar: source.enabledCookieJar,
        weight: source.weight,
        respondTime: source.respondTime,
        variableComment: source.variableComment ?? '',
        lastUpdateAt: _isoTime(source.lastUpdateTime),
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'group': group,
        'url': url,
        'enabled': enabled,
        'order': order,
        'comment': comment,
        'raw': raw,
        'lastUpdateAt': lastUpdateAt,
        'createdAt': createdAt,
        'type': type,
        'enabledExplore': enabledExplore,
        'hasExploreUrl': hasExploreUrl,
        'hasLoginUrl': hasLoginUrl,
        'hasSearchUrl': hasSearchUrl,
        'enabledCookieJar': enabledCookieJar,
        'weight': weight,
        'respondTime': respondTime,
        'variableComment': variableComment,
      };
}

String? _isoTime(int millis) {
  if (millis <= 0) return null;
  return DateTime.fromMillisecondsSinceEpoch(millis, isUtc: true).toIso8601String();
}

/// 书源导入结果，对应契约 `SourceImportResult`。
class SourceImportResult {
  const SourceImportResult({
    this.imported = 0,
    this.updated = 0,
    this.skipped = 0,
    this.sources = const [],
    this.failures = const [],
  });

  final int imported;
  final int updated;
  final int skipped;

  /// 本次成功新增/更新的书源简报。
  final List<SourceView> sources;

  final List<ImportFailure> failures;

  bool get hasError => failures.isNotEmpty;

  Map<String, Object?> toJson() => {
        'imported': imported,
        'updated': updated,
        'skipped': skipped,
        'sources': [for (final source in sources) source.toJson()],
        'failures': [for (final failure in failures) failure.toJson()],
      };

  @override
  String toString() =>
      'SourceImportResult(imported: $imported, updated: $updated, '
      'skipped: $skipped, failures: ${failures.length})';
}

/// 书源导入导出。
///
/// 只依赖 store 层：解析文本 → [BookSource] → DAO。
/// 规则正文（JSON 列）原样透传，不做任何规则语义校验 —— 那是 rules 层的事。
class SourceIoService {
  SourceIoService(this._daos);

  final StoreDaos _daos;

  BookSourceDao get _dao => _daos.bookSource;

  /// 契约入口：`data` 是 base64（JSON 传不了裸二进制）。
  Future<SourceImportResult> importBase64(
    String dataBase64, {
    bool overwrite = false,
  }) async {
    List<int> bytes;
    try {
      bytes = base64Decode(dataBase64.trim());
    } catch (e) {
      return SourceImportResult(
        failures: [ImportFailure(reason: 'base64 解码失败: $e')],
      );
    }
    return importText(utf8.decode(bytes, allowMalformed: true), overwrite: overwrite);
  }

  /// 导入书源文本（单段）。
  ///
  /// 支持：
  /// 1. 单个书源对象 `{...}`
  /// 2. 书源数组 `[{...}, {...}]`
  /// 3. `{"sources":[{...}]}` 包裹
  /// 4. Legado 备份文件 `{"bookSource":[{...}], ...}`（只取 `bookSource`，其余键忽略）
  /// 5. 逐行一个 URL（书源订阅地址），跳过并计入 `skipped`
  ///
  /// [overwrite] 为 false 时已存在的 `bookSourceUrl` 跳过；为 true 时走 `update`。
  /// **刻意不用 `INSERT OR REPLACE`**：REPLACE 会先 DELETE，`searchBooks` 上的外键是
  /// `ON DELETE CASCADE`，会把该源的搜索结果一起删掉。
  Future<SourceImportResult> importText(
    String text, {
    bool overwrite = false,
  }) =>
      importManyTexts(<String>[text], overwrite: overwrite);

  /// 契约入口：多段 base64 文本一次导入（「从文件导入」多选场景）。
  ///
  /// 单段解码失败只记一条 [ImportFailure]，不影响其余文件。
  Future<SourceImportResult> importManyBase64(
    List<String> dataList, {
    bool overwrite = false,
    List<String> labels = const [],
  }) async {
    final texts = <String>[];
    final keptLabels = <String>[];
    final failures = <ImportFailure>[];
    for (var i = 0; i < dataList.length; i++) {
      final raw = i < labels.length ? labels[i].trim() : '';
      final label = raw.isEmpty ? '第 ${i + 1} 个文件' : raw;
      List<int> bytes;
      try {
        bytes = base64Decode(dataList[i].trim());
      } catch (e) {
        failures.add(ImportFailure(name: label, reason: 'base64 解码失败: $e'));
        continue;
      }
      texts.add(utf8.decode(bytes, allowMalformed: true));
      keptLabels.add(label);
    }
    if (texts.isEmpty) return SourceImportResult(failures: failures);

    final merged = await importManyTexts(
      texts,
      overwrite: overwrite,
      labels: keptLabels,
    );
    return SourceImportResult(
      imported: merged.imported,
      updated: merged.updated,
      skipped: merged.skipped,
      sources: merged.sources,
      failures: [...failures, ...merged.failures],
    );
  }

  /// 多段文本一次导入，形态与 [importText] 相同，每段独立解析。
  ///
  /// 为什么合并成一次而不是循环调 [importText]：
  /// 每个文件各开一个事务、各自重排 `customOrder`，几十个文件时明显变慢；
  /// 且某一段解析失败不该阻止其他段落库（所以解析阶段先收集、再统一写）。
  ///
  /// [labels] 与 [texts] 同序。它只用于兜底命名：某段解析出的条目本身没有
  /// 书源名时，[ImportFailure.name] 填该段的标签（通常是文件名），
  /// UI 才能直接说清是哪个文件出错。
  Future<SourceImportResult> importManyTexts(
    List<String> texts, {
    bool overwrite = false,
    List<String> labels = const [],
  }) async {
    // 解析交给书源/视频源共用的 SourceTextParser：BOM、注释、尾逗号、包装键、
    // 逐行 URL 跳过与逐条失败归属都在那里，视频源走同一段逻辑。
    final parsed = SourceTextParser.parseMany(
      texts,
      labels: labels,
      wrapperKeys: SourceTextParser.bookWrapperKeys,
    );
    final maps = parsed.maps;
    final failures = [...parsed.failures];
    final lineSkipped = parsed.skippedUrlLines;
    // 一条书源都没解析出来、也没有任何错误、并且连订阅 URL 都没跳到：
    // 说明输入里根本没有可导入内容（空数组、空对象）。
    // 全 URL 的订阅清单不算这种情况 —— 它按 `skipped` 正常返回。
    if (maps.isEmpty && failures.isEmpty && lineSkipped == 0) {
      return const SourceImportResult(
        failures: [ImportFailure(reason: '没有找到任何书源')],
      );
    }
    return _persist(
      maps,
      overwrite: overwrite,
      lineSkipped: lineSkipped,
      failures: failures,
    );
  }

  /// 把解析出的书源落库，整批一个事务。
  SourceImportResult _persist(
    List<Map<String, Object?>> maps, {
    required bool overwrite,
    required int lineSkipped,
    required List<ImportFailure> failures,
  }) {
    var imported = 0;
    var updated = 0;
    var skipped = 0;
    final touched = <BookSource>[];

    // 整批一个事务：几千条书源逐条提交会卡到不可用。
    // 单条失败只记录错误，不回滚整批 —— 导入场景更需要「能进多少进多少」。
    runInTransaction(_daos.db, () {
      for (var i = 0; i < maps.length; i++) {
        final map = maps[i];
        final fallbackName = _textOf(map['bookSourceName']);
        final fallbackUrl = _textOf(map['bookSourceUrl']);
        try {
          final source = _sourceFrom(map);
          if (source.bookSourceUrl.trim().isEmpty) {
            failures.add(ImportFailure(
              name: fallbackName,
              url: fallbackUrl,
              reason: '缺少 bookSourceUrl',
            ));
            continue;
          }
          if (!_dao.has(source.bookSourceUrl)) {
            _dao.insert(source);
            imported++;
            touched.add(source);
          } else if (overwrite) {
            _dao.update(source);
            updated++;
            touched.add(source);
          } else {
            skipped++;
          }
        } catch (e) {
          failures.add(ImportFailure(
            name: fallbackName,
            url: fallbackUrl,
            reason: '$e',
          ));
        }
      }
    });

    final sources = <SourceView>[];
    for (final source in touched) {
      sources.add(SourceView.brief(
        source,
        id: _dao.rowIdOf(source.bookSourceUrl) ?? 0,
      ));
    }

    return SourceImportResult(
      imported: imported,
      updated: updated,
      skipped: skipped + lineSkipped,
      sources: sources,
      failures: failures,
    );
  }

  /// 导出为 Legado 兼容 JSON 数组，按 `customOrder` 升序。
  ///
  /// [ids] 为空或 null 导出全部。
  Future<String> exportJson({List<int>? ids}) async {
    final selected = ids == null || ids.isEmpty
        ? _dao.all
        : _dao.getByRowIds(ids);
    final ordered = [...selected]
      ..sort((a, b) => a.customOrder.compareTo(b.customOrder));
    return const JsonEncoder.withIndent('  ')
        .convert(ordered.map((s) => s.toJson()).toList());
  }

  /// 契约入口：返回 base64 编码的 JSON 数组。
  Future<String> exportBase64(List<int> ids) async {
    final json = await exportJson(ids: ids);
    return base64Encode(utf8.encode(json));
  }

  /// 单条书源构造。
  ///
  /// 兼容两种「字段被包了一层」的输入：
  /// - `{...书源字段..., "raw": {...}}` / `raw` 为 JSON 字符串；
  /// - 顶层只有 `url` 的条目。
  /// 书源 URL 依次从 `bookSourceUrl`、`raw.bookSourceUrl`、顶层 `url` 取。
  BookSource _sourceFrom(Map<String, Object?> map) {
    final raw = map['raw'];
    final base = switch (raw) {
      Map() => raw.cast<String, Object?>(),
      String() when raw.trim().startsWith('{') => _tryDecodeMap(raw),
      _ => map,
    };
    final merged = raw == null || identical(base, map) ? base : {...base, ...map};

    final source = BookSource.fromJson(merged);
    if (source.bookSourceUrl.trim().isEmpty) {
      final fallback = _textOf(merged['url']).trim();
      source.bookSourceUrl = fallback.isEmpty ? _textOf(map['url']).trim() : fallback;
    }
    return source;
  }

  static Map<String, Object?> _tryDecodeMap(String text) {
    try {
      final decoded = jsonDecode(lenientJson(text));
      if (decoded is Map) return decoded.cast<String, Object?>();
    } on FormatException {
      // 落到下面的空 map：调用方会按「缺少 bookSourceUrl」报错。
    }
    return <String, Object?>{};
  }

  static String _textOf(Object? value) {
    if (value == null) return '';
    if (value is String) return value;
    return value.toString();
  }

}

/// 书源分组及其书源数量，对应契约 `SourceGroupView`。
class SourceGroupView {
  const SourceGroupView({required this.name, required this.count});

  final String name;
  final int count;

  Map<String, Object?> toJson() => {'name': name, 'count': count};
}
