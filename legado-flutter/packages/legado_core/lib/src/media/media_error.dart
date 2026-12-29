/// 媒体代理错误模型（细码与阶段）。
///
/// 播放页从 `X-Legado-Media-Error` 读取细码，用来区分「重新取流」、
/// 「换线路」与「格式不支持」，而不是把一切失败都显示成「播放失败」。
library;

abstract final class MediaErrorCode {
  static const sourceInvalid = 'MEDIA_SOURCE_INVALID';
  static const urlForbidden = 'MEDIA_URL_FORBIDDEN';
  static const playlistHtml = 'MEDIA_PLAYLIST_HTML';
  static const playlistInvalid = 'MEDIA_PLAYLIST_INVALID';
  static const unsupportedCrypt = 'MEDIA_UNSUPPORTED_CRYPT';
  static const unsupportedByterange = 'MEDIA_UNSUPPORTED_BYTERANGE';
  static const unsupportedFormat = 'MEDIA_UNSUPPORTED_FORMAT';
  static const keyError = 'MEDIA_KEY_ERROR';
  /// 书源声明的响应解密钩子执行失败 / 返回空（见 `streams[].decrypt`）。
  static const decryptFailed = 'MEDIA_DECRYPT_FAILED';
  static const timeout = 'MEDIA_TIMEOUT';
  static const net = 'MEDIA_NET';
  static const streamExpired = 'STREAM_EXPIRED';
  static const codec = 'MEDIA_CODEC';
  static const internal = 'MEDIA_INTERNAL';

  static String http(int status) => 'MEDIA_HTTP_$status';
}

abstract final class MediaStage {
  static const resolve = 'resolve';
  static const playlist = 'playlist';
  static const segment = 'segment';
  static const key = 'key';
  static const decrypt = 'decrypt';
  static const decode = 'decode';
}

class MediaError {
  const MediaError({
    required this.code,
    required this.stage,
    this.httpStatus,
    this.retryable = false,
    this.detail = '',
  });

  final String code;
  final String stage;
  final int? httpStatus;
  final bool retryable;
  final String detail;

  /// 回环代理给播放页的 HTTP 状态码。
  int get responseStatus {
    final s = httpStatus;
    if (s != null && [401, 403, 404, 410, 451].contains(s)) return s;
    if (code == MediaErrorCode.urlForbidden) return 403;
    if (code == MediaErrorCode.unsupportedCrypt ||
        code == MediaErrorCode.unsupportedFormat ||
        code == MediaErrorCode.unsupportedByterange ||
        code == MediaErrorCode.decryptFailed ||
        code == MediaErrorCode.playlistInvalid ||
        code == MediaErrorCode.playlistHtml) {
      return 415;
    }
    if (code == MediaErrorCode.timeout) return 504;
    if (code == MediaErrorCode.streamExpired) return 410;
    return 502;
  }

  Map<String, Object?> toJson() => {
        'code': code,
        'stage': stage,
        'httpStatus': httpStatus,
        'retryable': retryable,
        'detail': detail,
      };

  @override
  String toString() => '$code($stage): $detail';
}

class MediaErrorException implements Exception {
  const MediaErrorException(this.error);

  final MediaError error;

  @override
  String toString() => error.toString();
}

MediaErrorException mediaFailure(
  String code,
  String stage, {
  int? httpStatus,
  bool retryable = false,
  String detail = '',
}) =>
    MediaErrorException(MediaError(
      code: code,
      stage: stage,
      httpStatus: httpStatus,
      retryable: retryable,
      detail: detail,
    ));
