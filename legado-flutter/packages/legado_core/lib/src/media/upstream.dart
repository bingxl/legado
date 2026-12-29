import 'dart:async';
import 'dart:convert' show Utf8Decoder;
import 'dart:io';

import '../net/net.dart';
import '../util/net_guard.dart';
import 'media_error.dart';

/// 上游响应（已跟随重定向并逐跳校验过公网 HTTPS）。
class MediaUpstreamResponse {
  const MediaUpstreamResponse({
    required this.statusCode,
    required this.headers,
    required this.bodyBytes,
    required this.finalUri,
  });

  final int statusCode;
  final Map<String, String> headers;
  final List<int> bodyBytes;
  final Uri finalUri;

  String header(String name) => headers[name.toLowerCase()] ?? '';

  String get text => utf8Decode(bodyBytes);
}

String utf8Decode(List<int> bytes) {
  try {
    return const Utf8Decoder().convert(bytes);
  } on FormatException {
    return String.fromCharCodes(bytes);
  }
}

/// 媒体上游请求器：头注入、逐跳重定向 SSRF 校验、Range、并发闸门、
/// 在途合并与镜像回退。
///
/// 媒体字节只经这里发出，播放页永远只访问内核回环地址。
class MediaUpstream {
  MediaUpstream({
    NetClient? net,
    this.allowLocal = false,
    this.timeout = const Duration(seconds: 22),
    this.maxConcurrency = 4,
    this.maxRedirects = 5,
  }) : _net = net ?? NetClient(maxRedirects: 0),
        _ownsNet = net == null;

  final NetClient _net;
  final bool _ownsNet;
  final bool allowLocal;
  final Duration timeout;
  final int maxConcurrency;
  final int maxRedirects;

  int _active = 0;
  final List<Completer<void>> _waiters = [];
  final Map<String, Future<MediaUpstreamResponse>> _inflight = {};

  void close() {
    if (_ownsNet) _net.close();
  }

  /// 拉取 [uri]，按 [sourceHeaders] < [streamHeaders] 合入请求头。
  ///
  /// [mirrors] 仅替换主机（同路径与查询串），按序作为同清晰度备用线路。
  Future<MediaUpstreamResponse> fetch(
    Uri uri, {
    String stage = MediaStage.segment,
    Map<String, String> sourceHeaders = const {},
    Map<String, String> streamHeaders = const {},
    String? range,
    List<String> mirrors = const [],
  }) async {
    final candidates = <Uri>[uri];
    for (final mirror in mirrors) {
      final m = Uri.tryParse(mirror);
      if (m == null) continue;
      final swapped = uri.replace(
        scheme: m.scheme,
        host: m.host,
        port: m.port,
        userInfo: '',
      );
      if (swapped != uri && !candidates.contains(swapped)) candidates.add(swapped);
    }

    MediaError? lastError;
    for (var attempt = 0; attempt < 2; attempt++) {
      for (final candidate in candidates) {
        try {
          return await _coalesced(
            candidate,
            stage: stage,
            headers: {...sourceHeaders, ...streamHeaders},
            range: range,
          );
        } on MediaErrorException catch (e) {
          lastError = e.error;
          // 终止型错误不换线路重试：403/410 是短时效地址过期，换镜像也无用。
          if (e.error.retryable == false &&
              (e.error.httpStatus != null &&
                  [401, 403, 404, 410, 451].contains(e.error.httpStatus))) {
            rethrow;
          }
        }
      }
    }
    throw MediaErrorException(lastError ??
        mediaFailure(
          MediaErrorCode.net,
          stage,
          detail: '上游请求失败',
        ).error);
  }

  Future<MediaUpstreamResponse> _coalesced(
    Uri uri, {
    required String stage,
    required Map<String, String> headers,
    String? range,
  }) {
    final key = '$uri|${range ?? ''}|${headers.entries.map((e) => '${e.key}=${e.value}').join('&')}';
    final existing = _inflight[key];
    if (existing != null) return existing;
    final future = _withSlot(() => _sendRedirects(
          uri,
          stage: stage,
          headers: headers,
          range: range,
        ));
    _inflight[key] = future;
    // ignore: discard_future
    future.whenComplete(() => _inflight.remove(key)).ignore();
    return future;
  }

  Future<MediaUpstreamResponse> _withSlot(
    Future<MediaUpstreamResponse> Function() run,
  ) async {
    if (_active >= maxConcurrency) {
      final completer = Completer<void>();
      _waiters.add(completer);
      await completer.future;
    }
    _active++;
    try {
      return await run();
    } finally {
      _active--;
      if (_waiters.isNotEmpty) _waiters.removeAt(0).complete();
    }
  }

  Future<MediaUpstreamResponse> _sendRedirects(
    Uri start, {
    required String stage,
    required Map<String, String> headers,
    String? range,
  }) async {
    var current = start;
    final currentHeaders = <String, String>{
      'range': ?range,
      'accept-encoding': 'identity',
      ...headers,
    };
    for (var hop = 0; hop <= maxRedirects; hop++) {
      if (!isPublicHttpsUrl(current.toString(), allowLocal: allowLocal)) {
        throw mediaFailure(
          MediaErrorCode.urlForbidden,
          stage,
          detail: '拒绝非公网 HTTPS 地址: ${current.host}',
        );
      }
      final HttpResponse response;
      try {
        response = await _net.send(HttpRequest(
          current,
          method: 'GET',
          headers: currentHeaders,
          timeout: timeout,
          promptOnChallenge: false,
        ));
      } on SocketException catch (e) {
        throw mediaFailure(MediaErrorCode.net, stage, detail: '$e');
      } on TimeoutException catch (e) {
        throw mediaFailure(MediaErrorCode.timeout, stage,
            retryable: true, detail: '$e');
      }

      if (response.isRedirect) {
        final location = response.header('location');
        if (location == null || location.isEmpty) {
          throw mediaFailure(
            MediaErrorCode.urlForbidden,
            stage,
            httpStatus: response.statusCode,
            detail: '重定向缺少 Location',
          );
        }
        final next = current.resolve(location);
        if (!isPublicHttpsUrl(next.toString(), allowLocal: allowLocal)) {
          throw mediaFailure(
            MediaErrorCode.urlForbidden,
            stage,
            detail: '重定向指向禁止地址: ${next.host}',
          );
        }
        // 跨主机剥离凭据类头；Referer 按站点策略保留。
        if (next.host != current.host) {
          currentHeaders.remove('cookie');
          currentHeaders.remove('authorization');
          currentHeaders.remove('origin');
        }
        current = next;
        continue;
      }

      if (response.isSuccess || response.statusCode == 206) {
        return MediaUpstreamResponse(
          statusCode: response.statusCode,
          headers: {
            for (final e in response.headers.entries)
              e.key.toLowerCase(): e.value.join(', '),
          },
          bodyBytes: response.bodyBytes,
          finalUri: response.finalUri,
        );
      }

      final status = response.statusCode;
      if ([403, 410, 451].contains(status)) {
        throw mediaFailure(MediaErrorCode.streamExpired, stage,
            httpStatus: status, detail: '上游返回 $status，直链可能已过期');
      }
      if (status == 401 || status == 404) {
        throw mediaFailure(MediaErrorCode.http(status), stage,
            httpStatus: status, detail: '上游返回 $status');
      }
      throw mediaFailure(MediaErrorCode.http(status), stage,
          httpStatus: status,
          retryable: status >= 500,
          detail: '上游返回 $status');
    }
    throw mediaFailure(
      MediaErrorCode.urlForbidden,
      stage,
      detail: '重定向次数超过上限',
    );
  }
}
