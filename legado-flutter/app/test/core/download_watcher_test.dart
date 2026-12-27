import 'package:flutter_test/flutter_test.dart';
import 'package:legado/core/notifications/download_notification.dart';
import 'package:legado/core/notifications/download_watcher.dart';

/// 下载通知的驱动逻辑：只在有下载时显示、空闲即撤、取消要转给内核。
///
/// 真机行为（通知长什么样、权限弹窗）由 Android 侧保证；这里守的是
/// 「什么时候显示/撤掉」和「取消按钮落到哪个方法」——这两处错了表现为
/// 通知栏挂着一条永远不动或撤不掉的进度。
void main() {
  late _FakeNotification notification;
  late DownloadWatcher watcher;
  var cancelCalls = 0;

  setUp(() {
    notification = _FakeNotification();
    DownloadNotification.instance = notification;
    watcher = DownloadWatcher();
    cancelCalls = 0;
    watcher.cancelAll = () async => cancelCalls++;
  });

  tearDown(() {
    DownloadNotification.instance = const NoopDownloadNotification();
  });

  test('有下载时弹通知，文案与进度来自内核快照', () async {
    watcher.loadProgress = () async => <String, Object?>{
          'active': true,
          'done': 3,
          'total': 10,
          'text': '正在下载:1|等待中:5|失败:0|成功:3',
        };
    await watcher.tick();

    expect(notification.shown, 1);
    expect(notification.title, '离线缓存');
    expect(notification.text, '正在下载:1|等待中:5|失败:0|成功:3');
    expect(notification.progress, 3);
    expect(notification.max, 10);
  });

  test('空闲快照立刻撤通知；再变活跃会重新弹', () async {
    watcher.loadProgress = () async => <String, Object?>{'active': true, 'text': 'x'};
    await watcher.tick();
    expect(notification.visible, isTrue);

    watcher.loadProgress = () async => <String, Object?>{'active': false};
    await watcher.tick();
    expect(notification.visible, isFalse);

    watcher.loadProgress = () async => <String, Object?>{'active': true, 'text': 'y'};
    await watcher.tick();
    expect(notification.visible, isTrue);
    expect(notification.shown, 2);
  });

  test('取消按钮转成 Cache.CancelAll 并撤掉通知', () async {
    watcher.loadProgress = () async => <String, Object?>{'active': true, 'text': 'x'};
    await watcher.tick();

    await watcher.cancel();
    expect(cancelCalls, 1);
    expect(notification.visible, isFalse);
  });

  test('内核还没就绪（抛错）时静默跳过，不误撤已有通知', () async {
    watcher.loadProgress = () async => throw StateError('bridge 尚未初始化');
    await watcher.tick();
    expect(notification.shown, 0);
  });
}

class _FakeNotification implements DownloadNotification {
  int shown = 0;
  int hidden = 0;
  bool visible = false;
  String title = '';
  String text = '';
  int progress = 0;
  int max = 0;

  @override
  Stream<String> get actions => const Stream<String>.empty();

  @override
  Future<void> show({
    required String title,
    required String text,
    int progress = 0,
    int max = 0,
  }) async {
    shown++;
    visible = true;
    this.title = title;
    this.text = text;
    this.progress = progress;
    this.max = max;
  }

  @override
  Future<void> hide() async {
    hidden++;
    visible = false;
  }
}
