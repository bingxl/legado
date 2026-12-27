import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

/// 下载进度通知（目前只有 Android 通知栏；Windows/测试环境静默降级）。
///
/// 刻意与朗读的 [TtsForegroundService] 分开：
/// * 朗读必须活过 Activity（音频不能断），所以是前台服务；
/// * 下载只是「读到哪、下到哪」的进度提示，阅读页/缓存页在前台时才有意义，
///   普通通知足够，也不需要前台服务类型与额外权限。
///
/// 默认空实现：测试环境没有 MethodChannel，也不该让可观测性改动把纯逻辑测试
/// 变成平台测试。真实 App 在 `main()` 里调 [usePlatform] 切换实现。
abstract class DownloadNotification {
  static DownloadNotification instance = const NoopDownloadNotification();

  /// App 启动时调用（只在 Android 上需要）。
  static void usePlatform() {
    if (instance is! MethodChannelDownloadNotification) {
      instance = const MethodChannelDownloadNotification();
    }
  }

  /// 通知栏按钮：目前只有 `cancel`。
  Stream<String> get actions;

  /// 弹出/更新通知。[max] <= 0 时进度条为不定态。
  Future<void> show({
    required String title,
    required String text,
    int progress = 0,
    int max = 0,
  });

  Future<void> hide();
}

/// 无平台通道时的空实现（测试 / 非 Android 平台）。
class NoopDownloadNotification implements DownloadNotification {
  const NoopDownloadNotification();

  @override
  Stream<String> get actions => const Stream<String>.empty();

  @override
  Future<void> show({
    required String title,
    required String text,
    int progress = 0,
    int max = 0,
  }) async {}

  @override
  Future<void> hide() async {}
}

class MethodChannelDownloadNotification implements DownloadNotification {
  const MethodChannelDownloadNotification();

  static const MethodChannel _channel = MethodChannel(
    'flutter.legado/download_notification',
  );
  static const EventChannel _events = EventChannel(
    'flutter.legado/download_events',
  );

  /// 没显示过就不要反复发 hide：通道调用虽然便宜，但每次都会穿到主线程。
  static bool _visible = false;

  @override
  Stream<String> get actions =>
      _events.receiveBroadcastStream().map((event) => '$event');

  @override
  Future<void> show({
    required String title,
    required String text,
    int progress = 0,
    int max = 0,
  }) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('update', <String, Object?>{
        'title': title,
        'text': text,
        'progress': progress,
        'max': max,
      });
      _visible = true;
    } on Object {
      // 平台不支持 / 通知权限被拒：静默降级，下载本身不受影响。
    }
  }

  @override
  Future<void> hide() async {
    if (!Platform.isAndroid || !_visible) return;
    _visible = false;
    try {
      await _channel.invokeMethod<void>('hide');
    } on Object {
      // 同上：撤通知失败不影响下载。
    }
  }
}
