import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// 发现分类的 flex 排版（对齐原版 `FlexboxLayout` 的子项参数）。
///
/// 原版发现页把 `exploreUrl` 的每一项交给 Android FlexboxLayout 排：
///   * `layout_flexBasisPercent: 1` → 占满整行（书源作者用 `"url": ""` +
///     这个样式画分组小标题，把分类切成几段）；
///   * `0.5` / `0.3333` → 固定百分比的列宽；
///   * `layout_wrapBefore: true` → 强制另起一行；
///   * `layout_flexGrow` → 吃掉行内剩余空间（同组最后一项常见）；
///   * `layout_flexShrink` / `layout_alignSelf` → 挤压与纵向对齐。
///
/// Flutter 的 `Wrap` 只能等宽/按内容排，做不了百分比与 grow，所以这里实现
/// 一个最小可用的 wrap-flex：[ExploreKindFlex] 负责容器，
/// [ExploreKindFlexItem] 用 `ParentDataWidget` 把样式挂到子项上。
class ExploreKindFlex extends MultiChildRenderObjectWidget {
  const ExploreKindFlex({
    super.key,
    super.children,
    this.spacing = 6,
    this.runSpacing = 6,
  });

  /// 同一行内相邻项的间隔（原版两侧各 3dp margin，合计 6dp）。
  final double spacing;

  /// 行与行之间的间隔。
  final double runSpacing;

  @override
  RenderExploreKindFlex createRenderObject(BuildContext context) =>
      RenderExploreKindFlex(spacing: spacing, runSpacing: runSpacing);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderExploreKindFlex renderObject,
  ) {
    renderObject
      ..spacing = spacing
      ..runSpacing = runSpacing;
  }
}

/// 给 [ExploreKindFlex] 的直接子项挂布局参数。
class ExploreKindFlexItem extends ParentDataWidget<ExploreKindParentData> {
  const ExploreKindFlexItem({
    super.key,
    required this.layout,
    required super.child,
  });

  final ExploreKindLayout layout;

  @override
  void applyParentData(RenderObject renderObject) {
    final data = renderObject.parentData! as ExploreKindParentData;
    if (data.layout != layout) {
      data.layout = layout;
      // 行内分配依赖这些数值，改了必须重排。
      renderObject.parent?.markNeedsLayout();
    }
  }

  @override
  Type get debugTypicalAncestorWidgetClass => ExploreKindFlex;
}

class ExploreKindParentData extends ContainerBoxParentData<RenderBox> {
  ExploreKindLayout layout = const ExploreKindLayout();
}

/// 行内纵向对齐，取值与书源 `layout_alignSelf` 一一对应。
enum ExploreKindAlign { auto, start, end, center, baseline, stretch }

/// flex 计算用的规范化样式。
///
/// 字段名与核心 `ExploreKindStyle.toJson()` 一致（也就是书源 JSON 的写法），
/// 这样书源改一个数值，App 端不需要跟着改协议。
@immutable
class ExploreKindLayout {
  const ExploreKindLayout({
    this.grow = 0,
    this.shrink = 1,
    this.alignSelf = ExploreKindAlign.auto,
    this.basisPercent = -1,
    this.wrapBefore = false,
  });

  factory ExploreKindLayout.fromJson(Object? json) {
    if (json is! Map) return const ExploreKindLayout();
    return ExploreKindLayout(
      grow: _asDouble(json['layout_flexGrow'], 0),
      shrink: _asDouble(json['layout_flexShrink'], 1),
      alignSelf: _asAlignSelf(json['layout_alignSelf']),
      basisPercent: _asDouble(json['layout_flexBasisPercent'], -1),
      wrapBefore: _asBool(json['layout_wrapBefore']),
    );
  }

  final double grow;
  final double shrink;
  final ExploreKindAlign alignSelf;

  /// 宽度占父容器的比例；负值表示按内容宽度。
  final double basisPercent;

  final bool wrapBefore;

