import '../../domain/domain.dart';
import '../../kernel/errors.dart';
import '../../store/database.dart';
import '../../store/store.dart';
import '../login/login_service.dart';
import '../video/video_debug_service.dart';
import '../video/video_source_service.dart';
import 'source_debug_service.dart';
import 'source_group.dart';
import 'source_io.dart';
import 'source_login_port.dart';
import 'source_service.dart';

/// 源管理面公共能力：以 [SourceKind] 分派书源与视频源。
///
/// 书源侧继续复用 [SourceService] / [SourceGroupService]（int id 为对外主键），
/// 视频源侧以 `videoSourceUrl` 寻址、直接操作 [VideoSourceService] 与 DAO；
/// 两边的差异封装在这里，App / CLI 只面对 `(kind, url)`。
///
/// 运行面（规则解析、抓取）不在这里合流：书源仍走 `SourceFetchService`，
/// 视频源仍走 `VideoFetchService`。
class SourceAdminService {
  SourceAdminService({
    required StoreDaos daos,
    required SourceService book,
    required VideoSourceService video,
    required SourceDebugService bookDebug,
    required VideoDebugService videoDebug,
    required SourceLoginPort login,
  })  : _daos = daos,
        _book = book,
        _video = video,
        _bookDebug = bookDebug,
        _videoDebug = videoDebug,
        _login = login;

  final StoreDaos _daos;
  final SourceService _book;
  final VideoSourceService _video;
  final SourceDebugService _bookDebug;
  final VideoDebugService _videoDebug;
  final SourceLoginPort _login;

  /// 书源订阅 `ruleSubs.type = 0`，视频源订阅 `type = 1`。
  static const int bookSubType = 0;
  static const int videoSubType = 1;

  // ---------------------------------------------------------------------
  // kind / ref 解析
  // ---------------------------------------------------------------------

  SourceKind kindOf(String raw) {
    try {
      return SourceKind.parse(raw);
    } on ArgumentError catch (e) {
      throw LegadoException(ErrorCode.invalid, '${e.message}');
    }
  }

  String _ref(String raw) {
    final ref = raw.trim();
    if (ref.isEmpty) {
      throw const LegadoException(ErrorCode.invalid, 'sourceUrl 不能为空');
    }
    return ref;
  }

  int? _bookIdOrNull(String raw) {
    final ref = raw.trim();
    if (ref.isEmpty) return null;
    return _daos.bookSource.rowIdOf(ref);
  }

  int _bookId(String raw) {
    final ref = _ref(raw);
    final id = _daos.bookSource.rowIdOf(ref);
    if (id == null) {
      throw LegadoException(ErrorCode.notFound, '书源不存在: $ref');
    }
    return id;
  }

  List<int> _bookIds(List<String> refs) => [
        for (final ref in refs)
          if (_bookIdOrNull(ref) != null) _bookIdOrNull(ref)!,
      ];

  VideoSource _videoSource(String raw) => _video.getByUrlOrThrow(_ref(raw));

  VideoSource? _videoOrNull(String raw) {
    final ref = raw.trim();
    if (ref.isEmpty) return null;
    return _daos.videoSource.getByUrl(ref);
  }

  // ---------------------------------------------------------------------
  // 分组
  // ---------------------------------------------------------------------

  List<SourceGroupView> listGroups(String kindRaw) {
    final kind = kindOf(kindRaw);
    if (kind == SourceKind.book) return _book.listGroups();
    final counts = <String, int>{};
    for (final source in _daos.videoSource.all) {
      for (final group in source.groups) {
        counts[group] = (counts[group] ?? 0) + 1;
      }
    }
    final names = counts.keys.toList()..sort();
    return [
      for (final name in names) SourceGroupView(name: name, count: counts[name]!),
    ];
  }

  Future<int> renameGroup(String kindRaw, String from, String to) async {
    final kind = kindOf(kindRaw);
    if (kind == SourceKind.book) {
      return SourceGroupService(_daos).rename(from, to);
    }
    final source = from.trim();
    if (source.isEmpty) return 0;
    final target = to.trim();
    return _rewriteVideoGroups((groups) {
      if (!groups.contains(source)) return null;
      return [
        for (final group in groups)
          if (group == source) target else group,
      ];
    });
  }

