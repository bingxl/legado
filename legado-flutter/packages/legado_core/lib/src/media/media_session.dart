import 'dart:convert';
import 'dart:typed_data';

import '../domain/video.dart';
import 'hls.dart';
import 'media_cache.dart';
import 'media_error.dart';
import 'upstream.dart';

/// 回环代理返回给播放页的响应。
class MediaResponse {
  const MediaResponse({
    this.statusCode = 200,
    this.headers = const {},
    this.bodyBytes = const [],
  });

  final int statusCode;
  final Map<String, String> headers;
  final List<int> bodyBytes;
}

/// 书源响应解密钩子求值器：`(rule, input, url) => 原始结果`。
///
/// 由 `VideoPlayService` 注入（实际走规则引擎执行书源 `streams[].decrypt`），
/// 媒体层本身不解释站点算法。
typedef MediaHookEvaluator = Future<Object?> Function(
  String rule,
  String input,
  String url,
);

class _Resource {
  _Resource({
    required this.url,
    required this.kind,
    this.headers = const {},
    this.mirrors = const [],
    this.inlineKey,
    this.decryptRule = '',
  });

  final String url;
  final String kind;
  final Map<String, String> headers;
  final List<String> mirrors;
  final List<int>? inlineKey;

  /// `kind == 'key'` 时的响应解密钩子规则串（空=不钩）。
  final String decryptRule;
}

class _ManifestEntry {
  _ManifestEntry(this.text, this.finalUri, this.at);

  final String text;
  final Uri finalUri;
  final DateTime at;
}

/// 单个播放会话：把上游流改写为仅供本机播放页访问的入口。
class MediaSession {
  MediaSession({
    required this.sessionId,
    required this.token,
    required this.sourceUrl,
    required this.workUrl,
    required this.epId,
    required this.streams,
    required this.selectedIndex,
    required this.upstream,
    required this.cache,
    required this.sourceHeaders,
    this.allowLocal = false,
    this.hookEvaluator,
  });

  final String sessionId;
  final String token;
  final String sourceUrl;
  final String workUrl;
  final String epId;
  final List<VideoStream> streams;
  final int selectedIndex;
  final MediaUpstream upstream;
  final MediaCache cache;
  final Map<String, String> sourceHeaders;
  final bool allowLocal;
  final MediaHookEvaluator? hookEvaluator;

  final Map<String, _Resource> _resources = {};
  final Map<String, String> _variantUrls = {};
  final Map<String, String> _audioUrls = {};
  final Map<String, _ManifestEntry> _manifestCache = {};
  int _nextId = 1;
  int _segments = 0;
  int _bytes = 0;
  int _errors = 0;
  bool _closed = false;

  VideoStream get selected => streams[selectedIndex];

  String get entryPath => selected.format == 'hls' ? '/master.m3u8' : '/direct';

  VideoSessionStats stats() => VideoSessionStats(
        segments: _segments,
        bytes: _bytes,
        cacheHits: cache.hits,
        errors: _errors,
      );

  void close() {
    _closed = true;
    _resources.clear();
    _manifestCache.clear();
    _variantUrls.clear();
    _audioUrls.clear();
  }

  /// 准备入口。HLS 会先拉一次主/媒体清单校验并按本地路由注册资源。
  Future<String> prepare() async {
    if (selected.format == 'mp4') {
      _resources['direct'] = _Resource(
        url: selected.url,
        kind: 'direct',
        headers: selected.headers,
        mirrors: selected.mirrors,
      );
      return entryPath;
    }
    if (selected.format != 'hls') {
      throw mediaFailure(MediaErrorCode.unsupportedFormat, MediaStage.resolve,
          detail: '不支持的格式: ${selected.format}');
    }
    // 预热选中流清单：上游 HTML/403 在 Play 阶段就能暴露，而不是等到 WebView 黑屏。
    await _load(selected.url,
        headers: selected.headers,
        mirrors: selected.mirrors,
        keys: selected.keys,
        decryptRule: selected.manifestDecrypt,
        stage: MediaStage.playlist);
    return entryPath;
  }

