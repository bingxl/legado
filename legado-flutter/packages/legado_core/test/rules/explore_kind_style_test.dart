import 'package:legado_core/src/rules/explore_kind_style.dart';
import 'package:test/test.dart';

/// 发现分类的 Flexbox 样式解析：字段名与默认值必须和 Kotlin
/// `FlexChildStyle` 一致，否则书源里写的 `layout_flexBasisPercent: 1`
/// 在 Flutter 端会退化成默认值，分组线就画不出来。
void main() {
  test('缺省值对齐 Kotlin FlexChildStyle', () {
    const style = ExploreKindStyle.none;
    expect(style.flexGrow, 0);
    expect(style.flexShrink, 1);
    expect(style.alignSelf, 'auto');
    expect(style.flexBasisPercent, -1);
    expect(style.wrapBefore, isFalse);
    expect(style.hasPercentBasis, isFalse);
    expect(style.isFullWidth, isFalse);
  });

  test('解析用户示例：整行分组标题', () {
    final style = ExploreKindStyle.fromJson(const <String, Object?>{
      'layout_flexBasisPercent': 1,
      'layout_flexGrow': 1,
    });
    expect(style.flexBasisPercent, 1);
    expect(style.flexGrow, 1);
    expect(style.isFullWidth, isTrue);
    expect(style.hasPercentBasis, isTrue);
    // 没写的字段仍取默认值。
    expect(style.flexShrink, 1);
    expect(style.alignSelf, 'auto');
    expect(style.wrapBefore, isFalse);
  });

  test('数值写成字符串或布尔也认（书源里很常见）', () {
    final style = ExploreKindStyle.fromJson(const <String, Object?>{
      'layout_flexBasisPercent': '0.5',
      'layout_flexGrow': '2',
      'layout_flexShrink': 0,
      'layout_wrapBefore': 'true',
      'layout_alignSelf': 'center',
    });
    expect(style.flexBasisPercent, 0.5);
    expect(style.flexGrow, 2);
    expect(style.flexShrink, 0);
    expect(style.wrapBefore, isTrue);
    expect(style.alignSelf, 'center');
  });

  test('非法值回落默认，不污染排版', () {
    final style = ExploreKindStyle.fromJson(const <String, Object?>{
      'layout_flexBasisPercent': 'abc',
      'layout_alignSelf': 'space-between',
      'layout_wrapBefore': 'maybe',
    });
    expect(style.flexBasisPercent, -1);
    expect(style.alignSelf, 'auto');
    // 'maybe' 不是布尔字面量，按默认 false。
    expect(style.wrapBefore, isFalse);

    expect(ExploreKindStyle.fromJson(null).flexGrow, 0);
    expect(ExploreKindStyle.fromJson('oops').flexShrink, 1);
  });

  test('序列化字段名与书源 JSON 一致（回写书源不丢格式）', () {
    const style = ExploreKindStyle(
      flexGrow: 1,
      flexShrink: 0,
      alignSelf: 'flex_end',
      flexBasisPercent: 0.5,
      wrapBefore: true,
    );
    expect(style.toJson(), {
      'layout_flexGrow': 1.0,
      'layout_flexShrink': 0.0,
      'layout_alignSelf': 'flex_end',
      'layout_flexBasisPercent': 0.5,
      'layout_wrapBefore': true,
    });
  });
}
