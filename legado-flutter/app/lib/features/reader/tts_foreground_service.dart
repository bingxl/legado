import 'dart:async';

import 'package:flutter/services.dart';

/// 朗读前台服务的抽象。
///
/// 系统 TTS 的声音不跟随 Activity 生命周期：切后台/锁屏后若不保活，Dart isolate
/// 会被暂停，正在念的句子直接断掉。Android 侧用 `startForeground` + 通知栏解决，
/// 这里只负责把「开/关/更新通知」和通知栏按钮的点击事件接回播放器。
///
/// 默认是空实现：测试环境没有 MethodChannel，也不该因为可观测性改动让纯逻辑测试
/// 变成平台测试。真实 App 在 `main()` 里调 [usePlatform] 切到通道实现。
abstract class TtsForegroundService {
  static TtsForegroundService instance = NoopTtsForegroundService();

  /// App 启动时调用（只在 Android 上需要）。
  static void usePlatform() {
    if (instance is! MethodChannelTtsForegroundService) {
      instance = MethodChannelTtsForegroundService();
    }
  }

  /// 通知栏按钮：`pause` / `resume` / `next` / `prev` / `stop`。
  Stream<String> get actions;

  /// [active] 为 false 时停掉服务并撤掉通知；为 true 时启动或更新通知。
  Future<void> sync({
    required bool active,
    required String title,
    required String text,
    required bool playing,
  });
}

/// 无平台通道时的空实现（测试 / 非 Android 平台）。
class NoopTtsForegroundService implements TtsForegroundService {
  const NoopTtsForegroundService();

  @override
  Stream<String> get actions => const Stream<String>.empty();

  @override
  Future<void> sync({
    required bool active,
    required String title,
    required String text,
    required bool playing,
  }) async {}
}

/// Android MethodChannel 实现。
class MethodChannelTtsForegroundService implements TtsForegroundService {
  static const MethodChannel _channel = MethodChannel('flutter.legado/tts_service');
  static const EventChannel _events = EventChannel(
    'flutter.legado/tts_service_events',
  );

  /// 通知栏只需要在会话期间存在；会话没开始时不要反复发 stop。
  bool _started = false;

  @override
  Stream<String> get actions =>
      _events.receiveBroadcastStream().map((event) => '$event');

  @override
  Future<void> sync({
    required bool active,
    required String title,
    required String text,
    required bool playing,
  }) async {
    try {
      if (!active) {
        if (_started) {
          await _channel.invokeMethod<void>('stop');
          _started = false;
        }
        return;
      }
      final arguments = <String, Object?>{
        'title': title,
        'text': text,
        'playing': playing,
      };
      if (_started) {
        await _channel.invokeMethod<void>('update', arguments);
      } else {
        await _channel.invokeMethod<void>('start', arguments);
        _started = true;
      }
    } on Object {
      // 平台不支持（Windows / 测试环境）时静默降级：朗读本身还能继续。
    }
  }
}
