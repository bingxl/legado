import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../router/navigator.dart';

/// 全应用统一的「返回」入口：ESC 键与鼠标侧键（后退键）。
///
/// 原版只有 Android 系统返回键，Flutter 桌面端没有等价物，各页面只能自己
/// 处理 ESC——漏一个页面就是「按了没反应」。这里包在 `MaterialApp` 外面
/// （`main()` 里），是整个焦点树最外层的节点：
///
/// * 按键先经过页面自己（阅读页 ESC 关菜单、正文的方向键）与 Flutter 的
///   默认处理（对话框/弹层的 ESC 关闭），它们 `handled` 之后这里收不到；
/// * 都没人处理时才冒泡到这里，等价于按一次系统返回键（`maybePop`），
///   `PopScope`（阅读页的退出确认）、对话框、底部弹层全部由 Navigator
///   统一处理，不用每个页面再写一遍。
///
/// 鼠标侧键走 [GestureBinding.pointerRouter] 的全局路由，不参与手势竞技场，
/// 因此不会和正文的点击分区、左右拖动翻页抢事件；Android 外接鼠标同样可用
/// （`MotionEvent.BUTTON_BACK` 与 [kBackMouseButton] 是同一个位）。
class AppBackHandler extends StatefulWidget {
  const AppBackHandler({super.key, required this.child});

  final Widget child;

  @override
  State<AppBackHandler> createState() => _AppBackHandlerState();
}

class _AppBackHandlerState extends State<AppBackHandler> {
  @override
  void initState() {
    super.initState();
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
  }

  @override
  void dispose() {
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
    super.dispose();
  }

  void _onPointer(PointerEvent event) {
    // 只认「按下」那一帧：移动/抬起事件的 buttons 已经变了，
    // 按住侧键不放会被每一帧重复派发。
    if (event is! PointerDownEvent) return;
    if (event.buttons & kBackMouseButton == 0) return;
    navigateBack();
  }

  @override
  Widget build(BuildContext context) {
    // 自己不抢焦点（canRequestFocus: false），只作为焦点树上的祖先节点
    // 接收子节点没处理掉的按键，不影响页面自己的 autofocus。
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onKey,
      child: widget.child,
    );
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    // 按下与长按重复都要处理（长按 ESC 不该只有第一下有效），只忽略抬起。
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    if (event.logicalKey != LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored;
    }
    return navigateBack() ? KeyEventResult.handled : KeyEventResult.ignored;
  }
}

/// 按一次「系统返回」：先让当前路由/弹层自己处理。
///
/// 返回 false 表示无处可退（已在首页），调用方决定算不算「已处理」。
bool navigateBack() {
  final navigator = appNavigatorKey.currentState;
  if (navigator == null || !navigator.canPop()) return false;
  // 结果不阻塞按键：PopScope 可能弹确认框，等它会让按键队列卡住。
  unawaited(navigator.maybePop());
  return true;
}