  Future<int> deleteGroup(String kindRaw, String name) async {
    final kind = kindOf(kindRaw);
    if (kind == SourceKind.book) {
      return SourceGroupService(_daos).remove(name);
    }
    final target = name.trim();
    if (target.isEmpty) return 0;
    return _rewriteVideoGroups((groups) {
      if (!groups.contains(target)) return null;
      return [
        for (final group in groups)
          if (group != target) group,
      ];
    });
  }

  int addGroupToNoGroup(String kindRaw, String group) {
    final kind = kindOf(kindRaw);
    final target = group.trim();
    if (target.isEmpty) return 0;
    if (kind == SourceKind.book) return _book.addGroupToNoGroup(target);
    return _rewriteVideoGroups((groups) {
      if (groups.isNotEmpty) return null;
      return [target];
    });
  }

  void addToGroup(String kindRaw, List<String> refs, String group) {
    final kind = kindOf(kindRaw);
    final target = group.trim();
    if (target.isEmpty) return;
    if (kind == SourceKind.book) {
      _book.addToGroup(_bookIds(refs), target);
      return;
    }
    runInTransaction(_daos.db, () {
      for (final ref in refs) {
        final source = _videoOrNull(ref);
        if (source == null) continue;
        final current = source.groups;
        if (!current.contains(target)) {
          _daos.videoSource.upGroup(
            source.videoSourceUrl,
            [...current, target].join(','),
          );
        }
      }
    });
  }

  void removeFromGroup(String kindRaw, List<String> refs, String group) {
    final kind = kindOf(kindRaw);
    final target = group.trim();
    if (target.isEmpty) return;
    if (kind == SourceKind.book) {
      _book.removeFromGroup(_bookIds(refs), target);
      return;
    }
    runInTransaction(_daos.db, () {
      for (final ref in refs) {
        final source = _videoOrNull(ref);
        if (source == null) continue;
        final current = source.groups;
        if (current.contains(target)) {
          _daos.videoSource.upGroup(
            source.videoSourceUrl,
            [
              for (final item in current)
                if (item != target) item,
            ].join(','),
          );
        }
      }
    });
  }

  int _rewriteVideoGroups(List<String>? Function(List<String>) transform) {
    var affected = 0;
    runInTransaction(_daos.db, () {
      for (final source in _daos.videoSource.all) {
        final next = transform(source.groups);
        if (next == null) continue;
        final normalized = <String>[];
        for (final group in next) {
          final trimmed = group.trim();
          if (trimmed.isNotEmpty && !normalized.contains(trimmed)) {
            normalized.add(trimmed);
          }
        }
        _daos.videoSource.upGroup(
          source.videoSourceUrl,
          normalized.join(','),
        );
        affected++;
      }
    });
    return affected;
  }

  // ---------------------------------------------------------------------
  // 批量与排序
  // ---------------------------------------------------------------------

  void setEnabledBatch(String kindRaw, List<String> refs, bool enabled) {
    final kind = kindOf(kindRaw);
    if (kind == SourceKind.book) {
      _book.setEnabledBatch(_bookIds(refs), enabled);
      return;
    }
    runInTransaction(_daos.db, () {
      for (final ref in refs) {
        final source = _videoOrNull(ref);
        if (source != null) {
          _daos.videoSource.setEnabled(source.videoSourceUrl, enabled);
        }
      }
    });
  }

  void setExploreEnabledBatch(String kindRaw, List<String> refs, bool enabled) {
    final kind = kindOf(kindRaw);
    if (kind == SourceKind.book) {
      _book.setEnabledExploreBatch(_bookIds(refs), enabled);
      return;
    }
    runInTransaction(_daos.db, () {
      for (final ref in refs) {
        final source = _videoOrNull(ref);
        if (source != null) {
          _daos.videoSource.setExploreEnabled(source.videoSourceUrl, enabled);
        }
      }
    });
  }

  void deleteBatch(String kindRaw, List<String> refs) {
    final kind = kindOf(kindRaw);
    if (kind == SourceKind.book) {
      _book.deleteBatch(_bookIds(refs));
      return;
    }
    for (final ref in refs) {
      final source = _videoOrNull(ref);
      if (source != null) _video.delete(source.videoSourceUrl);
    }
  }