  bool get hasPercentBasis => basisPercent >= 0;

  ExploreKindLayout copyWith({ExploreKindAlign? alignSelf}) =>
      ExploreKindLayout(
        grow: grow,
        shrink: shrink,
        alignSelf: alignSelf ?? this.alignSelf,
        basisPercent: basisPercent,
        wrapBefore: wrapBefore,
      );

  @override
  bool operator ==(Object other) =>
      other is ExploreKindLayout &&
      other.grow == grow &&
      other.shrink == shrink &&
      other.alignSelf == alignSelf &&
      other.basisPercent == basisPercent &&
      other.wrapBefore == wrapBefore;

  @override
  int get hashCode =>
      Object.hash(grow, shrink, alignSelf, basisPercent, wrapBefore);
}

double _asDouble(Object? value, double fallback) {
  if (value is num) return value.toDouble();
  if (value is String) {
    final parsed = double.tryParse(value.trim());
    if (parsed != null) return parsed;
  }
  return fallback;
}

bool _asBool(Object? value) {
  if (value is bool) return value;
  if (value is num) return value != 0;
  if (value is String) {
    final text = value.trim().toLowerCase();
    return text == 'true' || text == '1';
  }
  return false;
}

ExploreKindAlign _asAlignSelf(Object? value) {
  switch (value) {
    case 'flex_start':
      return ExploreKindAlign.start;
    case 'flex_end':
      return ExploreKindAlign.end;
    case 'center':
      return ExploreKindAlign.center;
    case 'baseline':
      return ExploreKindAlign.baseline;
    case 'stretch':
      return ExploreKindAlign.stretch;
  }
  return ExploreKindAlign.auto;
}

/// 一行的排版结果。
class _FlexLine {
  _FlexLine(this.items);

  /// 行内子项在 children 里的下标，按书源顺序。
  final List<int> items;
  final List<double> widths = <double>[];
  double height = 0;
}

class RenderExploreKindFlex extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, ExploreKindParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, ExploreKindParentData> {
  RenderExploreKindFlex({double spacing = 6, double runSpacing = 6})
    : _spacing = spacing,
      _runSpacing = runSpacing;

  static const double _epsilon = 0.01;

  double _spacing;
  double get spacing => _spacing;
  set spacing(double value) {
    if (_spacing == value) return;
    _spacing = value;
    markNeedsLayout();
  }

