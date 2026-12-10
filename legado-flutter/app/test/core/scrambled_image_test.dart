import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:legado/core/widgets/scrambled_reader_image.dart';

/// 分带倒序图的还原变换。
///
/// 站点把一张图切成 `bands` 条横向带后倒序下发，前端 canvas 逐带重绘。
/// 这里用「每条带一个纯色」的合成图验证：还原后带的先后顺序必须回到
/// 正序，且行数不变（不能丢行、不能重复行）。
void main() {
  /// 生成一张每行同色、行与行颜色不同的合成图。
  Future<ui.Image> stripes(List<int> rowColors, int width) async {
    final height = rowColors.length;
    final pixels = Uint8List(width * height * 4);
    for (var y = 0; y < height; y++) {
      final color = rowColors[y];
      for (var x = 0; x < width; x++) {
        final offset = (y * width + x) * 4;
        pixels[offset] = (color >> 16) & 0xFF;
        pixels[offset + 1] = (color >> 8) & 0xFF;
        pixels[offset + 2] = color & 0xFF;
        pixels[offset + 3] = 0xFF;
      }
    }
    final completer = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      pixels,
      width,
      height,
      ui.PixelFormat.rgba8888,
      completer.complete,
    );
    return completer.future;
  }

  /// 读出每一行第一列的颜色值。
  Future<List<int>> rowColors(ui.Image image) async {
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    expect(data, isNotNull);
    final bytes = data!.buffer.asUint8List();
    final width = image.width;
    final out = <int>[];
    for (var y = 0; y < image.height; y++) {
      final offset = (y * width) * 4;
      out.add((bytes[offset] << 16) | (bytes[offset + 1] << 8) | bytes[offset + 2]);
    }
    return out;
  }

  test('带数整除高度时按倒序还原', () async {
    // 原图正序：A(0..3) B(4..7) C(8..11)；下发时倒序成 C B A。
    const a = 0xFF0000;
    const b = 0x00FF00;
    const c = 0x0000FF;
    final scrambled = await stripes(
      <int>[c, c, c, c, b, b, b, b, a, a, a, a],
      4,
    );
    final fixed = await unscrambleBands(scrambled, 3);
    final rows = await rowColors(fixed);

    expect(rows.length, 12);
    expect(rows.sublist(0, 4), everyElement(a));
    expect(rows.sublist(4, 8), everyElement(b));
    expect(rows.sublist(8, 12), everyElement(c));

    scrambled.dispose();
    fixed.dispose();
  });

  test('有余数时余数归到最底那条带，行数不变', () async {
    // 高度 10、带数 3 → g = 1、bh = 3：源图三条带高度 3/3/4。
    final source = await stripes(
      List<int>.generate(10, (i) => 0x010203 + i * 0x010101),
      2,
    );
    final fixed = await unscrambleBands(source, 3);
    final rows = await rowColors(fixed);

    expect(rows.length, 10);
    // 还原是「整体倒序」，且余数 g=1 归到最底那条带：第 0 行取自源图第 6 行
    // （源图最底那条带 [6,10) 高 4，被画到目标 [0,4)）。
    final original = await rowColors(source);
    expect(rows.first, original[6]);
    // 全部行都被用上，没有重复或缺失。
    expect(rows.toSet().length, original.toSet().length);

    source.dispose();
    fixed.dispose();
  });

  test('带数不足 2 时原样返回', () async {
    final source = await stripes(<int>[0x112233, 0x445566], 2);
    final fixed = await unscrambleBands(source, 1);
    expect(identical(fixed, source), isTrue);
    source.dispose();
  });
}