  void moveTop(String kindRaw, List<String> refs) {
    final kind = kindOf(kindRaw);
    if (kind == SourceKind.book) {
      _book.moveTop(_bookIds(refs));
      return;
    }
    final selected = [
      for (final ref in refs)
        if (_videoOrNull(ref) != null) _videoOrNull(ref)!,
    ];
    if (selected.isEmpty) return;
    runInTransaction(_daos.db, () {
      var order = _daos.videoSource.minOrder - selected.length;
      for (final source in selected) {
        _daos.videoSource.upOrder(source.videoSourceUrl, order++);
      }
    });
  }

  void moveBottom(String kindRaw, List<String> refs) {
    final kind = kindOf(kindRaw);
    if (kind == SourceKind.book) {
      _book.moveBottom(_bookIds(refs));
      return;
    }
    final selected = [
      for (final ref in refs)
        if (_videoOrNull(ref) != null) _videoOrNull(ref)!,
    ];
    if (selected.isEmpty) return;
    runInTransaction(_daos.db, () {
      var order = _daos.videoSource.maxOrder + 1;
      for (final source in selected) {
        _daos.videoSource.upOrder(source.videoSourceUrl, order++);
      }
    });
  }

  void reorder(String kindRaw, List<String> refs) {
    final kind = kindOf(kindRaw);
    if (kind == SourceKind.book) {
      _book.reorder(_bookIds(refs));
      return;
    }
    final all = _daos.videoSource.all;
    final ordered = <VideoSource>[];
    for (final ref in refs) {
      final source = _videoOrNull(ref);
      if (source != null && !ordered.any((s) => s.videoSourceUrl == source.videoSourceUrl)) {
        ordered.add(source);
      }
    }
    for (final source in all) {
      if (!ordered.any((s) => s.videoSourceUrl == source.videoSourceUrl)) {
        ordered.add(source);
      }
    }
    runInTransaction(_daos.db, () {
      for (var i = 0; i < ordered.length; i++) {
        _daos.videoSource.upOrder(ordered[i].videoSourceUrl, i);
      }
    });
  }

  // ---------------------------------------------------------------------
  // 变量
  // ---------------------------------------------------------------------

