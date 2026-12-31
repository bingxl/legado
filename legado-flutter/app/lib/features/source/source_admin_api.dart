import 'dart:convert';

import '../../core/bridge/dto.dart';
import '../../core/bridge/legado_client.dart';

/// 源管理统一域（`SourceAdmin.*`）的控制面封装。
///
/// 以 `kind`（`book` / `video`）+ `sourceUrl` 寻址两类源：统一导入、分组、
/// 批量、排序、变量、订阅、调试与登录端口。书源/视频源各自的旧 API 仍可用，
/// 新页面（视频源管理与统一导入/登录/调试）优先走这里。
class SourceAdminApi {
  SourceAdminApi._();

  static LegadoClient get _c => LegadoClient.instance;

  static const String kindBook = 'book';
  static const String kindVideo = 'video';

  // ── 统一导入 ─────────────────────────────────────────────

  /// 返回统一导入报告 `{imported, updated, skipped, failed, failures[], sources[]}`。
  static Future<Map<String, dynamic>> importText(
    String kind,
    String text, {
    bool overwrite = true,
  }) async {
    final data = await _c.call('SourceAdmin.ImportText', [
      kind,
      text,
      overwrite,
    ]);
    return asStringMap(data);
  }

  static Future<Map<String, dynamic>> importFiles(
    String kind,
    List<String> texts, {
    List<String> labels = const [],
    bool overwrite = true,
  }) async {
    final encoded = [
      for (final text in texts) base64Encode(utf8.encode(text)),
    ];
    final data = await _c.call('SourceAdmin.ImportFiles', [
      kind,
      encoded,
      overwrite,
      labels,
    ]);
    return asStringMap(data);
  }

  static Future<Map<String, dynamic>> importFromUrl(
    String kind,
    String url, {
    bool overwrite = true,
  }) async {
    final data = await _c.call('SourceAdmin.ImportFromUrl', [
      kind,
      url,
      overwrite,
    ]);
    return asStringMap(data);
  }

  // ── 分组 ────────────────────────────────────────────────

  static Future<List<Map<String, dynamic>>> listGroups(String kind) =>
      _c.callList('SourceAdmin.ListGroups', [kind]);

  static Future<int> renameGroup(String kind, String oldName, String newName) async =>
      (await _c.call('SourceAdmin.RenameGroup', [kind, oldName, newName]) as num)
          .toInt();

  static Future<int> deleteGroup(String kind, String name) async =>
      (await _c.call('SourceAdmin.DeleteGroup', [kind, name]) as num).toInt();

  static Future<int> addGroupToNoGroup(String kind, String group) async =>
      (await _c.call('SourceAdmin.AddGroupToNoGroup', [kind, group]) as num)
          .toInt();

  static Future<void> addToGroup(String kind, List<String> refs, String group) =>
      _c.call('SourceAdmin.AddToGroup', [kind, refs, group]);

  static Future<void> removeFromGroup(
    String kind,
    List<String> refs,
    String group,
  ) =>
      _c.call('SourceAdmin.RemoveFromGroup', [kind, refs, group]);

  // ── 批量与排序 ───────────────────────────────────────────

  static Future<void> setEnabledBatch(
    String kind,
    List<String> refs,
    bool enabled,
  ) =>
      _c.call('SourceAdmin.SetEnabledBatch', [kind, refs, enabled]);

  static Future<void> setExploreEnabledBatch(
    String kind,
    List<String> refs,
    bool enabled,
  ) =>
      _c.call('SourceAdmin.SetExploreEnabledBatch', [kind, refs, enabled]);

  static Future<void> deleteBatch(String kind, List<String> refs) =>
      _c.call('SourceAdmin.DeleteBatch', [kind, refs]);

  static Future<void> moveTop(String kind, List<String> refs) =>
      _c.call('SourceAdmin.MoveTop', [kind, refs]);

  static Future<void> moveBottom(String kind, List<String> refs) =>
      _c.call('SourceAdmin.MoveBottom', [kind, refs]);

  static Future<void> reorder(String kind, List<String> refs) =>
      _c.call('SourceAdmin.Reorder', [kind, refs]);