  double _runSpacing;
  double get runSpacing => _runSpacing;
  set runSpacing(double value) {
    if (_runSpacing == value) return;
    _runSpacing = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! ExploreKindParentData) {
      child.parentData = ExploreKindParentData();
    }
  }

  ExploreKindParentData _dataOf(RenderBox child) =>
      child.parentData! as ExploreKindParentData;

  List<RenderBox> _children() {
    final out = <RenderBox>[];
    var child = firstChild;
    while (child != null) {
      out.add(child);
      child = childAfter(child);
    }
    return out;
  }

  @override
  void performLayout() {
    final maxWidth = constraints.maxWidth;
    final finite = maxWidth.isFinite;
    final children = _children();
    if (children.isEmpty) {
      size = constraints.constrain(Size.zero);
      return;
    }

    // 1. 基础宽度：显式百分比优先，否则用子项内容宽度（单行不换行的自然宽度）。
    final bases = <double>[];
    for (final child in children) {
      final layout = _dataOf(child).layout;
      double basis;
      if (layout.hasPercentBasis) {
        basis = finite ? maxWidth * layout.basisPercent : 0;
      } else {
        basis = child.getMaxIntrinsicWidth(double.infinity);
        if (!basis.isFinite) basis = finite ? maxWidth : 0;
      }
      if (finite) basis = basis.clamp(0.0, maxWidth);
      if (basis < 0) basis = 0;
      bases.add(basis);
    }

    // 2. 分行：显式 wrapBefore 或放不下就换行。
    final lines = <_FlexLine>[];
    var current = <int>[];
    var used = 0.0;
    for (var i = 0; i < children.length; i++) {
      final wrapBefore = _dataOf(children[i]).layout.wrapBefore;
      final slot = bases[i] + (current.isEmpty ? 0 : _spacing);
      final overflow = finite && used + slot > maxWidth + _epsilon;
      if (current.isNotEmpty && (wrapBefore || overflow)) {
        lines.add(_FlexLine(current));
        current = <int>[];
        used = 0;
      }
      current.add(i);
      used += current.length == 1 ? bases[i] : bases[i] + _spacing;
    }
    if (current.isNotEmpty) lines.add(_FlexLine(current));

    // 3. 每行分配宽度并布局子项。
    var total = 0.0;
    for (var l = 0; l < lines.length; l++) {
      final line = lines[l];
      final gaps = _spacing * (line.items.length - 1);
      var fixed = 0.0;
      var growTotal = 0.0;
      var shrinkWeight = 0.0;
      for (final i in line.items) {
        final layout = _dataOf(children[i]).layout;
        fixed += bases[i];
        if (layout.grow > 0) growTotal += layout.grow;
        if (layout.shrink > 0) shrinkWeight += layout.shrink * bases[i];
      }
      // 宽度无界时没有「剩余空间」可分，也不需要收缩（只可能在开发失误时出现）。
      final free = finite ? maxWidth - fixed - gaps : 0.0;
      for (final i in line.items) {
        final layout = _dataOf(children[i]).layout;
        var width = bases[i];
        if (free > _epsilon && growTotal > 0) {
          width += free * (layout.grow / growTotal);
        } else if (free < -_epsilon && shrinkWeight > 0) {
          width += free * ((layout.shrink * bases[i]) / shrinkWeight);
        }
        line.widths.add(width < 0 ? 0 : width);
      }

      var height = 0.0;
      for (var k = 0; k < line.items.length; k++) {
        final child = children[line.items[k]];
        final width = line.widths[k];
        child.layout(
          BoxConstraints(
            minWidth: width,
            maxWidth: width,
            maxHeight: double.infinity,
          ),
          parentUsesSize: true,
        );
        height = math.max(height, child.size.height);
      }
      line.height = height;
      total += height;
      if (l != lines.length - 1) total += _runSpacing;
    }

    // 4. stretch 需要行高，得等整行量完再补一次布局；其余按 alignSelf 定位。
    var y = 0.0;
    for (final line in lines) {
      var x = 0.0;
      for (var k = 0; k < line.items.length; k++) {
        final child = children[line.items[k]];
        final width = line.widths[k];
        if (_dataOf(child).layout.alignSelf == ExploreKindAlign.stretch &&
            child.size.height < line.height) {
          child.layout(
            BoxConstraints(
              minWidth: width,
              maxWidth: width,
              minHeight: line.height,
              maxHeight: line.height,
            ),
            parentUsesSize: true,
          );
        }
        final data = _dataOf(child);
        final dy = switch (data.layout.alignSelf) {
          ExploreKindAlign.end => line.height - child.size.height,
          ExploreKindAlign.center => (line.height - child.size.height) / 2,
          _ => 0.0,
        };
        data.offset = Offset(x, y + (dy < 0 ? 0 : dy));
        x += width + _spacing;
      }
      y += line.height + _runSpacing;
    }

    final contentWidth = finite
        ? maxWidth
        : (lines.isEmpty ? 0.0 : _lineWidth(lines));
    size = constraints.constrain(Size(contentWidth, total));
  }

  double _lineWidth(List<_FlexLine> lines) {
    var widest = 0.0;
    for (final line in lines) {
      var w = 0.0;
      for (final width in line.widths) {
        w += width;
      }
      w += _spacing * (line.items.length - 1);
      widest = math.max(widest, w);
    }
    return widest;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    defaultPaint(context, offset);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    return defaultHitTestChildren(result, position: position);
  }
}
