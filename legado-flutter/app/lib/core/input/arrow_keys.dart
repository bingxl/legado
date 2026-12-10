import 'package:flutter/services.dart';

/// 方向键在「一次翻一页」的阅读器里的语义。
///
/// 文字阅读器是分开处理的（上下滚动、左右翻页），但 PDF / 本地漫画这类
/// 一屏一页的阅读器没有可滚动内容，四个方向键统一当翻页：
/// 左/上 = 上一页，右/下 = 下一页。PageUp/PageDown 与空格也一并认，
/// 和桌面阅读器的习惯一致。
///
/// 返回 -1 / 1，不是方向键则返回 0。
int arrowPageStep(LogicalKeyboardKey key) {
  if (key == LogicalKeyboardKey.arrowLeft ||
      key == LogicalKeyboardKey.arrowUp ||
      key == LogicalKeyboardKey.pageUp) {
    return -1;
  }
  if (key == LogicalKeyboardKey.arrowRight ||
      key == LogicalKeyboardKey.arrowDown ||
      key == LogicalKeyboardKey.pageDown ||
      key == LogicalKeyboardKey.space) {
    return 1;
  }
  return 0;
}
