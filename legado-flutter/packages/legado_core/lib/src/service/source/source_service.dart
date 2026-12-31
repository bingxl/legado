import 'dart:convert';

import '../../domain/domain.dart';
import '../../kernel/errors.dart';
import '../../net/net.dart';
import '../../store/dao/book_source_dao.dart';
import '../../store/database.dart';
import '../../store/store.dart';
import 'source_group.dart';
import 'explore_kind_cache.dart';
import 'source_import_core.dart';
import 'source_io.dart';

/// 书源管理结果项（`Source.Validate` 用）。
class SourceCheckIssue {
  const SourceCheckIssue({
    required this.level,
    required this.field,
    required this.message,
  });

  final String level;
  final String field;
  final String message;

  Map<String, Object?> toJson() => <String, Object?>{
        'level': level,
        'field': field,
        'message': message,
      };
}

class SourceCheckResult {
  const SourceCheckResult({
    required this.sourceId,
    required this.sourceName,
    required this.ok,
    required this.issues,
  });

  final int sourceId;
  final String sourceName;
  final bool ok;
  final List<SourceCheckIssue> issues;

  Map<String, Object?> toJson() => <String, Object?>{
        'sourceId': sourceId,
        'sourceName': sourceName,
        'ok': ok,
        'issues': [for (final issue in issues) issue.toJson()],
      };
}

/// 订阅同步结果项。
class SubscriptionSyncResult {
  const SubscriptionSyncResult({
    required this.subscriptionId,
    required this.subscriptionName,
    this.imported = 0,
    this.updated = 0,
    this.failed = 0,
    this.error = '',
  });

  final int subscriptionId;
  final String subscriptionName;
  final int imported;
  final int updated;
  final int failed;
  final String error;

  Map<String, Object?> toJson() => <String, Object?>{
        'subscriptionId': subscriptionId,
        'subscriptionName': subscriptionName,
        'imported': imported,
        'updated': updated,
        'failed': failed,
        'error': error,
      };
}

/// 书源域的本地管理部分：CRUD / 导入导出 / 分组 / 批量排序 / 变量 / 订阅。
///
/// 搜索、发现、试读等需要规则引擎的链路在 `SourceFetchService` 里，
/// 两者共享同一批 DAO，但职责分开，避免这个类变成第二个「胖 app」。
class SourceService {
  SourceService(this._daos, {NetClient? net})
    : _io = SourceIoService(_daos),
      _groups = SourceGroupService(_daos),
      _net = net ?? NetClient(),
      _ownsNet = net == null;

  final StoreDaos _daos;
  final SourceIoService _io;
  final SourceGroupService _groups;
  final NetClient _net;
  final bool _ownsNet;

  BookSourceDao get _dao => _daos.bookSource;

  /// 发现分类的落盘缓存。书源编辑/删除时要跟着失效，否则「刷新」读到旧结果。
  late final ExploreKindCache _exploreCache = ExploreKindCache(_daos.cache);

  void close() {
    if (_ownsNet) _net.close();
  }

  // ---- CRUD -----------------------------------------------------------

  List<SourceView> list(String group) {
    final sources = group.trim().isEmpty ? _dao.all : _dao.groupSearch(group.trim());
    return [for (final source in sources) _brief(source)];
  }

  /// 按 `bookSourceUrl` 精确查（不含 `raw`，形态同 `Source.List` 的一项）。
  ///
  /// 对齐原版 `bookSourceDao.getBookSource(book.origin)` 的两处用法：详情页点
  /// 「来源」跳书源编辑页、换源时把搜索结果的书源地址翻成 `sourceId`
  /// （`Source.ChangeSource` 只认整数 id，搜索结果里只有 `origin` 地址）。
  ///
  /// 书源已删除或地址为空返回 null；本地书的 `origin`（`loc_book`）自然查不到。
  SourceView? findByUrl(String url) {
    final key = url.trim();
    if (key.isEmpty) return null;
    final source = _dao.getBookSource(key);
    return source == null ? null : _brief(source);
  }