  /// 处理 `/<token>` 之后的本地路由。
  Future<MediaResponse> handle(
    String subPath, {
    Map<String, String> requestHeaders = const {},
    String? range,
  }) async {
    if (_closed) {
      return _errorResponse(mediaFailure(MediaErrorCode.internal, MediaStage.resolve,
          detail: '会话已关闭').error);
    }
    final path = subPath.split('?').first;
    try {
      if (path == '/master.m3u8') {
        final text = await _masterManifest();
        return _m3u8(text);
      }
      final varMatch = RegExp(r'^/v/(\d+)(?:/(\d+))?/media\.m3u8$').firstMatch(path);
      if (varMatch != null) {
        final i = int.parse(varMatch.group(1)!);
        final j = varMatch.group(2) == null ? null : int.parse(varMatch.group(2)!);
        return _m3u8(await _variantManifest(i, j));
      }
      final audioMatch = RegExp(r'^/a/(\d+)(?:/(\d+))?/media\.m3u8$').firstMatch(path);
      if (audioMatch != null) {
        final i = int.parse(audioMatch.group(1)!);
        final j = audioMatch.group(2) == null ? null : int.parse(audioMatch.group(2)!);
        return _m3u8(await _audioManifest(i, j));
      }
      final resMatch = RegExp(r'^/(seg|init|key|direct)/(\d+)$').firstMatch(path);
      if (resMatch != null) {
        final resource = _resources['${resMatch.group(2)}'];
        if (resource == null) {
          throw mediaFailure(MediaErrorCode.playlistInvalid, MediaStage.resolve,
              detail: '未知资源: $path');
        }
        return await _resourceResponse(resource,
            range: resMatch.group(1) == 'direct' ? range : null);
      }
      if (path == '/direct') {
        final resource = _resources['direct'];
        if (resource == null) {
          throw mediaFailure(MediaErrorCode.playlistInvalid, MediaStage.resolve,
              detail: '缺少直链资源');
        }
        return await _resourceResponse(resource, range: range);
      }
      throw mediaFailure(MediaErrorCode.playlistInvalid, MediaStage.resolve,
          detail: '未知路由: $path');
    } on MediaErrorException catch (e) {
      _errors++;
      return _errorResponse(e.error);
    }
  }

  // ---- 清单生成 --------------------------------------------------------

  Future<String> _masterManifest() async {
    if (streams.length > 1) {
      final out = StringBuffer('#EXTM3U\n');
      for (var i = 0; i < streams.length; i++) {
        final s = streams[i];
        final label = s.label ?? '流 $i';
        final quality = s.quality ?? 0;
        var bandwidth = 1000000;
        if (quality >= 2160) {
          bandwidth = 8000000;
        } else if (quality >= 1080) {
          bandwidth = 4000000;
        } else if (quality >= 720) {
          bandwidth = 2500000;
        } else if (quality > 0) {
          bandwidth = quality * 2000;
        }
        final resolution = quality > 0 ? '${(quality * 16 / 9).round()}x$quality' : null;
        out.writeln('#EXT-X-STREAM-INF:BANDWIDTH=$bandwidth'
            '${resolution == null ? '' : ',RESOLUTION=$resolution'},NAME="$label"');
        // 清单内的 URI 必须是**带会话令牌前缀的绝对路径**：hls.js 等播放器按
        // RFC 3986 以入口地址（…/<token>/master.m3u8）为基准解析，若写成
        // `/v/0/media.m3u8` 会被解析到 `http://127.0.0.1:<port>/v/0/media.m3u8`，
        // 丢掉令牌段直接 404（hls.js 报 levelLoadError）。
        out.writeln('/$token/v/$i/media.m3u8');
      }
      return out.toString();
    }

    final loaded = await _load(selected.url,
        headers: selected.headers,
        mirrors: selected.mirrors,
        keys: selected.keys,
        decryptRule: selected.manifestDecrypt,
        stage: MediaStage.playlist);
    if (looksLikeMasterManifest(loaded.text)) {
      final master = parseHlsMasterManifest(loaded.text, loaded.finalUri);
      final idx = selectedIndex;
      final text = rewriteHlsMasterManifest(
        master,
        variantPath: (v) {
          _variantUrls['$idx:${v.index}'] = v.uri;
          // 同上：清单里所有本地路由都带令牌前缀，播放器按标准 URL 解析即可命中。
          return '/$token/v/$idx/${v.index}/media.m3u8';
        },
        audioPath: selectDefaultAudioTrack(master.audioTracks) == null
            ? null
            : (HlsAudioTrack t) {
                _audioUrls['$idx:${t.index}'] = t.uri;
                return '/$token/a/$idx/${t.index}/media.m3u8';
              },
      );
      return text;
    }
    return _rewriteMedia(loaded,
        headers: selected.headers,
        mirrors: selected.mirrors,
        keys: selected.keys,
        keyDecrypt: selected.keyDecrypt);
  }

