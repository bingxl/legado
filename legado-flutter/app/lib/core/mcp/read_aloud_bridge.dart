import 'dart:ui' show Size;

import 'package:legado_core/legado_core.dart'
    show ErrorCode, LegadoException, McpReadAloudBridge;

import '../bridge/legado_client.dart';
import '../../features/reader/read_aloud_manager.dart';
import '../../features/reader/reader_controller.dart';
import '../../features/reader/reader_prefs.dart';
import '../../features/settings/settings_store.dart';

/// App 侧朗读桥：把内核的 MCP 朗读工具接到 [ReadAloudManager] 与 [TtsPlayer]。
///
/// 与阅读页里的朗读面板共用同一个全局管理器，所以 MCP 控制与界面控制完全等价：
/// 暂停/切句/切章的状态、通知栏、后台保活、进度落盘都不会出现两套真值。
class AppReadAloudBridge implements McpReadAloudBridge {
  AppReadAloudBridge({LegadoClient? client})
      : _client = client ?? LegadoClient.instance;

  final LegadoClient _client;
  ReadAloudManager get _manager => ReadAloudManager.instance;

  ReaderController? get _controller => _manager.sessionController;

  @override
  Future<Map<String, Object?>> status() async {
    final player = _manager.player;
    final controller = _controller;
    return <String, Object?>{
      'hasSession': _manager.hasSession,
      'playing': player.playing,
      'speaking': player.speaking,
      'inBackground': _manager.inBackground,
      'bookId': controller?.bookId ?? 0,
      'bookTitle': controller?.bookTitle ?? '',
      'chapterIndex': controller?.chapterIndex ?? -1,
      'chapterTitle': controller?.chapterTitle ?? '',
      'segmentIndex': player.index,
      'segmentCount': player.segments.length,
      'speed': player.speed,
      'pitch': player.pitch,
      'autoPage': _manager.autoPage,
      'engineStatus': player.status.name,
      'error': player.error,
    };
  }

  @override
  Future<void> start() async {
    final controller = _controller;
    if (controller == null) {
      await _startFromShelf();
      return;
    }
    if (_manager.hasSession) {
      if (!_manager.player.playing) {
        await _manager.player.play();
      }
      return;
    }
    await _manager.ensureLoaded();
    if (_manager.player.segments.isEmpty) {
      await _manager.loadCurrentPage(autoPlay: true);
    } else {
      await _manager.player.play();
    }
    _checkEngineError();
  }

  /// 无活动会话时，从最近阅读记录（或书架首本）在后台起一次朗读。
  ///
  /// 复用 [ReadAloudManager.detach] 的接管语义：控制器由管理器持有，
  /// 若用户随后打开同一本书的阅读页，[takeDetached] 会把位置与会话原样交还。
  Future<void> _startFromShelf() async {
    int bookId = 0;
    final records = await _client.callList('Record.List', [0, 1]);
    if (records.isNotEmpty) {
      bookId = (records.first['bookId'] as num?)?.toInt() ?? 0;
    }
    if (bookId <= 0) {
      final books = await _client.callList('Shelf.ListBooks', [0, null]);
      if (books.isNotEmpty) {
        bookId = (books.first['id'] as num?)?.toInt() ?? 0;
      }
    }
    if (bookId <= 0) {
      throw const LegadoException(
        ErrorCode.notFound,
        '书架为空，无法开始朗读',
      );
    }

    final controller = ReaderController(
      bookId: bookId,
      initialChapter: -1,
      style: ReaderPrefs.style,
    );
    // 后台没有真实视口，给一个常规逻辑尺寸让分页器产出可朗读的段落。
    controller.ensureLayout(const Size(400, 800));
    try {
      await controller.load();
      _manager.attach(controller);
      await _manager.loadCurrentPage(autoPlay: true);
      _checkEngineError();
    } on Object {
      if (!identical(_manager.sessionController, controller)) {
        controller.dispose();
      }
      rethrow;
    }
  }

  void _checkEngineError() {
    final error = _manager.player.error;
    if (error != null && !_manager.player.playing) {
      throw LegadoException(ErrorCode.internal, error);
    }
  }

  ReaderController _requireController() {
    final controller = _controller;
    if (controller == null) {
      throw const LegadoException(
        ErrorCode.notFound,
        '当前没有活动朗读会话，请先调用 read_aloud_start',
      );
    }
    return controller;
  }

  @override
  Future<void> pause() async {
    if (!_manager.hasSession) return;
    await _manager.player.pause();
  }

  @override
  Future<void> stop() async {
    await _manager.stop();
  }

  @override
  Future<void> nextSentence() async {
    _requireController();
    await _manager.player.next();
  }

  @override
  Future<void> prevSentence() async {
    _requireController();
    await _manager.player.prev();
  }

  @override
  Future<void> nextChapter() async {
    final controller = _requireController();
    await controller.nextChapter();
    await _manager.loadCurrentPage(autoPlay: true);
  }

  @override
  Future<void> prevChapter() async {
    final controller = _requireController();
    await controller.prevChapter();
    await _manager.loadCurrentPage(autoPlay: true);
  }

  @override
  Future<void> setSpeed(double speed) async {
    await _manager.player.setSpeed(speed);
    await _persist('reader.ttsSpeed', speed.clamp(0.4, 2.0).toStringAsFixed(1));
  }

  @override
  Future<void> setPitch(double pitch) async {
    await _manager.player.setPitch(pitch);
    await _persist('reader.ttsPitch', pitch.clamp(0.5, 2.0).toStringAsFixed(1));
  }

  @override
  Future<void> setAutoPage(bool enabled) async {
    _manager.setAutoPage(enabled);
    await _persist('reader.ttsAutoPage', enabled ? 'true' : 'false');
  }

  /// 写设置失败不该打断朗读：本地值已对本次会话生效。
  Future<void> _persist(String key, String value) async {
    try {
      await SettingsStore.instance.setValue(key, value);
    } catch (_) {}
  }
}