  SourceView get(int id) {
    final source = _require(id);
    final view = _brief(source);
    return SourceView(
      id: view.id,
      name: view.name,
      group: view.group,
      url: view.url,
      enabled: view.enabled,
      order: view.order,
      comment: view.comment,
      raw: const JsonEncoder.withIndent('  ').convert(source.toJson()),
      type: view.type,
      enabledExplore: view.enabledExplore,
      hasExploreUrl: view.hasExploreUrl,
      hasSearchUrl: view.hasSearchUrl,
      hasLoginUrl: view.hasLoginUrl,
      enabledCookieJar: view.enabledCookieJar,
      weight: view.weight,
      respondTime: view.respondTime,
      variableComment: view.variableComment,
      lastUpdateAt: view.lastUpdateAt,
      createdAt: view.createdAt,
    );
  }

  /// 8 个参数的位置顺序不能错；`raw` 缺 URL 时用 [url] 补全。
  SourceView save(
    int id,
    String name,
    String group,
    String url,
    String comment,
    String raw,
    bool enabled,
    int order,
  ) {
    final trimmedUrl = url.trim();
    final trimmedName = name.trim();
    if (trimmedUrl.isEmpty && raw.trim().isEmpty) {
      throw const LegadoException(ErrorCode.invalid, '缺少书源 URL 与 raw');
    }

    Map<String, Object?> map;
    try {
      final decoded = jsonDecode(_looseJson(raw.trim().isEmpty ? '{}' : raw));
      if (decoded is! Map) {
        throw const LegadoException(ErrorCode.invalid, 'raw 必须是书源 JSON 对象');
      }
      map = decoded.cast<String, Object?>();
    } on FormatException catch (e) {
      throw LegadoException(ErrorCode.invalid, 'raw JSON 解析失败: ${e.message}');
    }
    if ((map['bookSourceUrl'] == null || '${map['bookSourceUrl']}'.isEmpty) &&
        trimmedUrl.isNotEmpty) {
      map = {...map, 'bookSourceUrl': trimmedUrl};
    }
    if (trimmedName.isNotEmpty) map = {...map, 'bookSourceName': trimmedName};
    if (group.isNotEmpty) map = {...map, 'bookSourceGroup': group};
    if (comment.isNotEmpty) map = {...map, 'bookSourceComment': comment};
    map = {
      ...map,
      'enabled': enabled,
      'customOrder': order,
    };

    final source = BookSource.fromJson(map);
    if (source.bookSourceUrl.trim().isEmpty) {
      throw const LegadoException(ErrorCode.invalid, '缺少 bookSourceUrl');
    }
    final old = id > 0 ? _sourceById(id) : _dao.getBookSource(source.bookSourceUrl);
    if (id > 0 && old == null) {
      throw LegadoException(ErrorCode.notFound, '书源不存在: $id');
    }
    // 发现分类缓存按 `md5(源地址 + exploreUrl)` 落盘。规则或源地址一改，旧条目
    // 就永远读不到了，这里顺手删掉：一条源改规则往往要改好几次，不清会攒垃圾。
    // 与原版 `BookSourceEditViewModel` 里 `oldSource.clearExploreKindsCache()` 对齐。
    if (old != null &&
        (old.exploreUrl != source.exploreUrl ||
            old.bookSourceUrl != source.bookSourceUrl)) {
      _exploreCache.clearAll(old.bookSourceUrl, [old.exploreUrl, source.exploreUrl]);
      if (old.bookSourceUrl != source.bookSourceUrl) {
        _exploreCache.clearAll(source.bookSourceUrl, [source.exploreUrl]);
      }
    }
    if (old == null) {
      // id=0 且 URL 没出现过：新增。DAO 的 update 是纯 UPDATE，不会插入。
      _dao.insert(source);
    } else if (old.bookSourceUrl != source.bookSourceUrl) {
      // 换 URL 等同 key 变化，INSERT OR REPLACE 会级联删掉 searchBooks。
      _dao.delete(old);
      // 变量/登录头按「源地址」做键，换地址后旧键永远读不到，一并清掉。
      _daos.cache.deleteSourceVariables(old.bookSourceUrl);
      _dao.insert(source);
    } else {
      _dao.update(source);
    }
    return _brief(source);
  }

  void delete(int id) => _purge(_require(id));

