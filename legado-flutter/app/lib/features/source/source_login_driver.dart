import 'dart:convert';

import 'source_admin_api.dart';
import 'source_api.dart';

/// 登录页的统一数据通道：书源走 `SourceLogin.*`（int id），
/// 视频源走 `SourceAdmin.Login*`（kind=video + sourceUrl）。
///
/// 两套登录页收敛为一个 [SourceLoginPage] 后，页面只依赖本接口；
/// 视图 DTO 字段两边本来就一致（`LoginProfileView` / `LoginResultView`）。
abstract class SourceLoginDriver {
  /// 界面文案里的源类型名（书源 / 视频源）。
  String get kindLabel;

  /// 页面标题兜底（profile 加载前）。
  String get fallbackTitle;

  Future<Map<String, dynamic>> profile();
  Future<Map<String, dynamic>> login(Map<String, String> form);
  Future<Map<String, dynamic>> runAction(
    String action,
    Map<String, String> form,
  );
  Future<Map<String, dynamic>> saveHeader(String header);
  Future<Map<String, dynamic>> check(String probeUrl);
  Future<void> clear(bool withForm);
  Future<Map<String, String>> loginHeaders();
  Future<Map<String, dynamic>> importWebCookies(
    String cookie,
    String userAgent,
    List<Map<String, Object?>> jar,
  );
  Future<void> importWebTokens(Map<String, String> tokens);
}

class BookSourceLoginDriver implements SourceLoginDriver {
  BookSourceLoginDriver(this.sourceId);

  final int sourceId;

  @override
  String get kindLabel => '书源';

  @override
  String get fallbackTitle => '书源登录';

  @override
  Future<Map<String, dynamic>> profile() => SourceApi.loginProfile(sourceId);

  @override
  Future<Map<String, dynamic>> login(Map<String, String> form) =>
      SourceApi.login(sourceId, form);

  @override
  Future<Map<String, dynamic>> runAction(
    String action,
    Map<String, String> form,
  ) =>
      SourceApi.runLoginAction(sourceId, action, form);

  @override
  Future<Map<String, dynamic>> saveHeader(String header) =>
      SourceApi.saveLoginHeader(sourceId, header);

  @override
  Future<Map<String, dynamic>> check(String probeUrl) =>
      SourceApi.checkLogin(sourceId, probeUrl);

  @override
  Future<void> clear(bool withForm) => SourceApi.clearLogin(sourceId, withForm);

  @override
  Future<Map<String, String>> loginHeaders() => SourceApi.loginHeaders(sourceId);

  @override
  Future<Map<String, dynamic>> importWebCookies(
    String cookie,
    String userAgent,
    List<Map<String, Object?>> jar,
  ) =>
      SourceApi.importWebCookies(
        sourceId,
        cookie,
        userAgent,
        jar: jar,
      );

  @override
  Future<void> importWebTokens(Map<String, String> tokens) async {
    await SourceApi.importWebTokens(sourceId, tokens);
  }
}

/// 视频源驱动：走统一登录端口 `SourceAdmin.Login*`（内部转
/// `VideoLoginService`，`source_login` 键 `video:<url>`）。
class VideoSourceLoginDriver implements SourceLoginDriver {
  VideoSourceLoginDriver(this.sourceUrl);

  final String sourceUrl;

  static const String _kind = SourceAdminApi.kindVideo;

  @override
  String get kindLabel => '视频源';

  @override
  String get fallbackTitle => '视频源登录';

  @override
  Future<Map<String, dynamic>> profile() =>
      SourceAdminApi.loginProfile(_kind, sourceUrl);

  @override
  Future<Map<String, dynamic>> login(Map<String, String> form) =>
      SourceAdminApi.login(_kind, sourceUrl, form);

  @override
  Future<Map<String, dynamic>> runAction(
    String action,
    Map<String, String> form,
  ) =>
      SourceAdminApi.runLoginAction(_kind, sourceUrl, action, form);

  @override
  Future<Map<String, dynamic>> saveHeader(String header) =>
      SourceAdminApi.saveLoginHeader(_kind, sourceUrl, header);

  @override
  Future<Map<String, dynamic>> check(String probeUrl) =>
      SourceAdminApi.checkLogin(_kind, sourceUrl, probeUrl);

  @override
  Future<void> clear(bool withForm) =>
      SourceAdminApi.clearLogin(_kind, sourceUrl, withForm);

  @override
  Future<Map<String, String>> loginHeaders() =>
      SourceAdminApi.loginHeaders(_kind, sourceUrl);

  @override
  Future<Map<String, dynamic>> importWebCookies(
    String cookie,
    String userAgent,
    List<Map<String, Object?>> jar,
  ) {
    return SourceAdminApi.importWebCookies(
      _kind,
      sourceUrl,
      cookie,
      userAgent,
      jar: jar.isEmpty ? '' : jsonEncode(jar),
    );
  }

  @override
  Future<void> importWebTokens(Map<String, String> tokens) async {
    await SourceAdminApi.importWebTokens(_kind, sourceUrl, tokens);
  }
}