  Future<String> _variantManifest(int streamIndex, int? variantIndex) async {
    if (streamIndex < 0 || streamIndex >= streams.length) {
      throw mediaFailure(MediaErrorCode.playlistInvalid, MediaStage.playlist);
    }
    final s = streams[streamIndex];
    // `/v/<i>/media.m3u8` 且 i 是源候选流索引：返回该流的主清单或媒体清单。
    if (variantIndex == null) {
      final loaded = await _load(s.url,
          headers: s.headers,
          mirrors: s.mirrors,
          keys: s.keys,
          decryptRule: s.manifestDecrypt,
          stage: MediaStage.playlist);
      if (!looksLikeMasterManifest(loaded.text)) {
        return _rewriteMedia(loaded,
            headers: s.headers,
            mirrors: s.mirrors,
            keys: s.keys,
            keyDecrypt: s.keyDecrypt);
      }
      final master = parseHlsMasterManifest(loaded.text, loaded.finalUri);
      final audio = selectDefaultAudioTrack(master.audioTracks);
      return rewriteHlsMasterManifest(
        master,
        variantPath: (v) {
          _variantUrls['$streamIndex:${v.index}'] = v.uri;
          return '/$token/v/$streamIndex/${v.index}/media.m3u8';
        },
        audioPath: audio == null
            ? null
            : (t) {
                _audioUrls['$streamIndex:${t.index}'] = t.uri;
                return '/$token/a/$streamIndex/${t.index}/media.m3u8';
              },
      );
    }
    final url = _variantUrls['$streamIndex:$variantIndex'];
    if (url == null) {
      throw mediaFailure(MediaErrorCode.playlistInvalid, MediaStage.playlist,
          detail: '未知变体: $streamIndex/$variantIndex');
    }
    final loaded = await _load(url,
        headers: s.headers,
        mirrors: s.mirrors,
        keys: s.keys,
        decryptRule: s.manifestDecrypt,
        stage: MediaStage.playlist);
    return _rewriteMedia(loaded,
        headers: s.headers,
        mirrors: s.mirrors,
        keys: s.keys,
        keyDecrypt: s.keyDecrypt);
  }

  Future<String> _audioManifest(int streamIndex, int? audioIndex) async {
    final url = _audioUrls['$streamIndex:$audioIndex'];
    if (url == null || streamIndex >= streams.length) {
      throw mediaFailure(MediaErrorCode.playlistInvalid, MediaStage.playlist,
          detail: '未知音轨: $streamIndex/$audioIndex');
    }
    final s = streams[streamIndex];
    final loaded = await _load(url,
        headers: s.headers,
        mirrors: s.mirrors,
        keys: s.keys,
        decryptRule: s.manifestDecrypt,
        stage: MediaStage.playlist);
    return _rewriteMedia(loaded,
        headers: s.headers,
        mirrors: s.mirrors,
        keys: s.keys,
        keyDecrypt: s.keyDecrypt);
  }

  // ---- 清单加载 / 改写 / 资源代理 --------------------------------------

