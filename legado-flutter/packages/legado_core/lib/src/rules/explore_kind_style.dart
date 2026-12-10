/// 发现分类的布局样式。
///
/// 语义对齐 Kotlin `data/entities/rule/FlexChildStyle.kt` + `ExploreAdapter.upKindList`：
/// `exploreUrl` 数组项可以带 `style`，最终被当成 Android `FlexboxLayout` 的子项布局参数。
/// 书源作者用它做**分组分割**（`layout_flexBasisPercent: 1` 占满整行当小标题）、
/// 多列排布（`0.5` / `0.3333`）、强制换行（`layout_wrapBefore`）与撑满剩余空间
/// （`layout_flexGrow`）。
///
/// 规则层不渲染，只做「把书源里可能写成字符串的数值宽松解析成规范值」，
/// 由 App 侧按这些数值排版。
class ExploreKindStyle {
  const ExploreKindStyle({
    this.flexGrow = 0,
    this.flexShrink = 1,
    this.alignSelf = 'auto',
    this.flexBasisPercent = -1,
    this.wrapBefore = false,
  });

  /// 从书源 JSON 的 `style` 字段解析。缺字段、类型不对都回落到 Kotlin 默认值。
  factory ExploreKindStyle.fromJson(Object? json) {
    if (json is! Map) return const ExploreKindStyle();
    final map = Map<String, Object?>.from(json);
    return ExploreKindStyle(
      flexGrow: _asDouble(map['layout_flexGrow'], 0),
      flexShrink: _asDouble(map['layout_flexShrink'], 1),
      alignSelf: _asAlignSelf(map['layout_alignSelf']),
      flexBasisPercent: _asDouble(map['layout_flexBasisPercent'], -1),
      wrapBefore: _asBool(map['layout_wrapBefore'], false),
    );
  }

  /// 默认样式：`flexGrow=0, flexShrink=1, alignSelf=auto, flexBasisPercent=-1, wrapBefore=false`。
  static const none = ExploreKindStyle();

  /// 行内剩余空间的分配权重（0 = 不伸）。
  final double flexGrow;

  /// 空间不足时的收缩权重（Kotlin 默认 1）。
  final double flexShrink;

  /// 行内纵向对齐：`auto` / `flex_start` / `flex_end` / `center` / `baseline` / `stretch`。
  final String alignSelf;

  /// 宽度占父容器的百分比；-1 表示不指定（按内容宽度）。
  ///
  /// 书源里写 `1` 就是「占满整行」，这是最常见的分组写法。
  final double flexBasisPercent;

  /// 该项是否强制另起一行（不必写宽度也能分组）。
  final bool wrapBefore;

  /// 是否显式指定了百分比宽度。
  bool get hasPercentBasis => flexBasisPercent >= 0;

  /// 是否占满整行（`layout_flexBasisPercent >= 1`）。
  bool get isFullWidth => flexBasisPercent >= 1;

  Map<String, Object?> toJson() => <String, Object?>{
        'layout_flexGrow': flexGrow,
        'layout_flexShrink': flexShrink,
        'layout_alignSelf': alignSelf,
        'layout_flexBasisPercent': flexBasisPercent,
        'layout_wrapBefore': wrapBefore,
      };
}

double _asDouble(Object? value, double fallback) {
  if (value is num) return value.toDouble();
  if (value is String) {
    final parsed = double.tryParse(value.trim());
    if (parsed != null) return parsed;
  }
  return fallback;
}

bool _asBool(Object? value, bool fallback) {
  if (value is bool) return value;
  if (value is num) return value != 0;
  if (value is String) {
    final text = value.trim().toLowerCase();
    if (text == 'true' || text == '1') return true;
    if (text == 'false' || text == '0' || text.isEmpty) return false;
  }
  return fallback;
}

/// `layout_alignSelf` 只认 FlexboxLayout 的五个枚举 + auto，其余按 auto 处理
/// （与 Kotlin `FlexChildStyle.alignSelf()` 的 `else -> -1` 一致）。
String _asAlignSelf(Object? value) {
  const allowed = <String>{
    'auto',
    'flex_start',
    'flex_end',
    'center',
    'baseline',
    'stretch',
  };
  if (value is String && allowed.contains(value.trim())) return value.trim();
  return 'auto';
}
