import 'dart:io';

import 'media_error.dart';
import 'media_session.dart';

/// 由宿主注册到回环服务的只读静态资产（如播放页 HTML/JS/CSS）。
///
/// 让播放页与媒体分片同源，避免 `file://` 或自定义 origin 在 Android WebView /
/// Windows WebView2 上的跨源与资产路径差异。资产字节只由宿主提供，内核不解释其内容。
class MediaAsset {
  const MediaAsset(this.bytes, this.contentType);

  final List<int> bytes;
  final String contentType;
}

/// 本机回环媒体代理服务。
///
/// 只监听 `127.0.0.1` 随机端口，所有请求必须带会话令牌且 Host 精确匹配，
/// 防止 DNS rebinding 与局域网访问。播放页只访问这里发出的 URL。
class MediaServer {
  MediaServer({this.allowLocal = false});

  HttpServer? _server;
  final Map<String, MediaSession> _sessions = {};
  final Map<String, MediaAsset> _staticAssets = {};
  final bool allowLocal;

  bool get isRunning => _server != null;
  int get port => _server?.port ?? 0;

  Future<void> start() async {
    if (_server != null) return;
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen(_onRequest);
  }

  void register(MediaSession session) => _sessions[session.token] = session;

  void unregister(String token) => _sessions.remove(token);

  /// 注册按精确路径匹配的只读静态资产（路径须以 `/` 开头）。
  void registerStatic(String path, MediaAsset asset) {
    if (path.startsWith('/')) _staticAssets[path] = asset;
  }

  void unregisterStatic(String path) => _staticAssets.remove(path);

  String entryUrlOf(MediaSession session) =>
      'http://127.0.0.1:$port/${session.token}${session.entryPath}';

  Future<void> close() async {
    final server = _server;
    _server = null;
    _sessions.clear();
    _staticAssets.clear();
    if (server != null) await server.close(force: true);
  }

  Future<void> _onRequest(HttpRequest request) async {
    try {
      final response = await _dispatch(request);
      await _send(request.response, response);
    } catch (e) {
      final err = mediaFailure(MediaErrorCode.internal, MediaStage.resolve,
          detail: '$e');
      await _send(request.response, MediaResponse(
        statusCode: err.error.responseStatus,
        headers: {'x-legado-media-error': err.error.code},
      ));
    }
  }

  Future<MediaResponse> _dispatch(HttpRequest request) async {
    final cors = <String, String>{
      'access-control-allow-origin': '*',
      'access-control-allow-headers': 'Range',
      'access-control-expose-headers':
          'Content-Length, Content-Range, X-Legado-Media-Error',
      'cache-control': 'no-store',
    };
    if (request.method == 'OPTIONS') {
      return MediaResponse(statusCode: 204, headers: cors);
    }
    // Host 必须精确为本机回环地址 + 实际端口（防 DNS rebinding）。
    if (request.headers.value('host') != '127.0.0.1:$port') {
      return MediaResponse(
        statusCode: 403,
        headers: {
          ...cors,
          'x-legado-media-error': MediaErrorCode.urlForbidden,
        },
      );
    }
    // 静态资产同样受 Host 校验保护，但不要求会话令牌（播放页自身要先加载）。
    final staticAsset = _staticAssets[request.uri.path];
    if (staticAsset != null) {
      return MediaResponse(
        statusCode: 200,
        headers: {...cors, 'content-type': staticAsset.contentType},
        bodyBytes: staticAsset.bytes,
      );
    }
    final segments = request.uri.pathSegments;
    if (segments.isEmpty) {
      return MediaResponse(
        statusCode: 404,
        headers: {...cors, 'x-legado-media-error': MediaErrorCode.urlForbidden},
      );
    }
    final token = segments.first;
    final session = _sessions[token];
    if (session == null) {
      return MediaResponse(
        statusCode: 404,
        headers: {...cors, 'x-legado-media-error': MediaErrorCode.urlForbidden},
      );
    }
    final subPath = '/${segments.skip(1).join('/')}';
    final result = await session.handle(
      subPath,
      requestHeaders: () {
        final map = <String, String>{};
        request.headers.forEach((name, values) {
          map[name.toLowerCase()] = values.join(', ');
        });
        return map;
      }(),
      range: request.headers.value('range'),
    );
    return MediaResponse(
      statusCode: result.statusCode,
      headers: {...cors, ...result.headers},
      bodyBytes: result.bodyBytes,
    );
  }

  Future<void> _send(HttpResponse response, MediaResponse result) async {
    response.statusCode = result.statusCode;
    result.headers.forEach((key, value) {
      response.headers.set(key, value);
    });
    if (result.bodyBytes.isNotEmpty) {
      response.add(result.bodyBytes);
    }
    await response.close();
  }
}
