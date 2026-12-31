import '../../domain/domain.dart';
import '../../kernel/errors.dart';
import '../../store/store.dart';
import '../login/login_service.dart';
import '../video/video_login_service.dart';

/// 统一登录端口：以 `(kind, url)` 寻址书源与视频源，返回同一套视图 DTO。
///
/// 书源侧仍由 [LoginService] 按整数 id 服务（对外保持 `SourceLogin.*` 语义），
/// 视频源侧由 [VideoLoginService] 按 url 服务（`Video.Login.*`）。本端口只做
/// 寻址翻译与分派，不改两边既有行为；`source_login` 键由各自服务按
/// `SourceLoginDao.getFor/deleteFor` 统一（书源 `book:<url>` 兼容旧裸 url，
/// 视频源 `video:<url>`）。
class SourceLoginPort {
  SourceLoginPort({
    required StoreDaos daos,
    required LoginService book,
    required VideoLoginService video,
  })  : _daos = daos,
        _book = book,
        _video = video;

  final StoreDaos _daos;
  final LoginService _book;
  final VideoLoginService _video;

  SourceKind kindOf(String raw) {
    try {
      return SourceKind.parse(raw);
    } on ArgumentError catch (e) {
      throw LegadoException(ErrorCode.invalid, '${e.message}');
    }
  }

  String _url(String kind, String ref) {
    final url = ref.trim();
    if (url.isEmpty) {
      throw const LegadoException(ErrorCode.invalid, 'sourceUrl 不能为空');
    }
    return url;
  }

  int _bookId(String ref) {
    final url = _url(SourceKind.book.wire, ref);
    final id = _daos.bookSource.rowIdOf(url);
    if (id == null) {
      throw LegadoException(ErrorCode.notFound, '书源不存在: $url');
    }
    return id;
  }

  LoginProfileView profile(String kindRaw, String ref) {
    final kind = kindOf(kindRaw);
    return switch (kind) {
      SourceKind.book => _book.profile(_bookId(ref)),
      SourceKind.video => _video.profile(_url(kindRaw, ref)),
    };
  }

  String header(String kindRaw, String ref) {
    final kind = kindOf(kindRaw);
    return switch (kind) {
      SourceKind.book => _book.header(_bookId(ref)),
      SourceKind.video => _video.header(_url(kindRaw, ref)),
    };
  }

  Future<Map<String, String>> loginHeaders(String kindRaw, String ref) {
    final kind = kindOf(kindRaw);
    return switch (kind) {
      SourceKind.book => _book.loginHeaders(_bookId(ref)),
      SourceKind.video => _video.loginHeaders(_url(kindRaw, ref)),
    };
  }

  Future<LoginResultView> login(
    String kindRaw,
    String ref,
    Map<String, String> form,
  ) {
    final kind = kindOf(kindRaw);
    return switch (kind) {
      SourceKind.book => _book.login(_bookId(ref), form),
      SourceKind.video => _video.login(_url(kindRaw, ref), form),
    };
  }

  /// `loginUi` 按钮脚本目前只有书源支持；视频源明确报不支持。
  Future<LoginResultView> runAction(
    String kindRaw,
    String ref,
    String action,
    Map<String, String> form,
  ) {
    final kind = kindOf(kindRaw);
    return switch (kind) {
      SourceKind.book => _book.runAction(_bookId(ref), action, form),
      SourceKind.video => throw const LegadoException(
          ErrorCode.invalid,
          '视频源不支持 loginUi 按钮脚本（RunAction 为书源专属）',
        ),
    };
  }

  Future<LoginResultView> saveHeader(
    String kindRaw,
    String ref,
    String header,
  ) {
    final kind = kindOf(kindRaw);
    return switch (kind) {
      SourceKind.book => _book.saveHeader(_bookId(ref), header),
      SourceKind.video => _video.saveHeader(_url(kindRaw, ref), header),
    };
  }

  Future<LoginResultView> importWebCookies(
    String kindRaw,
    String ref,
    String cookie,
    String userAgent, {
    String jarJson = '',
  }) {
    final kind = kindOf(kindRaw);
    return switch (kind) {
      SourceKind.book => _book.importWebCookies(
          _bookId(ref),
          cookie,
          userAgent,
          jarJson: jarJson,
        ),
      SourceKind.video => _video.importWebCookies(
          _url(kindRaw, ref),
          cookie,
          userAgent,
          jarJson: jarJson,
        ),
    };
  }

  Future<LoginResultView> importWebTokens(
    String kindRaw,
    String ref,
    Map<String, String> tokens,
  ) {
    final kind = kindOf(kindRaw);
    return switch (kind) {
      SourceKind.book => _book.importWebTokens(_bookId(ref), tokens),
      SourceKind.video => _video.importWebTokens(_url(kindRaw, ref), tokens),
    };
  }

  Future<void> clear(String kindRaw, String ref, bool withForm) {
    final kind = kindOf(kindRaw);
    return switch (kind) {
      SourceKind.book => _book.clear(_bookId(ref), withForm),
      SourceKind.video => _video.clear(_url(kindRaw, ref), withForm),
    };
  }

  Future<LoginProbeView> check(String kindRaw, String ref, String probeUrl) {
    final kind = kindOf(kindRaw);
    return switch (kind) {
      SourceKind.book => _book.check(_bookId(ref), probeUrl),
      SourceKind.video => _video.check(_url(kindRaw, ref), probeUrl),
    };
  }
}
