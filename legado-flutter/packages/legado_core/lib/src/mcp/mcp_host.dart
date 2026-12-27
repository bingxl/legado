import '../kernel/errors.dart';

/// MCP 朗读控制桥。
///
/// 朗读引擎（flutter_tts）与阅读页控制器都在 Flutter 应用里，内核不能直接驱动。
/// 与反爬验证、后台 WebView 一样，这里由内核定义契约、宿主注册实现：
/// MCP 工具只认这个接口，CLI 下没有宿主时返回明确的 [ErrorCode.unsupported]，
/// 而不是假装成功或崩溃。
abstract interface class McpReadAloudBridge {
  /// 当前朗读状态快照：hasSession / playing / chapterIndex / segmentIndex 等。
  Future<Map<String, Object?>> status();

  /// 开始或继续朗读；无活动会话时由宿主决定从哪一本书续读。
  Future<void> start();

  Future<void> pause();

  Future<void> stop();

  Future<void> nextSentence();

  Future<void> prevSentence();

  Future<void> nextChapter();

  Future<void> prevChapter();

  /// 语速（1.0 为正常语速，范围由宿主裁剪）。
  Future<void> setSpeed(double speed);

  /// 音调（1.0 为原声）。
  Future<void> setPitch(double pitch);

  /// 读完整页是否自动翻页。
  Future<void> setAutoPage(bool enabled);
}

/// 宿主能力注册表。
///
/// 不用全局单例的 static 字段硬绑某个实现，是为了让测试可以替换/清空桥接，
/// 也让「CLI 没有朗读宿主」这件事有唯一判据。
class McpHostRegistry {
  McpHostRegistry._();

  static final McpHostRegistry instance = McpHostRegistry._();

  McpReadAloudBridge? _readAloud;

  bool get hasReadAloud => _readAloud != null;

  void registerReadAloud(McpReadAloudBridge bridge) => _readAloud = bridge;

  void clearReadAloud() => _readAloud = null;

  /// 取朗读桥；未注册时抛 [ErrorCode.unsupported]。
  McpReadAloudBridge requireReadAloud() {
    final bridge = _readAloud;
    if (bridge == null) {
      throw const LegadoException(
        ErrorCode.unsupported,
        '当前宿主未提供朗读控制能力（需要在 App 中启用 MCP 朗读桥）',
      );
    }
    return bridge;
  }
}
