import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado/core/input/arrow_keys.dart';
import 'package:legado/features/reader/reader_style.dart';

/// 键鼠交互的两个纯计算部分：上下键的滚动步长、方向键在单页阅读器里的语义。
void main() {
  group('keyScrollStep', () {
    const style = ReaderStyle();

    test('默认字号下是三行正文', () {
      expect(style.keyScrollStep(0), style.fontSize * style.lineHeight * 3);
    });

    test('矮视口下不低于 1/6 屏，高视口下不超过 1/2 屏', () {
      final threeLines = style.fontSize * style.lineHeight * 3;
      // 视口 200：1/6=33.3 上限 100 → 三行 108 被压到 100。
      expect(style.keyScrollStep(200), 100);
      // 视口 2000：下限 333 上限 1000 → 三行 108 被抬到 333。
      expect(style.keyScrollStep(2000), closeTo(333.3, 0.1));
      // 常规视口（600 高）：区间 [100, 300]，三行 108 落在里面，保持原值。
      expect(style.keyScrollStep(600), threeLines);
    });
  });

  group('arrowPageStep', () {
    test('左/上/PageUp 是上一页', () {
      expect(arrowPageStep(LogicalKeyboardKey.arrowLeft), -1);
      expect(arrowPageStep(LogicalKeyboardKey.arrowUp), -1);
      expect(arrowPageStep(LogicalKeyboardKey.pageUp), -1);
    });

    test('右/下/PageDown/空格 是下一页', () {
      expect(arrowPageStep(LogicalKeyboardKey.arrowRight), 1);
      expect(arrowPageStep(LogicalKeyboardKey.arrowDown), 1);
      expect(arrowPageStep(LogicalKeyboardKey.pageDown), 1);
      expect(arrowPageStep(LogicalKeyboardKey.space), 1);
    });

    test('其它键不参与翻页', () {
      expect(arrowPageStep(LogicalKeyboardKey.keyA), 0);
      expect(arrowPageStep(LogicalKeyboardKey.escape), 0);
    });
  });
}