  Map<String, Object?> getVariable(String kindRaw, String ref) {
    final kind = kindOf(kindRaw);
    if (kind == SourceKind.book) {
      return _book.getVariable(_bookId(ref));
    }
    final source = _videoSource(ref);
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

  void setVariable(String kindRaw, String ref, String variable) {
    final kind = kindOf(kindRaw);
    if (kind == SourceKind.book) {
      _book.setVariable(_bookId(ref), variable);
      return;
    }
    final source = _videoSource(ref);
    final key = 'videoSourceVariable_${source.videoSourceUrl}';
    if (variable.trim().isEmpty) {
      _daos.cache.delete(key);
    } else {
      _daos.cache.put(key, variable);
    }
  }

  // ---------------------------------------------------------------------
  // 订阅（ruleSubs.type 分 kind）
  // ---------------------------------------------------------------------

  int _subType(SourceKind kind) =>
      kind == SourceKind.book ? bookSubType : videoSubType;

  List<Map<String, Object?>> listSubscriptions(String kindRaw) {
    final type = _subType(kindOf(kindRaw));
    return [
      for (final sub in _daos.ruleSub.all)
        if (sub.type == type) _subView(sub),
    ];
  }

  Map<String, Object?> saveSubscription(
    String kindRaw,
    int id,
    String name,
    String url,
    bool enabled,
    int order,
  ) {
    final kind = kindOf(kindRaw);
    final type = _subType(kind);
    if (kind == SourceKind.book) {
      return _book.saveSubscription(id, name, url, enabled, order);
    }
    final existing = id > 0
        ? _daos.ruleSub.all
            .where((item) => item.id == id && item.type == type)
            .firstOrNull
        : null;
    if (id > 0 && existing == null) {
      throw LegadoException(ErrorCode.notFound, '视频源订阅不存在: $id');
    }
    final sub = existing ?? RuleSub();
    sub
      ..id = id > 0 ? id : _nextSubId()
      ..name = name.trim()
      ..url = url.trim()
      ..type = type
      ..customOrder = order
      ..autoUpdate = enabled
      ..update = DateTime.now().millisecondsSinceEpoch;
    if (existing == null) {
      _daos.ruleSub.insert(sub);
    } else {
      _daos.ruleSub.update(sub);
    }
    return _subView(sub);
  }

  void deleteSubscription(String kindRaw, int id) {
    final type = _subType(kindOf(kindRaw));
    final sub = _daos.ruleSub.all
        .where((item) => item.id == id && item.type == type)
        .firstOrNull;
    if (sub != null) _daos.ruleSub.delete(sub);
  }

  /// 同步单条订阅，返回统一形态：
  /// `{subscriptionId, subscriptionName, imported, updated, skipped, failed, errors[]}`。
  Future<Map<String, Object?>> syncSubscription(String kindRaw, int id) async {
    final kind = kindOf(kindRaw);
    final type = _subType(kind);
    final sub = _daos.ruleSub.all
        .where((item) => item.id == id && item.type == type)
        .firstOrNull;
    if (sub == null) {
      throw LegadoException(ErrorCode.notFound, '订阅源不存在: $id');
    }
    final normalizedUrl = sub.url.trim();
    if (normalizedUrl.isEmpty) {
      throw const LegadoException(ErrorCode.invalid, '订阅地址为空');
    }
    var imported = 0;
    var updated = 0;
    var skipped = 0;
    var failed = 0;
    var errors = <String>[];
    try {
      if (kind == SourceKind.book) {
        final result = await _book.importFromURL(normalizedUrl, true);
        imported = result.imported;
        updated = result.updated;
        skipped = result.skipped;
        errors = [for (final f in result.failures) _failureText(f)];
        failed = result.failures.length;
      } else {
        final result = await _video.importFromUrl(normalizedUrl, overwrite: true);
        imported = result.added;
        updated = result.updated;
        skipped = result.skipped;
        errors = result.errors;
        failed = result.failed;
      }
      sub.update = DateTime.now().millisecondsSinceEpoch;
      _daos.ruleSub.update(sub);
    } on Object catch (e) {
      failed = failed == 0 ? 1 : failed;
      errors = [...errors, '$e'];
    }
    return {
      'subscriptionId': sub.id,
      'subscriptionName': sub.name,
      'imported': imported,
      'updated': updated,
      'skipped': skipped,
      'failed': failed,
      'errors': errors,
      'updatedAt': _isoTime(sub.update),
    };
  }

  Future<List<Map<String, Object?>>> syncAllSubscriptions(
    String kindRaw,
  ) async {
    final type = _subType(kindOf(kindRaw));
    final out = <Map<String, Object?>>[];
    for (final sub in _daos.ruleSub.all
        .where((item) => item.type == type && item.autoUpdate)) {
      out.add(await syncSubscription(kindRaw, sub.id));
    }
    return out;
  }

  String _failureText(ImportFailure failure) {
    final label = failure.name.isEmpty ? failure.url : failure.name;
    return label.isEmpty ? failure.reason : '$label: ${failure.reason}';
  }

  Map<String, Object?> _subView(RuleSub sub) => <String, Object?>{
        'id': sub.id,
        'name': sub.name,
        'url': sub.url,
        'enabled': sub.autoUpdate,
        'order': sub.customOrder,
        'type': sub.type,
        'updatedAt': _isoTime(sub.update),
      };

  int _nextSubId() {
    final max = _daos.ruleSub.all
        .fold<int>(0, (m, sub) => sub.id > m ? sub.id : m);
    return max + 1;
  }

  String? _isoTime(int millis) => millis <= 0
      ? null
      : DateTime.fromMillisecondsSinceEpoch(millis, isUtc: true)
          .toIso8601String();

  // ---------------------------------------------------------------------
  // 调试（统一返回 entries / captures）
  // ---------------------------------------------------------------------

  Future<Map<String, Object?>> debugRun(
    String kindRaw,
    String ref,
    String key,
  ) async {
    final kind = kindOf(kindRaw);
    if (kind == SourceKind.book) {
      final result = await _bookDebug.run(_bookId(ref), key);
      return <String, Object?>{
        'kind': SourceKind.book.wire,
        ...result.toJson(),
      };
    }
    final result = await _videoDebug.run(_ref(ref), key);
    final json = result.toJson();
    final steps = json.remove('steps');
    return <String, Object?>{
      'kind': SourceKind.video.wire,
      ...json,
      'captures': [
        for (final step in (steps as List? ?? const []))
          if (step is Map)
            {
              'step': '${step['stage'] ?? ''}',
              ...step.map((k, v) => MapEntry('$k', v)),
            },
      ],
    };
  }

  // ---------------------------------------------------------------------
  // 统一导入（kind 分派，输出同一导入报告）
  // ---------------------------------------------------------------------

  /// 统一导入报告：`{imported, updated, skipped, failed, errors[], failures[], sources[]}`。
  ///
  /// 书源的 `imported` 与视频源的 `added` 在这里统一成 `imported`，失败项
  /// 统一为 `{name,url,reason}`，App 可直接复用同一套结果提示。
  Map<String, Object?> _bookReport(SourceImportResult result) =>
      <String, Object?>{
        'imported': result.imported,
        'updated': result.updated,
        'skipped': result.skipped,
        'failed': result.failures.length,
        'errors': [for (final f in result.failures) _failureText(f)],
        'failures': [for (final f in result.failures) f.toJson()],
        'sources': [for (final s in result.sources) s.toJson()],
      };

  Map<String, Object?> _videoReport(VideoImportResult result) =>
      <String, Object?>{
        'imported': result.added,
        'updated': result.updated,
        'skipped': result.skipped,
        'failed': result.failed,
        'errors': result.errors,
        'failures': [for (final f in result.failures) f.toJson()],
        'sources': [for (final s in result.sources) s.toJson()],
      };

  Future<Map<String, Object?>> importText(
    String kindRaw,
    String text,
    bool overwrite,
  ) async {
    final kind = kindOf(kindRaw);
    if (kind == SourceKind.book) {
      return _bookReport(await _book.importText(text, overwrite: overwrite));
    }
    return _videoReport(_video.importText(text, overwrite: overwrite));
  }

  Future<Map<String, Object?>> importFiles(
    String kindRaw,
    List<String> dataList,
    bool overwrite,
    List<String> labels,
  ) async {
    final kind = kindOf(kindRaw);
    if (kind == SourceKind.book) {
      return _bookReport(
        await _book.importManyBase64(dataList, overwrite, labels),
      );
    }
    return _videoReport(
      _video.importManyBase64(
        dataList,
        overwrite: overwrite,
        labels: labels,
      ),
    );
  }

  Future<Map<String, Object?>> importFromUrl(
    String kindRaw,
    String rawUrl,
    bool overwrite,
  ) async {
    final kind = kindOf(kindRaw);
    final url = _ref(rawUrl);
    if (kind == SourceKind.book) {
      return _bookReport(await _book.importFromURL(url, overwrite));
    }
    return _videoReport(
      await _video.importFromUrl(url, overwrite: overwrite),
    );
  }

  // ---------------------------------------------------------------------
  // 登录代理（SourceLoginPort 透传）
  // ---------------------------------------------------------------------

  LoginProfileView loginProfile(String kind, String ref) =>
      _login.profile(kind, ref);
  String loginHeader(String kind, String ref) => _login.header(kind, ref);
  Future<Map<String, String>> loginHeaders(String kind, String ref) =>
      _login.loginHeaders(kind, ref);
  Future<LoginResultView> login(
    String kind,
    String ref,
    Map<String, String> form,
  ) =>
      _login.login(kind, ref, form);
  Future<LoginResultView> loginRunAction(
    String kind,
    String ref,
    String action,
    Map<String, String> form,
  ) =>
      _login.runAction(kind, ref, action, form);
  Future<LoginResultView> loginSaveHeader(
    String kind,
    String ref,
    String header,
  ) =>
      _login.saveHeader(kind, ref, header);
  Future<LoginResultView> loginImportWebCookies(
    String kind,
    String ref,
    String cookie,
    String userAgent, {
    String jarJson = '',
  }) =>
      _login.importWebCookies(kind, ref, cookie, userAgent, jarJson: jarJson);
  Future<LoginResultView> loginImportWebTokens(
    String kind,
    String ref,
    Map<String, String> tokens,
  ) =>
      _login.importWebTokens(kind, ref, tokens);
  Future<void> loginClear(String kind, String ref, bool withForm) =>
      _login.clear(kind, ref, withForm);
  Future<LoginProbeView> loginCheck(String kind, String ref, String probeUrl) =>
      _login.check(kind, ref, probeUrl);
}