  /// 删除后收拾该源留下的持久化数据。
  ///
  /// 原版 `SourceHelp.deleteBookSource` 除了删行还调
  /// `cacheDao.deleteSourceVariables(key)`（`v_` / `userInfo_` / `loginHeader_` /
  /// `sourceVariable_`）；这里补上同样一步，并把发现分类缓存一起清掉，
  /// 否则「删掉再导入同名源」会读到上一次的登录变量和分类结果。
  void _purge(BookSource source) {
    _dao.delete(source);
    _daos.cache.deleteSourceVariables(source.bookSourceUrl);
    _daos.sourceLogin.deleteFor(SourceKind.book, source.bookSourceUrl);
    _exploreCache.clearAll(source.bookSourceUrl, [source.exploreUrl]);
  }

  void setEnabled(int id, bool enabled) => _dao.enable(_require(id).bookSourceUrl, enabled);

  // ---- 导入导出与校验 -------------------------------------------------

  Future<SourceImportResult> importBase64(String data, bool overwrite) =>
      _io.importBase64(data, overwrite: overwrite);

  Future<SourceImportResult> importText(
    String text, {
    bool overwrite = false,
  }) =>
      _io.importText(text, overwrite: overwrite);

  /// 多文件导入：`dataList` 与 `labels` 都是 base64 文本 / 文件名，顺序一致。
  Future<SourceImportResult> importManyBase64(
    List<String> dataList,
    bool overwrite,
    List<String> labels,
  ) =>
      _io.importManyBase64(
        dataList,
        overwrite: overwrite,
        labels: labels,
      );

  Future<SourceImportResult> importFromURL(String rawURL, bool overwrite) async {
    final text = await fetchSourceTextFromUrl(_net, rawURL);
    return _io.importText(text, overwrite: overwrite);
  }

  Future<String> export(List<int> ids) => _io.exportBase64(ids);

  /// 结构校验：不联网，只看规则字段是否齐备、JSON 是否合法。
  ///
  /// `items` 的键兼容 PascalCase 与 camelCase（旧 Go 结构体无 json tag）。
  List<SourceCheckResult> validate(List<int> ids, Map<String, Object?> items) {
    final selected = ids.isEmpty
        ? _dao.all.where((source) => source.enabled).toList()
        : [for (final id in ids) _require(id)];
    return validateSources(selected, items);
  }

  /// 直接校验一段源 JSON 文本（不入库、不联网），供 CLI/agent 使用。
  List<SourceCheckResult> validateRaw(String raw, Map<String, Object?> items) {
    final parsed = SourceTextParser.parseOne(
      raw,
      wrapperKeys: SourceTextParser.bookWrapperKeys,
    );
    if (parsed.failures.isNotEmpty) {
      return [
        for (final failure in parsed.failures)
          SourceCheckResult(
            sourceId: 0,
            sourceName: failure.name,
            ok: false,
            issues: [
              SourceCheckIssue(
                level: 'error',
                field: 'json',
                message: failure.reason,
              ),
            ],
          ),
      ];
    }
    if (parsed.maps.isEmpty) {
      return const [
        SourceCheckResult(
          sourceId: 0,
          sourceName: '',
          ok: false,
          issues: [
            SourceCheckIssue(
              level: 'error',
              field: 'json',
              message: '没有解析出书源对象',
            ),
          ],
        ),
      ];
    }
    return validateSources(
      [for (final map in parsed.maps) BookSource.fromJson(map)],
      items,
    );
  }