  Future<({String text, Uri finalUri})> _load(
    String url, {
    Map<String, String> headers = const {},
    List<String> mirrors = const [],
    Map<String, String>? keys,
    String decryptRule = '',
    String stage = MediaStage.playlist,
  }) async {
    final uri = Uri.tryParse(url);
    if (uri == null) {
      throw mediaFailure(MediaErrorCode.playlistInvalid, stage, detail: '非法清单地址');
    }
    final cached = _manifestCache[url];
    if (cached != null &&
        !isLiveManifest(cached.text) &&
        DateTime.now().difference(cached.at).inSeconds < 5) {
      return (text: cached.text, finalUri: cached.finalUri);
    }
    final response = await upstream.fetch(
      uri,
      stage: stage,
      sourceHeaders: sourceHeaders,
      streamHeaders: headers,
      mirrors: mirrors,
    );
    var text = utf8Decode(response.bodyBytes);
    final hasHook = decryptRule.trim().isNotEmpty;
    if (hasHook) {
      text = await _decryptManifest(decryptRule, text, url, stage);
    }
    // 有解密钩子时上游常把密文标成 text/html（站点以 HTML 路由吐出 hex 密文体），
    // 此时只按解密后的正文嗅探 HTML，不能拿原始 content-type 误判。
    if (looksLikeHtml(text, hasHook ? '' : response.header('content-type'))) {
      throw mediaFailure(MediaErrorCode.playlistHtml, stage,
          httpStatus: response.statusCode,
          detail: '上游返回 HTML 而非 m3u8');
    }
    if (!text.contains('#EXTM3U')) {
      throw mediaFailure(MediaErrorCode.playlistInvalid, stage,
          httpStatus: response.statusCode,
          detail: '清单缺少 #EXTM3U');
    }
    if (!isLiveManifest(text)) {
      _manifestCache[url] = _ManifestEntry(text, response.finalUri, DateTime.now());
    }
    return (text: text, finalUri: response.finalUri);
  }

  /// 执行书源声明的清单解密钩子：入参为上游客器原文，返回明文清单文本。
  Future<String> _decryptManifest(
    String rule,
    String text,
    String url,
    String stage,
  ) async {
    final raw = await _runHook(rule, text, url, MediaStage.playlist);
    final out = raw is String ? raw : (raw == null ? '' : '$raw');
    if (out.trim().isEmpty) {
      throw mediaFailure(MediaErrorCode.decryptFailed, stage,
          detail: '清单解密钩子返回空');
    }
    return out;
  }

  /// 执行书源声明的密钥解密钩子：返回明文密钥字节。
  Future<List<int>> _decryptKey(String rule, String text, String url) async {
    final raw = await _runHook(rule, text, url, MediaStage.key);
    final bytes = _keyBytesOf(raw);
    if (bytes.isEmpty) {
      throw mediaFailure(MediaErrorCode.keyError, MediaStage.key,
          detail: '密钥解密钩子返回空');
    }
    return bytes;
  }

  Future<Object?> _runHook(
    String rule,
    String input,
    String url,
    String stage,
  ) async {
    final eval = hookEvaluator;
    if (eval == null) {
      throw mediaFailure(MediaErrorCode.decryptFailed, stage,
          detail: '书源声明了响应解密钩子，但宿主未提供求值器');
    }
    try {
      return await eval(rule, input, url);
    } on MediaErrorException {
      rethrow;
    } catch (e) {
      throw mediaFailure(MediaErrorCode.decryptFailed, stage,
          detail: '解密钩子执行失败: $e');
    }
  }

  /// 密钥钩子返回值归一化为字节：
  /// - JS 数组 → 逐元素取低 8 位；
  /// - 字符串 → 偶数长度全 hex 视为 hex 文本解码，否则按 UTF-8 原文取字节。
  static List<int> _keyBytesOf(Object? raw) {
    if (raw is List) {
      return [
        for (final e in raw)
          if (e is num) e.toInt() & 0xff else (int.tryParse('$e') ?? 0) & 0xff,
      ];
    }
    final s = raw is String ? raw.trim() : '';
    if (s.isEmpty) return const [];
    final hex = RegExp(r'^[0-9a-fA-F]+$');
    if (s.length.isEven && hex.hasMatch(s)) {
      return [
        for (var i = 0; i < s.length; i += 2)
          int.parse(s.substring(i, i + 2), radix: 16),
      ];
    }
    return utf8.encode(s);
  }

  String _rewriteMedia(
    ({String text, Uri finalUri}) loaded, {
    required Map<String, String> headers,
    required List<String> mirrors,
    Map<String, String>? keys,
    String keyDecrypt = '',
  }) =>
      rewriteHlsMediaManifest(
        loaded.text,
        baseUri: loaded.finalUri,
        mapUrl: (abs, kind) => _register(
          abs,
          kind,
          headers: headers,
          mirrors: mirrors,
          keys: keys,
          keyDecrypt: keyDecrypt,
        ),
      );

