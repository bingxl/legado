/// 播放页 JS ↔ Flutter 桥协议（v1）。
///
/// 编码与解码都是纯 Dart，便于单测覆盖；网页侧实现见
/// `assets/video_player/player.js`。任何未知版本/类型或缺失字段都按安全零值处理，
/// 不让桥消息把播放页搞崩。
library;

import 'dart:convert';

enum VideoBridgeEventType {
  ready,
  state,
  progress,
  quality,
  ended,
  error,
  back,
  episodes,
  retry,
  reloadStream,
  selectStream,
  unknown,
}

class VideoBridgeEvent {
  const VideoBridgeEvent({
    required this.type,
    this.playing = false,
    this.buffering = false,
    this.ended = false,
    this.positionSec = 0,
    this.durationSec = 0,
    this.bufferedAheadSec = 0,
    this.label = '',
    this.level = 0,
    this.index = 0,
    this.code = '',
    this.stage = '',
    this.message = '',
    this.retryable = true,
  });

  final VideoBridgeEventType type;
  final bool playing;
  final bool buffering;
  final bool ended;
  final double positionSec;
  final double durationSec;
  final double bufferedAheadSec;
  final String label;
  final int level;
  final int index;
  final String code;
  final String stage;
  final String message;
  final bool retryable;

  static VideoBridgeEvent? decode(Object? raw) {
    final map = raw is Map ? raw : (raw is String ? _tryJson(raw) : null);
    if (map == null) return null;
    if (map['v'] != 1) return null;
    final type = switch ('${map['type'] ?? ''}') {
      'ready' => VideoBridgeEventType.ready,
      'state' => VideoBridgeEventType.state,
      'progress' => VideoBridgeEventType.progress,
      'quality' => VideoBridgeEventType.quality,
      'ended' => VideoBridgeEventType.ended,
      'error' => VideoBridgeEventType.error,
      'back' => VideoBridgeEventType.back,
      'episodes' => VideoBridgeEventType.episodes,
      'retry' => VideoBridgeEventType.retry,
      'reloadStream' => VideoBridgeEventType.reloadStream,
      'selectStream' => VideoBridgeEventType.selectStream,
      _ => VideoBridgeEventType.unknown,
    };
    return VideoBridgeEvent(
      type: type,
      playing: map['playing'] == true,
      buffering: map['buffering'] == true,
      ended: map['ended'] == true,
      positionSec: _num(map['positionSec']),
      durationSec: _num(map['durationSec']),
      bufferedAheadSec: _num(map['bufferedAheadSec']),
      label: '${map['label'] ?? ''}',
      level: _int(map['level']),
      index: _int(map['index']),
      code: '${map['code'] ?? ''}',
      stage: '${map['stage'] ?? ''}',
      message: '${map['message'] ?? ''}',
      retryable: map['retryable'] != false,
    );
  }

  static Map<String, Object?>? _tryJson(String raw) {
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map ? Map<String, Object?>.from(decoded) : null;
    } on FormatException {
      return null;
    }
  }

  static double _num(Object? v) {
    if (v is num) return v.toDouble();
    return double.tryParse('$v') ?? 0;
  }

  static int _int(Object? v) {
    if (v is num) return v.toInt();
    return int.tryParse('$v') ?? 0;
  }
}

/// 把 Flutter → JS 命令编码成 `window.VideoBridge.command(...)` 的调用脚本。
String encodeVideoBridgeCommand(Map<String, Object?> command) {
  final payload = <String, Object?>{'v': 1, ...command};
  return 'window.VideoBridge.command(${jsonEncode(payload)})';
}

/// 按内核细码给出面向用户的中文原因与建议。
String videoErrorMessage(String code, [String? detail]) {
  final suffix = (detail ?? '').trim();
  final base = switch (code) {
    'STREAM_EXPIRED' => '直链已过期，请重新取流或换线路',
    'MEDIA_URL_FORBIDDEN' => '媒体地址被拒绝，请检查书源或重新取流',
    'MEDIA_PLAYLIST_HTML' => '上游返回了登录页而非播放清单，请检查书源登录态',
    'MEDIA_PLAYLIST_INVALID' => '播放清单格式无效，请换线路或重新取流',
    'MEDIA_UNSUPPORTED_CRYPT' => '此流使用不支持的加密方式（含 DRM / SAMPLE-AES）',
    'MEDIA_DECRYPT_FAILED' => '播放清单或密钥解密失败，请检查书源解密规则或重新取流',
    'MEDIA_UNSUPPORTED_BYTERANGE' => '此流的 BYTERANGE 分片暂不支持，请换清晰度或线路',
    'MEDIA_UNSUPPORTED_FORMAT' => '此媒体格式暂不支持，请换清晰度或线路',
    'MEDIA_KEY_ERROR' => '解密密钥获取失败，请重新取流',
    'MEDIA_TIMEOUT' => '连接上游超时，可重试或换线路',
    'MEDIA_NET' => '网络错误，可重试或换线路',
    'MEDIA_CODEC' => '浏览器无法解码该清晰度，请换清晰度或线路',
    'MEDIA_SOURCE_INVALID' => '视频源规则无效',
    '' => '播放失败，请重试',
    _ => '播放失败（$code），可重试或换线路',
  };
  return suffix.isEmpty ? base : '$base：$suffix';
}