  List<SourceCheckResult> validateSources(
    List<BookSource> selected,
    Map<String, Object?> items,
  ) {
    final check = <String, bool>{
      for (final entry in items.entries) entry.key.toLowerCase(): _flag(entry.value),
    };
    bool want(String key) => check[key] ?? false;
    final out = <SourceCheckResult>[];

    for (final source in selected) {
      final issues = <SourceCheckIssue>[];
      void require(String field, Object? value, String message) {
        if (value == null || '$value'.trim().isEmpty) {
          issues.add(SourceCheckIssue(level: 'error', field: field, message: message));
        }
      }

      require('bookSourceUrl', source.bookSourceUrl, '缺少书源 URL');
      require('bookSourceName', source.bookSourceName, '缺少书源名称');
      if (want('search') || want('searchurl')) {
        require('searchUrl', source.searchUrl, '缺少搜索地址');
        require('ruleSearch', source.ruleSearch, '缺少搜索规则');
      }
      if (want('info')) require('ruleBookInfo', source.ruleBookInfo, '缺少详情规则');
      if (want('toc')) require('ruleToc', source.ruleToc, '缺少目录规则');
      if (want('content')) {
        require('ruleContent', source.ruleContent, '缺少正文规则');
      }
      final keyword = items['Keyword'] ?? items['keyword'];
      if (keyword is String && keyword.isNotEmpty) {
        if (source.searchUrl == null || source.searchUrl!.isEmpty) {
          issues.add(const SourceCheckIssue(
            level: 'info',
            field: 'Keyword',
            message: '该源没有搜索地址，跳过关键词校验',
          ));
        }
      }
      for (final field in const [
        'ruleSearch',
        'ruleBookInfo',
        'ruleToc',
        'ruleContent',
        'ruleExplore',
      ]) {
        final text = switch (field) {
          'ruleSearch' => source.ruleSearch,
          'ruleBookInfo' => source.ruleBookInfo,
          'ruleToc' => source.ruleToc,
          'ruleContent' => source.ruleContent,
          _ => source.ruleExplore,
        };
        if (text == null || text.isEmpty) continue;
        try {
          jsonDecode(text);
        } on FormatException {
          // 规则允许纯字符串简写，jsonDecode 失败不代表非法。
        }
      }
      out.add(SourceCheckResult(
        sourceId: _dao.rowIdOf(source.bookSourceUrl) ?? 0,
        sourceName: source.bookSourceName,
        ok: issues.every((issue) => issue.level != 'error'),
        issues: issues,
      ));
    }
    return out;
  }

  // ---- 分组 -----------------------------------------------------------

  List<SourceGroupView> listGroups() => _groups.listGroups();

  /// 「新增分组」= 把未分组书源归入该组，返回受影响条数。
  int addGroupToNoGroup(String group) {
    final target = group.trim();
    if (target.isEmpty) return 0;
    var affected = 0;
    runInTransaction(_daos.db, () {
      for (final source in _dao.all.where((item) => item.groups.isEmpty)) {
        _dao.upGroup(source.bookSourceUrl, target);
        affected++;
      }
    });
    return affected;
  }

  Future<int> renameGroup(String oldName, String newName) =>
      _groups.rename(oldName, newName);

  Future<int> deleteGroup(String name) => _groups.remove(name);

  void addToGroup(List<int> ids, String group) {
    final target = group.trim();
    if (target.isEmpty) return;
    runInTransaction(_daos.db, () {
      for (final id in ids) {
        final source = _sourceById(id);
        if (source == null) continue;
        final current = source.groups;
        if (!current.contains(target)) _dao.upGroup(source.bookSourceUrl, [...current, target].join(','));
      }
    });
  }

  void removeFromGroup(List<int> ids, String group) {
    final target = group.trim();
    if (target.isEmpty) return;
    runInTransaction(_daos.db, () {
      for (final id in ids) {
        final source = _sourceById(id);
        if (source == null) continue;
        final current = source.groups;
        if (current.contains(target)) {
          _dao.upGroup(
            source.bookSourceUrl,
            [for (final item in current) if (item != target) item].join(','),
          );
        }
      }
    });
  }

  // ---- 批量与排序 -----------------------------------------------------

  void setEnabledBatch(List<int> ids, bool enabled) {
    runInTransaction(_daos.db, () {
      for (final id in ids) {
        final source = _sourceById(id);
        if (source != null) _dao.enable(source.bookSourceUrl, enabled);
      }
    });
  }

  /// `enabledExplore` 只存在 raw JSON 里：用 patchRaw 改写再落库。
  void setEnabledExploreBatch(List<int> ids, bool enabled) {
    runInTransaction(_daos.db, () {
      for (final id in ids) {
        final source = _sourceById(id);
        if (source == null) continue;
        _dao.update(source.patchRaw(<String, Object?>{'enabledExplore': enabled}));
      }
    });
  }

