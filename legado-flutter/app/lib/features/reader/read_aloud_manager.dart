import 'dart:async';

import 'reader_controller.dart';
import 'tts_player.dart';
import '../settings/settings_store.dart';

/// 朗读会话的全局宿主。
///
/// 之前播放器是 `_TtsSheet` 的 state 字段，面板一关（包括从通知栏点回阅读页、
/// 在书页之间来回跳）就 `dispose()` → `stop()`，声音跟着断。这里把它抬到
/// 全局单例：面板只订阅和显示，真正的播放状态跨页面存活。
///
/// 会话与阅读页解耦：退出阅读页（[detach]）时若会话还在，管理器**接管**
/// 该页的 [ReaderController]，在后台继续自动翻页朗读——这正是原版
/// `TTSReadAloudService` 的语义（服务不随 Activity 销毁）。重新进入同一本书
/// （[takeDetached]）时把控制器交还阅读页，位置、分页、进度全部连续。
///
/// 会话只在三种情况下结束：用户停止（面板 / 通知栏 / 迷你条）、引擎报错、
/// 或全书读完；结束时统一落进度并释放被接管的控制器。
class ReadAloudManager {
  ReadAloudManager._() {
    _player = TtsPlayer(onFinished: _handleFinished);
    _player.addListener(_onPlayerChanged);
  }

  static final ReadAloudManager instance = ReadAloudManager._();

  late final TtsPlayer _player;
  TtsPlayer get player => _player;

  /// 驱动会话的阅读控制器。可能来自某个阅读页，也可能是被接管的（页面已退出）。
  ReaderController? _controller;

  /// [_controller] 是否已由管理器持有（阅读页退出、后台朗读中）。
  /// 为真时管理器负责在会话结束时 dispose 它。
  bool _ownsController = false;

  /// 正在等待释放的控制器：会话结束时若正好有一次自动翻页在飞，
  /// 直接 dispose 会让那次翻页的 `notifyListeners` 撞上已销毁对象，
  /// 所以延到翻页结束再释放。
  ReaderController? _retiring;

  bool _autoPage = true;
  bool _advancing = false;

  bool get hasSession => _player.hasSession;
  bool get autoPage => _autoPage;

  /// 会话绑定的控制器（迷你条/调试用）。后台朗读时为非空。
  ReaderController? get sessionController => _controller;

  /// 是否处于「阅读页已退出、后台继续朗读」状态。
  bool get inBackground => _ownsController;

  /// 面板打开时绑定当前阅读页。同一本书重开面板不会打断正在读的句子。
  ///
  /// 换到另一本书时先结束旧会话；若旧控制器是被接管的，一并释放，
  /// 避免两段正文同时往 core 写进度。
  void attach(ReaderController controller) {
    final previous = _controller;
    if (previous != null && !identical(previous, controller)) {
      final owned = _ownsController;
      _controller = null;
      _ownsController = false;
      if (_player.hasSession) unawaited(_player.stop());
      if (owned) _retire(previous);
    }
    _controller = controller;
    _ownsController = false;
    _autoPage = _readAutoPage();
    _syncTitle();
  }

  /// 阅读页销毁时调用。
  ///
  /// 返回 true 表示「管理器接管了控制器」，页面**不要** dispose 它——
  /// 朗读仍在后台跑，翻页还要靠它。返回 false 表示会话已结束，页面按原样收尾。
  bool detach(ReaderController controller) {
    if (!identical(_controller, controller)) return false;
    if (_player.hasSession) {
      _ownsController = true;
      return true;
    }
    _controller = null;
    _ownsController = false;
    return false;
  }

  /// 重新进入同一本书的阅读页时，取回后台朗读中的控制器。
  ///
  /// 返回非空表示阅读页应直接复用这个实例（保留章节/页码/分页结果），
  /// 之后它的生命周期重新归页面所有。
  ReaderController? takeDetached(int bookId) {
    final controller = _controller;
    if (!_ownsController || controller == null) return null;
    if (controller.bookId != bookId) return null;
    _ownsController = false;
    return controller;
  }

  /// 面板重新打开：有活动会话就沿用队列，否则按当前页重新分段。
  Future<void> ensureLoaded() async {
    if (_controller == null) return;
    if (hasSession && _player.segments.isNotEmpty) {
      _syncTitle();
      return;
    }
    await loadCurrentPage();
  }

  Future<void> loadCurrentPage({bool autoPlay = false}) async {
    final controller = _controller;
    if (controller == null) return;
    final segments = await controller.segmentCurrentPage();
    _player.load(segments);
    _syncTitle();
    if (autoPlay && segments.isNotEmpty) await _player.play();
  }

  /// 停止会话。无论面板是否打开都能调用（迷你条 / 通知栏）。
  Future<void> stop() async {
    await _player.stop();
    await _releaseIfIdle();
  }

  void setAutoPage(bool value) {
    _autoPage = value;
  }

  /// 一页读完自动翻页续读。
  ///
  /// 面板可能已经关闭、阅读页可能已经销毁，所以这逻辑不能放在 State 里；
  /// 被接管时 `_controller` 仍持有最后一次的视口尺寸，分页照常可用。
  Future<void> _handleFinished() async {
    if (!_autoPage || _advancing) return;
    final controller = _controller;
    if (controller == null) return;
    _advancing = true;
    try {
      final beforeChapter = controller.chapterIndex;
      final beforePage = controller.pageIndex;
      await controller.turnPage(1);
      if (!identical(_controller, controller)) return;
      final moved =
          controller.chapterIndex != beforeChapter ||
          controller.pageIndex != beforePage;
      if (!moved) {
        // 全书最后一页：停在末句，别让通知栏一直显示「正在朗读」。
        await _player.stop();
        return;
      }
      await loadCurrentPage(autoPlay: true);
    } on Object {
      // 后台翻页失败（网络/书源异常）：停掉会话，不再空转。
      await _player.stop();
    } finally {
      _advancing = false;
      final retiring = _retiring;
      _retiring = null;
      retiring?.dispose();
    }
  }

  /// 会话结束且没有阅读页接管时，释放被接管的控制器。
  Future<void> _releaseIfIdle() async {
    if (_player.hasSession || !_ownsController) return;
    final controller = _controller;
    _controller = null;
    _ownsController = false;
    if (controller != null) _retire(controller);
  }

  /// 释放控制器；有翻页在飞时延后到那一轮结束。
  void _retire(ReaderController controller) {
    if (_advancing) {
      _retiring = controller;
      return;
    }
    controller.dispose();
  }

  /// 播放器状态变化：会话一结束就回收后台控制器（落进度 + 通知书架刷新）。
  void _onPlayerChanged() {
    if (!_player.hasSession && _ownsController) {
      unawaited(_releaseIfIdle());
    }
  }

  void _syncTitle() {
    final controller = _controller;
    if (controller == null) return;
    _player.notificationTitle =
        '${controller.bookTitle} · ${controller.chapterTitle}';
  }

  static bool _readAutoPage() {
    final raw = SettingsStore.instance.values['reader.ttsAutoPage'];
    return raw == null ? true : raw == 'true';
  }
}
