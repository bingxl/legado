import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../bridge/legado_client.dart';
import 'download_notification.dart';

/// 把内核的下载进度推到通知栏。
///
/// 触发方式照原版 `CacheBookService`：内核侧没有事件推送（app 与内核同进程，
/// 但只走方法表），所以用 1 秒一次的 `Cache.Progress` 轮询；两份下载
/// （阅读预取 + 缓存任务）由内核汇总成同一份快照，UI 侧不各算一套。
///
/// 用引用计数：阅读页与缓存页可能同时打开，只跑一个定时器；全部关掉即停，
/// 不在书架/设置页白轮询。
class DownloadWatcher {
  DownloadWatcher();

  static final DownloadWatcher instance = DownloadWatcher();

  static const String _title = '离线缓存';

  /// 测试注入点：默认走内核方法表，单测里换成假实现就不用起内核。
  @visibleForTesting
  Future<Object?> Function() loadProgress = _defaultLoadProgress;

  @visibleForTesting
  Future<void> Function() cancelAll = _defaultCancelAll;

  static Future<Object?> _defaultLoadProgress() =>
      LegadoClient.instance.call('Cache.Progress');

  static Future<void> _defaultCancelAll() =>
      LegadoClient.instance.call('Cache.CancelAll');

  /// 已显示的页数（引用计数）。
  int _refs = 0;
  Timer? _timer;
  bool _visible = false;
  bool _busy = false;
  StreamSubscription<String>? _actions;

  /// 阅读页/缓存页进入时调用，必须与 [detach] 成对。
  void attach() {
    _refs++;
    if (_timer != null) return;
    _actions ??= DownloadNotification.instance.actions.listen((event) {
      if (event == 'cancel') unawaited(cancel());
    });
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => tick());
    unawaited(tick());
  }

  void detach() {
    if (_refs > 0) _refs--;
    if (_refs > 0) return;
    _timer?.cancel();
    _timer = null;
    unawaited(_hide());
  }

  /// 取一次进度并同步通知（原版服务里 1 秒一次的循环体）。
  @visibleForTesting
  Future<void> tick() async {
    // 内核可能在上一秒还没回（大书统计慢），不能并发叠请求。
    if (_busy) return;
    _busy = true;
    try {
      final raw = await loadProgress();
      if (raw is! Map) return;
      if (raw['active'] != true) {
        await _hide();
        return;
      }
      _visible = true;
      await DownloadNotification.instance.show(
        title: _title,
        text: '${raw['text'] ?? ''}',
        progress: raw['done'] is int ? raw['done'] as int : 0,
        max: raw['total'] is int ? raw['total'] as int : 0,
      );
    } on Object {
      // 内核未就绪/正在退出：静默跳过，下一次 tick 再问。
    } finally {
      _busy = false;
    }
  }

  /// 通知栏「取消」：内核才是队列真值，这里只转发。
  @visibleForTesting
  Future<void> cancel() async {
    try {
      await cancelAll();
    } on Object {
      // 取消失败也把通知撤掉：留在通知栏只会让用户以为还在下。
    }
    await _hide();
  }

  Future<void> _hide() async {
    if (!_visible) return;
    _visible = false;
    await DownloadNotification.instance.hide();
  }
}