  void deleteBatch(List<int> ids) {
    runInTransaction(_daos.db, () {
      for (final id in ids) {
        final source = _sourceById(id);
        if (source != null) _purge(source);
      }
    });
  }

  void moveTop(List<int> ids) {
    final selected = <BookSource>[];
    for (final id in ids) {
      final source = _sourceById(id);
      if (source != null) selected.add(source);
    }
    if (selected.isEmpty) return;
    runInTransaction(_daos.db, () {
      var order = _dao.minOrder - selected.length;
      for (final source in selected) {
        _dao.upOrder(source.bookSourceUrl, order++);
      }
    });
  }

  void moveBottom(List<int> ids) {
    final selected = <BookSource>[];
    for (final id in ids) {
      final source = _sourceById(id);
      if (source != null) selected.add(source);
    }
    if (selected.isEmpty) return;
    runInTransaction(_daos.db, () {
      var order = _dao.maxOrder + 1;
      for (final source in selected) {
        _dao.upOrder(source.bookSourceUrl, order++);
      }
    });
  }

  /// [ids] 是拖拽后的完整可见顺序；未出现的保持原相对位置。
  void reorder(List<int> ids) {
    final byId = {for (final source in _dao.all) _dao.rowIdOf(source.bookSourceUrl): source};
    final order = <BookSource>[];
    for (final id in ids) {
      final source = byId[id];
      if (source != null && !order.contains(source)) order.add(source);
    }
    for (final source in _dao.all) {
      if (!order.contains(source)) order.add(source);
    }
    runInTransaction(_daos.db, () {
      for (var i = 0; i < order.length; i++) {
        _dao.upOrder(order[i].bookSourceUrl, i);
      }
    });
  }

  // ---- 变量 / Cookie --------------------------------------------------

  Map<String, Object?> getVariable(int id) {
    final source = _require(id);
    final raw = _daos.cache.get('sourceVariable_${source.bookSourceUrl}')?.value ?? '';
    return <String, Object?>{
      'sourceId': id,
      'name': source.bookSourceName,
      'url': source.bookSourceUrl,
      'variable': raw.isEmpty ? '{}' : raw,
      'comment': source.variableComment ?? '',
    };
  }

  void setVariable(int id, String variable) {
    final source = _require(id);
    final key = 'sourceVariable_${source.bookSourceUrl}';
    if (variable.trim().isEmpty) {
      _daos.cache.delete(key);
    } else {
      _daos.cache.put(key, variable);
    }
  }

  void clearCookie(int id) =>
      _daos.cache.deleteSourceVariables(_require(id).bookSourceUrl);

  // ---- 订阅源 ---------------------------------------------------------

  /// 书源订阅（`ruleSubs.type = 0`）。
  ///
  /// 与视频源订阅共用 `ruleSubs` 表，用 `type` 分 kind（0=书源，1=视频源）；
  /// 统一管理面见 `SourceAdmin.ListSubscriptions(kind)`。
  List<Map<String, Object?>> listSubscriptions() => [
        for (final sub in _daos.ruleSub.all)
          if (sub.type == 0) _subscriptionView(sub),
      ];

  Map<String, Object?> getSubscription(int id) {
    final sub = _daos.ruleSub.all
        .where((item) => item.id == id && item.type == 0)
        .firstOrNull;
    if (sub == null) {
      throw LegadoException(ErrorCode.notFound, '订阅源不存在: $id');
    }
    return _subscriptionView(sub);
  }

  Map<String, Object?> saveSubscription(
    int id,
    String name,
    String url,
    bool enabled,
    int order,
  ) {
    final existing = id > 0
        ? _daos.ruleSub.all
            .where((item) => item.id == id && item.type == 0)
            .firstOrNull
        : null;
    if (id > 0 && existing == null) {
      throw LegadoException(ErrorCode.notFound, '订阅源不存在: $id');
    }
    final sub = existing ?? RuleSub();
    sub
      ..id = id > 0 ? id : _nextSubId()
      ..name = name.trim()
      ..url = url.trim()
      ..type = 0
      ..customOrder = order
      ..autoUpdate = enabled
      ..update = DateTime.now().millisecondsSinceEpoch;
    if (existing == null) {
      _daos.ruleSub.insert(sub);
    } else {
      _daos.ruleSub.update(sub);
    }
    return _subscriptionView(sub);
  }