  String _register(
    String url,
    String kind, {
    Map<String, String> headers = const {},
    List<String> mirrors = const [],
    Map<String, String>? keys,
    String keyDecrypt = '',
  }) {
    final id = '${_nextId++}';
    List<int>? inlineKey;
    if (kind == 'key' && keys != null) {
      final keyText = keys[url] ?? keys[Uri.tryParse(url)?.pathSegments.last ?? ''];
      if (keyText != null) {
        try {
          final decoded = base64Decode(keyText);
          if (decoded.length == 16) inlineKey = decoded;
        } on FormatException {
          // 坏密钥由上游回退。
        }
      }
    }
    _resources[id] = _Resource(
      url: url,
      kind: kind,
      headers: headers,
      mirrors: mirrors,
      inlineKey: inlineKey,
      decryptRule: kind == 'key' ? keyDecrypt : '',
    );
    return '/$token/$kind/$id';
  }

  Future<MediaResponse> _resourceResponse(
    _Resource resource, {
    String? range,
  }) async {
    final contentType = switch (resource.kind) {
      'seg' => 'video/mp2t',
      'init' => 'video/mp4',
      'key' => 'application/octet-stream',
      _ => 'video/mp4',
    };
    if (resource.inlineKey != null) {
      return MediaResponse(
        statusCode: 200,
        headers: {'content-type': contentType},
        bodyBytes: resource.inlineKey!,
      );
    }
    final cached = range == null ? cache.get(resource.url) : null;
    if (cached != null) {
      _segments++;
      _bytes += cached.length;
      return MediaResponse(
        statusCode: 200,
        headers: {'content-type': contentType},
        bodyBytes: cached,
      );
    }
    final stage = switch (resource.kind) {
      'key' => MediaStage.key,
      'direct' => MediaStage.playlist,
      _ => MediaStage.segment,
    };
    final response = await upstream.fetch(
      Uri.parse(resource.url),
      stage: stage,
      sourceHeaders: sourceHeaders,
      streamHeaders: resource.headers,
      mirrors: resource.mirrors,
      range: range,
    );
    var bodyBytes = response.bodyBytes;
    var decrypted = false;
    final keyRule = resource.decryptRule.trim();
    if (resource.kind == 'key' && keyRule.isNotEmpty) {
      bodyBytes = await _decryptKey(
        keyRule,
        utf8Decode(response.bodyBytes),
        resource.url,
      );
      decrypted = true;
    }
    _segments++;
    _bytes += bodyBytes.length;
    if (range == null &&
        resource.kind != 'direct' &&
        bodyBytes.isNotEmpty &&
        response.statusCode == 200) {
      // 缓存解密后的字节：后续会话/分片复用同一份明文密钥。
      cache.put(resource.url, bodyBytes);
    }
    final headers = <String, String>{
      'content-type': contentType,
      'accept-ranges': 'bytes',
    };
    final contentRange = response.header('content-range');
    if (contentRange.isNotEmpty) headers['content-range'] = contentRange;
    if (decrypted) {
      headers['content-length'] = '${bodyBytes.length}';
    } else {
      final contentLength = response.header('content-length');
      if (contentLength.isNotEmpty) headers['content-length'] = contentLength;
    }
    return MediaResponse(
      statusCode: response.statusCode,
      headers: headers,
      bodyBytes: bodyBytes,
    );
  }

  MediaResponse _m3u8(String text) => MediaResponse(
        statusCode: 200,
        headers: {'content-type': 'application/vnd.apple.mpegurl'},
        bodyBytes: utf8.encode(text),
      );

  MediaResponse _errorResponse(MediaError error) => MediaResponse(
        statusCode: error.responseStatus,
        headers: {'x-legado-media-error': error.code},
        bodyBytes: utf8.encode(error.detail),
      );
}

/// 供播放页目标流选择使用的工具（按 preferred / quality 排序后的原始索引）。
List<int> orderedStreamIndices(List<VideoStream> streams) {
  final order = List<int>.generate(streams.length, (i) => i);
  order.sort((a, b) {
    final x = streams[a], y = streams[b];
    if (x.preferred != y.preferred) return x.preferred ? -1 : 1;
    return (y.quality ?? 0).compareTo(x.quality ?? 0);
  });
  return order;
}

/// 16 字节 IV 转 HLS 十六进制字符串。
String ivToHex(Uint8List iv) =>
    iv.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
