import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/router/routes.dart';
import '../read_aloud_manager.dart';

/// 朗读会话的常驻控制条。
///
/// 朗读的生命周期与阅读页解耦之后，用户退出阅读页仍会继续播放——
/// Android 靠通知栏控制，桌面端没有通知栏，没有这条带子就只能杀进程。
/// 它同时承担「回到正在朗读的位置」：点一下重新进入阅读页并接管原控制器，
/// 章节与页码都是连续的。
///
/// 只在会话存在时显示（暂停也算，方便继续），会话结束自动消失。
class TtsMiniBar extends StatelessWidget {
  const TtsMiniBar({super.key});

  @override
  Widget build(BuildContext context) {
    final manager = ReadAloudManager.instance;
    return ListenableBuilder(
      listenable: manager.player,
      builder: (context, _) {
        final player = manager.player;
        final controller = manager.sessionController;
        if (!player.hasSession || controller == null) {
          return const SizedBox.shrink();
        }
        final scheme = Theme.of(context).colorScheme;
        final title = player.notificationTitle;
        final line = player.currentText;
        return Material(
          color: scheme.surfaceContainerHighest,
          child: InkWell(
            // 点空白处回到阅读页；右侧按钮各自处理，不会冒泡到这里。
            onTap: () => _reopen(context, manager),
            child: SafeArea(
              top: false,
              bottom: false,
              child: SizedBox(
                height: 56,
                child: Row(
                  children: [
                    const SizedBox(width: 12),
                    Icon(
                      player.playing
                          ? (player.speaking
                                ? Icons.graphic_eq
                                : Icons.hourglass_top)
                          : Icons.pause_circle_outline,
                      size: 20,
                      color: scheme.primary,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Text(
                            line.isEmpty
                                ? (player.playing ? '正在朗读' : '朗读已暂停')
                                : line,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              color: scheme.outline,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: player.playing ? '暂停' : '继续',
                      visualDensity: VisualDensity.compact,
                      onPressed: () => unawaited(
                        player.playing ? player.pause() : player.play(),
                      ),
                      icon: Icon(
                        player.playing ? Icons.pause : Icons.play_arrow,
                      ),
                    ),
                    IconButton(
                      tooltip: '停止朗读',
                      visualDensity: VisualDensity.compact,
                      onPressed: () => unawaited(manager.stop()),
                      icon: const Icon(Icons.close),
                    ),
                    const SizedBox(width: 4),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  void _reopen(BuildContext context, ReadAloudManager manager) {
    final controller = manager.sessionController;
    if (controller == null) return;
    Navigator.of(context).pushNamed(
      RouteNames.reader,
      arguments: {
        'bookId': controller.bookId,
        'bookName': controller.bookTitle,
        // 带上当前章节：即便控制器交接因某种原因失败，也会落到正在读的那一章，
        // 而不是回到上次落盘的旧进度。
        'chapterIndex': controller.chapterIndex,
      },
    );
  }
}