  // ── 变量 ────────────────────────────────────────────────

  static Future<Map<String, dynamic>> getVariable(String kind, String ref) async {
    final data = await _c.call('SourceAdmin.GetVariable', [kind, ref]);
    return asStringMap(data);
  }

  static Future<void> setVariable(String kind, String ref, String variable) =>
      _c.call('SourceAdmin.SetVariable', [kind, ref, variable]);

  // ── 订阅 ────────────────────────────────────────────────

  static Future<List<Map<String, dynamic>>> listSubscriptions(String kind) =>
      _c.callList('SourceAdmin.ListSubscriptions', [kind]);

  static Future<Map<String, dynamic>> saveSubscription(
    String kind, {
    required int id,
    required String name,
    required String url,
    required bool enabled,
    required int order,
  }) async {
    final data = await _c.call('SourceAdmin.SaveSubscription', [
      kind,
      id,
      name,
      url,
      enabled,
      order,
    ]);
    return asStringMap(data);
  }

  static Future<void> deleteSubscription(String kind, int id) =>
      _c.call('SourceAdmin.DeleteSubscription', [kind, id]);

  static Future<Map<String, dynamic>> syncSubscription(String kind, int id) async {
    final data = await _c.call('SourceAdmin.SyncSubscription', [kind, id]);
    return asStringMap(data);
  }

  static Future<List<Map<String, dynamic>>> syncAllSubscriptions(String kind) =>
      _c.callList('SourceAdmin.SyncAllSubscriptions', [kind]);

  // ── 调试 ────────────────────────────────────────────────

  static Future<Map<String, dynamic>> debugRun(
    String kind,
    String ref,
    String key,
  ) async {
    final data = await _c.call('SourceAdmin.DebugRun', [kind, ref, key]);
    return asStringMap(data);
  }

  // ── 登录端口 ─────────────────────────────────────────────

  static Future<Map<String, dynamic>> loginProfile(String kind, String ref) async =>
      asStringMap(await _c.call('SourceAdmin.LoginProfile', [kind, ref]));

  static Future<Map<String, dynamic>> login(
    String kind,
    String ref,
    Map<String, String> form,
  ) async =>
      asStringMap(await _c.call('SourceAdmin.Login', [kind, ref, form]));

  static Future<Map<String, dynamic>> runLoginAction(
    String kind,
    String ref,
    String action,
    Map<String, String> form,
  ) async =>
      asStringMap(await _c.call('SourceAdmin.LoginRunAction', [
        kind,
        ref,
        action,
        form,
      ]));

  static Future<Map<String, dynamic>> saveLoginHeader(
    String kind,
    String ref,
    String header,
  ) async =>
      asStringMap(await _c.call('SourceAdmin.LoginSaveHeader', [
        kind,
        ref,
        header,
      ]));

  static Future<Map<String, dynamic>> importWebCookies(
    String kind,
    String ref,
    String cookie,
    String userAgent, {
    String jar = '',
  }) async =>
      asStringMap(await _c.call('SourceAdmin.LoginImportWebCookies', [
        kind,
        ref,
        cookie,
        userAgent,
        jar,
      ]));

  static Future<Map<String, dynamic>> importWebTokens(
    String kind,
    String ref,
    Map<String, String> tokens,
  ) async =>
      asStringMap(await _c.call('SourceAdmin.LoginImportWebTokens', [
        kind,
        ref,
        tokens,
      ]));

  static Future<void> clearLogin(
    String kind,
    String ref,
    bool withForm,
  ) =>
      _c.call('SourceAdmin.LoginClear', [kind, ref, withForm]);

  static Future<Map<String, dynamic>> checkLogin(
    String kind,
    String ref,
    String probeUrl,
  ) async =>
      asStringMap(await _c.call('SourceAdmin.LoginCheck', [
        kind,
        ref,
        probeUrl,
      ]));

  static Future<Map<String, String>> loginHeaders(
    String kind,
    String ref,
  ) async {
    final data = await _c.call('SourceAdmin.LoginHeaders', [kind, ref]);
    if (data == null) return const <String, String>{};
    return (data as Map).map((k, v) => MapEntry('$k', '$v'));
  }
}
