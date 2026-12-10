import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:legado/features/explore/widgets/explore_kind_flex.dart';

/// 发现分类的 flex 排版：书源用 `style` 画的「分割线」必须真的画出来。
///
/// 宽度 300、间距 6，子项高度都是 20，断言坐标能覆盖全部四种语法：
/// 整行（basisPercent=1）/ 半行并排（0.5）/ 强制换行（wrapBefore）/ 撑满剩余（grow）。
void main() {
  const width = 300.0;

  Widget box(String key, double w, [double h = 20]) =>
      SizedBox(key: ValueKey(key), width: w, height: h);

  Future<void> pumpFlex(
    WidgetTester tester,
    List<ExploreKindFlexItem> children,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width,
              child: ExploreKindFlex(
                spacing: 6,
                runSpacing: 6,
                children: children,
              ),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('整行分组 + 百分比并排 + 强制换行 + grow 撑满', (tester) async {
    await pumpFlex(tester, [
      // 分组标题：url 为空 + layout_flexBasisPercent 1 → 独占一行
      ExploreKindFlexItem(
        layout: const ExploreKindLayout(basisPercent: 1, grow: 1),
        child: box('group', 10),
      ),
      // 40% + 40% + 间距仍在同一行（书源写 0.5 时两个刚好占满，加间距会换行，
      // 与原版 FlexboxLayout 的算法一致）。
      ExploreKindFlexItem(
        layout: const ExploreKindLayout(basisPercent: 0.4),
        child: box('half1', 10),
      ),
      ExploreKindFlexItem(
        layout: const ExploreKindLayout(basisPercent: 0.4),
        child: box('half2', 10),
      ),
      ExploreKindFlexItem(
        layout: const ExploreKindLayout(wrapBefore: true),
        child: box('wrap', 50),
      ),
      ExploreKindFlexItem(
        layout: const ExploreKindLayout(grow: 1),
        child: box('fill', 10),
      ),
    ]);

    // 行 1：分组占满整行，忽略 grow（没有剩余空间可分）。
    expect(tester.getTopLeft(find.byKey(const ValueKey('group'))), Offset.zero);
    expect(tester.getSize(find.byKey(const ValueKey('group'))).width, width);

    // 行 2：两个 40% 并排，中间留 6 的间距。
    final half1 = tester.getTopLeft(find.byKey(const ValueKey('half1')));
    final half2 = tester.getTopLeft(find.byKey(const ValueKey('half2')));
    expect(half1, const Offset(0, 26));
    expect(half2, const Offset(126, 26));
    expect(tester.getSize(find.byKey(const ValueKey('half1'))).width, 120);

    // 行 3：wrapBefore 强制新起一行。
    final wrap = tester.getTopLeft(find.byKey(const ValueKey('wrap')));
    expect(wrap, const Offset(0, 52));

    // 同一行里 grow 吃掉剩余空间：300 - 50 - 6 = 244。
    final fill = tester.getTopLeft(find.byKey(const ValueKey('fill')));
    final fillSize = tester.getSize(find.byKey(const ValueKey('fill')));
    expect(fill, const Offset(56, 52));
    expect(fillSize.width, closeTo(244, 0.5));
  });

  testWidgets('默认样式按内容宽度排，放不下就换行', (tester) async {
    const huge = 160.0;
    await pumpFlex(tester, [
      ExploreKindFlexItem(
        layout: const ExploreKindLayout(),
        child: box('a', huge),
      ),
      ExploreKindFlexItem(
        layout: const ExploreKindLayout(),
        child: box('b', huge),
      ),
    ]);

    final a = tester.getTopLeft(find.byKey(const ValueKey('a')));
    final b = tester.getTopLeft(find.byKey(const ValueKey('b')));
    expect(a, Offset.zero);
    // 160 + 6 + 160 > 300 → 第二项换行。
    expect(b, const Offset(0, 26));
    expect(tester.getSize(find.byKey(const ValueKey('b'))).width, huge);
  });

  testWidgets('alignSelf 控制行内纵向对齐', (tester) async {
    await pumpFlex(tester, [
      ExploreKindFlexItem(
        layout: const ExploreKindLayout(),
        child: box('tall', 80, 40),
      ),
      ExploreKindFlexItem(
        layout: const ExploreKindLayout(alignSelf: ExploreKindAlign.end),
        child: box('end', 40),
      ),
      ExploreKindFlexItem(
        layout: const ExploreKindLayout(alignSelf: ExploreKindAlign.center),
        child: box('center', 40),
      ),
      ExploreKindFlexItem(
        layout: const ExploreKindLayout(alignSelf: ExploreKindAlign.stretch),
        child: box('stretch', 40),
      ),
    ]);

    final tall = tester.getTopLeft(find.byKey(const ValueKey('tall')));
    expect(tall, Offset.zero);
    // 行高 40：end 贴底、center 居中、stretch 拉满行高。
    expect(tester.getTopLeft(find.byKey(const ValueKey('end'))).dy, 20);
    expect(tester.getTopLeft(find.byKey(const ValueKey('center'))).dy, 10);
    final stretch = find.byKey(const ValueKey('stretch'));
    expect(tester.getSize(stretch).height, 40);
  });

  testWidgets('真实胶囊（Material + Text）按文字宽度排，长文字不会撑破整行', (tester) async {
    Widget chip(String text) => Material(
      key: ValueKey(text),
      color: const Color(0xFF888888),
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        child: Text(
          text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 14),
        ),
      ),
    );

    await pumpFlex(tester, [
      ExploreKindFlexItem(layout: const ExploreKindLayout(), child: chip('热门')),
      ExploreKindFlexItem(layout: const ExploreKindLayout(), child: chip('玄幻')),
      // 超长标题（原版 maxLines=1 省略号）：基础宽度被夹到整行，
      // 不会把行撑破，也不会把后一项挤成 0 宽。
      ExploreKindFlexItem(
        layout: const ExploreKindLayout(),
        child: chip('这是一个非常非常长的分类名称用来看省略号'),
      ),
    ]);

    final first = tester.getSize(find.byKey(const ValueKey('热门')));
    final second = tester.getTopLeft(find.byKey(const ValueKey('玄幻')));
    expect(first.width, greaterThan(0));
    expect(first.width, lessThan(width));
    expect(second.dx, closeTo(first.width + 6, 0.5));
    expect(second.dy, 0);

    final long = tester.getSize(
      find.byKey(const ValueKey('这是一个非常非常长的分类名称用来看省略号')),
    );
    expect(long.width, lessThanOrEqualTo(width + 0.5));
  });

  test('书源 style 的解析：数值可写成字符串，非法值回落默认', () {
    final style = ExploreKindLayout.fromJson(const {
      'layout_flexBasisPercent': '1',
      'layout_flexGrow': '2',
      'layout_wrapBefore': true,
      'layout_alignSelf': 'flex_end',
    });
    expect(style.basisPercent, 1);
    expect(style.grow, 2);
    expect(style.shrink, 1);
    expect(style.wrapBefore, isTrue);
    expect(style.alignSelf, ExploreKindAlign.end);

    final empty = ExploreKindLayout.fromJson(null);
    expect(empty.basisPercent, -1);
    expect(empty.hasPercentBasis, isFalse);
    expect(empty.alignSelf, ExploreKindAlign.auto);

    final bad = ExploreKindLayout.fromJson(const {
      'layout_flexBasisPercent': 'x',
      'layout_alignSelf': 'space-between',
    });
    expect(bad.basisPercent, -1);
    expect(bad.alignSelf, ExploreKindAlign.auto);
  });
}
