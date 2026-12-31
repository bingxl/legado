/// 源类型：统一管理面（分组 / 批量 / 排序 / 订阅 / 登录 / 调试）按 kind 分派。
///
/// * [book]：`book_sources`，包含文本 / 音频 / 漫画（`bookSourceType` 2）书源，
///   RPC 主键是整数 rowid；
/// * [video]：`video_sources`，主键是 `videoSourceUrl` 字符串。
///
/// 运行面不合并：书源走 `SourceFetchService`，视频源走 `VideoFetchService`；
/// 这里只用于管理面与登录 / 调试入口的统一寻址。
enum SourceKind {
  book('book'),
  video('video');

  const SourceKind(this.wire);

  /// 契约里的字符串值（`SourceAdmin.*` 的 `kind` 参数）。
  final String wire;

  /// 解析契约值；空串按书源处理（兼容旧调用）。非法值抛 [ArgumentError]，
  /// 由 RPC 层转成 `INVALID_ARGUMENT`。
  static SourceKind parse(String raw) {
    switch (raw.trim().toLowerCase()) {
      case '':
      case 'book':
      case 'booksource':
        return book;
      case 'video':
      case 'videosource':
        return video;
      default:
        throw ArgumentError.value(raw, 'kind', '未知源类型（应为 book / video）');
    }
  }
}
