import 'dart:convert';
import 'dart:math';

import '../../domain/video.dart';
import '../../kernel/errors.dart';
import '../../media/media_cache.dart';
import '../../media/media_server.dart';
import '../../media/media_session.dart';
import '../../media/media_error.dart';
import '../../media/upstream.dart';
import '../service_args.dart';
import 'video_fetch_service.dart';

/// 播放会话管理：取流 → 建会话 → 回环代理入口 → 限额与释放。
class VideoPlayService {
  VideoPlayService({
    required this.fetch,
    required this.homeDir,
    this.allowLocal = false,
    MediaUpstream? upstream,
    MediaCache? cache,
  })  : _upstream = upstream ?? MediaUpstream(allowLocal: allowLocal, net: fetch.net),
        _cache = cache ?? MediaCache(homeDir),
        _server = MediaServer(allowLocal: allowLocal);

  final VideoFetchService fetch;
  final String homeDir;
  final bool allowLocal;
  final MediaUpstream _upstream;
  final MediaCache _cache;
  final MediaServer _server;
  final Map<String, MediaSession> _sessions = {};

  static const int maxSessions = 4;

  MediaServer get server => _server;
  MediaCache get cache => _cache;
  int get sessionCount => _sessions.length;

  String entryUrlOf(MediaSession session) => _server.entryUrlOf(session);

  /// 宿主把播放页资产注册到回环服务，使播放页与媒体分片同源。
  void registerStaticAsset(String path, List<int> bytes, String contentType) =>
      _server.registerStatic(path, MediaAsset(bytes, contentType));

  /// 注册一个已准备好的会话（供测试与宿主手工管理）。
  void registerSession(MediaSession session) {
    _server.register(session);
    _sessions[session.sessionId] = session;
  }

  Future<void> start() => _server.start();

  Future<VideoPlayResult> play(
    String sourceUrl,
    String workUrl,
    String epUrl,
    String optsJson,
  ) async {
    await _server.start();
    final result = await fetch.fetchStreams(sourceUrl, workUrl, epUrl);
    if (result.streams.isEmpty) {
      throw LegadoException(
        ErrorCode.sourceEmpty,
        '取流失败: ${result.errors.join('; ')}',
      );
    }
    var wanted = 0;
    if (optsJson.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(optsJson);
        if (decoded is Map && decoded['streamIndex'] != null) {
          wanted = asInt(decoded['streamIndex']);
        }
      } on FormatException {
        // 宽松处理，视作未指定。
      }
    }
    if (wanted < 0 || wanted >= result.streams.length) wanted = 0;

    // 最多 4 个会话，LRU 关闭最老。
    while (_sessions.length >= maxSessions) {
      final oldest = _sessions.keys.first;
      closeSession(oldest);
    }

    final random = Random.secure();
    final sessionId = _hex(random, 8);
    final token = _hex(random, 24);
    final sourceHeaders = await fetch.sourceHeadersOf(sourceUrl);
    final session = MediaSession(
      sessionId: sessionId,
      token: token,
      sourceUrl: sourceUrl,
      workUrl: workUrl,
      epId: epUrl,
      streams: result.streams,
      selectedIndex: wanted,
      upstream: _upstream,
      cache: _cache,
      sourceHeaders: sourceHeaders,
      allowLocal: allowLocal,
      // 书源声明的清单/密钥解密钩子（streams[].decrypt）统一走规则引擎求值。
      hookEvaluator: (rule, input, url) =>
          fetch.evalStreamHook(sourceUrl, rule, input, url),
    );
    try {
      await session.prepare();
    } on MediaErrorException catch (e) {
      throw LegadoException(e.error.code, e.error.toString(), cause: e);
    }
    _server.register(session);
    _sessions[sessionId] = session;

    return VideoPlayResult(
      sessionId: sessionId,
      entryUrl: _server.entryUrlOf(session),
      format: result.streams[wanted].format,
      streams: [
        for (var i = 0; i < result.streams.length; i++)
          VideoStreamView(
            index: i,
            format: result.streams[i].format,
            label: result.streams[i].label,
            quality: result.streams[i].quality,
            preferred: result.streams[i].preferred,
          ),
      ],
      selectedIndex: wanted,
      workTitle: workUrl,
      epTitle: epUrl,
    );
  }

  void closeSession(String sessionId) {
    final session = _sessions.remove(sessionId);
    if (session == null) return;
    _server.unregister(session.token);
    session.close();
  }

  VideoSessionStats stats(String sessionId) =>
      _sessions[sessionId]?.stats() ?? const VideoSessionStats();

  void clearCache() => _cache.clear();

  Future<void> close() async {
    for (final session in _sessions.values) {
      _server.unregister(session.token);
      session.close();
    }
    _sessions.clear();
    await _server.close();
    _upstream.close();
  }

  static String _hex(Random random, int bytes) {
    final buffer = StringBuffer();
    for (var i = 0; i < bytes; i++) {
      buffer.write(random.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }
}