  void deleteSubscription(int id) {
    final sub = _daos.ruleSub.all
        .where((item) => item.id == id && item.type == 0)
        .firstOrNull;
    if (sub != null) _daos.ruleSub.delete(sub);
  }

  void setSubscriptionEnabled(int id, bool enabled) {
    final sub = _daos.ruleSub.all
        .where((item) => item.id == id && item.type == 0)
        .firstOrNull;
    if (sub == null) return;
    sub.autoUpdate = enabled;
    _daos.ruleSub.update(sub);
  }

  Future<SourceImportResult> syncSubscription(int id) async {
    final sub = _daos.ruleSub.all
        .where((item) => item.id == id && item.type == 0)
        .firstOrNull;
    if (sub == null) {
      throw LegadoException(ErrorCode.notFound, '订阅源不存在: $id');
    }
    final result = await importFromURL(sub.url, true);
    sub.update = DateTime.now().millisecondsSinceEpoch;
    _daos.ruleSub.update(sub);
    return result;
  }

  /// 逐条串行同步（不并发），单条失败记进 error 后继续。
  Future<List<SubscriptionSyncResult>> syncAllSubscriptions() async {
    final out = <SubscriptionSyncResult>[];
    for (final sub in _daos.ruleSub.all
        .where((item) => item.type == 0 && item.autoUpdate)) {
      try {
        final result = await syncSubscription(sub.id);
        out.add(SubscriptionSyncResult(
          subscriptionId: sub.id,
          subscriptionName: sub.name,
          imported: result.imported,
          updated: result.updated,
          failed: result.failures.length,
        ));
      } on Object catch (e) {
        out.add(SubscriptionSyncResult(
          subscriptionId: sub.id,
          subscriptionName: sub.name,
          error: '$e',
          failed: 1,
        ));
      }
    }
    return out;
  }

  // ---- helpers --------------------------------------------------------

  BookSource? _sourceById(int id) {
    final sources = _dao.getByRowIds([id]);
    return sources.isEmpty ? null : sources.first;
  }

  BookSource _require(int id) {
    final source = _sourceById(id);
    if (source == null) {
      throw LegadoException(ErrorCode.notFound, '书源不存在: $id');
    }
    return source;
  }

  SourceView _brief(BookSource source) => SourceView.brief(
        source,
        id: _dao.rowIdOf(source.bookSourceUrl) ?? 0,
      );

  Map<String, Object?> _subscriptionView(RuleSub sub) => <String, Object?>{
        'id': sub.id,
        'name': sub.name,
        'url': sub.url,
        'enabled': sub.autoUpdate,
        'order': sub.customOrder,
        'type': sub.type,
        'updatedAt': sub.update > 0
            ? DateTime.fromMillisecondsSinceEpoch(sub.update, isUtc: true)
                .toIso8601String()
            : null,
      };

  int _nextSubId() {
    final max = _daos.ruleSub.all.fold<int>(0, (m, sub) => sub.id > m ? sub.id : m);
    return max + 1;
  }

  bool _flag(Object? value) {
    if (value is bool) return value;
    if (value is num) return value != 0;
    if (value is String) {
      return switch (value.toLowerCase()) {
        'true' || '1' || 'yes' || 'on' => true,
        _ => false,
      };
    }
    return false;
  }

  /// 宽松 JSON：去掉 `//` 注释与尾逗号，字符串里的 `//` 原样保留。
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
          inString = false;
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
      if (ch == '/' && i + 1 < input.length && input[i + 1] == '/') {
        while (i < input.length && input[i] != '\n') {
          i++;
        }
        continue;
      }
      if (ch == ',') {
        var j = i + 1;
        while (j < input.length && (input[j] == ' ' || input[j] == '\n' ||
            input[j] == '\r' || input[j] == '\t')) {
          j++;
        }
        if (j < input.length && (input[j] == ']' || input[j] == '}')) {
          i++;
          continue;
        }
      }
      buffer.write(ch);
      i++;
    }
    return buffer.toString();
  }
}
