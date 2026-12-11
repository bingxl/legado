import 'package:flutter_test/flutter_test.dart';
import 'package:legado/core/widgets/scrambled_reader_image.dart';

/// 站点分带几何是「q = H ~/ b、g = H % b，余数归第一条带（目标最上方）」。
/// 这些用例锁定两件事：
/// 1. 原图坐标下的几何与站点一致；
/// 2. 降采样后按原图等比映射，而不是拿缩放高度重新整除（后者是错位条带的根因）。
void main() {
  test('无降采样时与站点几何一致：余数归第一条带', () {
    final slices = bandSlices(height: 540, bands: 8);
    expect(slices, hasLength(8));

    // q = 67, g = 4：第一条带（目标最上方）高 71，其余各 67。
    expect(slices.first.dstTop, 0);
    expect(slices.first.dstBottom, 71);
    // 源侧从最底部往上取：第一条带的源区间是 [469, 540)。
    expect(slices.first.srcTop, 469);
    expect(slices.first.srcBottom, 540);

    for (var i = 1; i < slices.length; i++) {
      expect(
        slices[i].dstTop,
        slices[i - 1].dstBottom,
        reason: '目标区间必须首尾相接，不能留缝或重叠',
      );
      expect(slices[i].dstHeight, 67);
      expect(slices[i].srcBottom, slices[i - 1].srcTop, reason: '源侧从下往上连续取带');
    }
    expect(slices.last.dstBottom, 540);
    expect(slices.first.srcTop, slices[1].srcBottom);
  });

  test('降采样后边界按原图等比映射，而不是按缩放高度重新整除', () {
    const intrinsic = 540;
    const target = 405; // 0.75 倍
    final slices = bandSlices(
      height: target,
      bands: 8,
      intrinsicHeight: intrinsic,
    );
    int edge(int y) => (y * target / intrinsic).round();

    expect(slices, hasLength(8));
    for (var i = 0; i < slices.length; i++) {
      expect(
        slices[i].dstTop,
        edge(i * 67 + (i > 0 ? 4 : 0)),
        reason: '第 $i 条带的目标边界必须由原图边界换算',
      );
    }
    expect(slices.last.dstBottom, target);

    // 错误做法（405 ~/ 8 = 50、g = 5）算出的第二条带起点是 55，与正确值 53 差 2px。
    expect(slices[1].dstTop, 53);
    expect(slices[1].dstTop, isNot(55));
  });

  test('任意缩放比下目标区间完整覆盖且不重叠', () {
    for (final bands in [2, 4, 6, 8, 10, 12, 14, 16, 18, 20]) {
      for (final intrinsic in [540, 800, 1200, 1600, 2401]) {
        for (final target in [
          intrinsic,
          intrinsic ~/ 2,
          intrinsic * 2 ~/ 3,
          401,
        ]) {
          final slices = bandSlices(
            height: target,
            bands: bands,
            intrinsicHeight: intrinsic,
          );
          if (slices.isEmpty) continue;
          var expectedTop = 0;
          for (final s in slices) {
            expect(
              s.dstTop,
              expectedTop,
              reason: 'H=$intrinsic H\'=$target b=$bands',
            );
            expect(s.dstHeight, greaterThan(0));
            expect(s.srcHeight, greaterThan(0));
            expectedTop = s.dstBottom;
          }
          expect(
            expectedTop,
            target,
            reason: 'H=$intrinsic H\'=$target b=$bands 必须铺满整幅图',
          );
        }
      }
    }
  });

  test('带数非法或图比带数还矮时返回空', () {
    expect(bandSlices(height: 100, bands: 1), isEmpty);
    expect(bandSlices(height: 3, bands: 8), isEmpty);
    expect(bandSlices(height: 0, bands: 8), isEmpty);
  });
}
