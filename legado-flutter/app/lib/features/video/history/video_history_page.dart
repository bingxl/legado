import 'package:flutter/material.dart';

import '../../../core/bridge/legado_client.dart';
import '../../../core/router/routes.dart';
import '../../../core/widgets/app_toast.dart';
import '../../../core/widgets/book_cover.dart';
import '../player/video_player_page.dart';
import '../video_api.dart';

/// 视频观看历史页：续播、单条删除、清空。
class VideoHistoryPage extends StatefulWidget {
  const VideoHistoryPage({super.key});

  @override
  State<VideoHistoryPage> createState() => _VideoHistoryPageState();
}

class _VideoHistoryPageState extends State<VideoHistoryPage> {
  List<Map<String, dynamic>> _items = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final items = await VideoApi.history(0);
      if (!mounted) return;
      setState(() {
        _items = items;
        _loading = false;
      });
    } on LegadoError catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '${e.code}: ${e.message}';
        _loading = false;
      });
    }
  }

  Future<void> _resume(Map<String, dynamic> item) async {
    final sourceUrl = '${item['sourceUrl'] ?? ''}';
    final workUrl = '${item['workId'] ?? ''}';
    final epId = '${item['epId'] ?? ''}';
    if (sourceUrl.isEmpty || workUrl.isEmpty) return;
    try {
      final detail = await VideoApi.detail(sourceUrl, workUrl);
      final episodes = VideoApi.episodeMaps(detail['episodes']);
      var targetEp = epId;
      if (targetEp.isEmpty && episodes.isNotEmpty) {
        targetEp = '${episodes.first['epId'] ?? ''}';
      }
      if (targetEp.isEmpty) {
        if (mounted) showAppToast(context, '未找到可播放的选集', mounted: mounted);
        return;
      }
      if (!mounted) return;
      Navigator.of(context).pushNamed(
        RouteNames.videoPlayer,
        arguments: videoPlaybackArguments(
          sourceUrl: sourceUrl,
          workUrl: workUrl,
          epId: targetEp,
          title: '${item['title'] ?? detail['name'] ?? ''}',
          cover: '${item['cover'] ?? detail['cover'] ?? ''}',
          episodes: episodes,
          startAtSec: (item['positionSec'] as num?)?.toDouble() ?? 0,
        ),
      );
    } on LegadoError catch (e) {
      if (mounted) {
        showAppToast(context, '续播失败：${e.message}', mounted: mounted);
      }
    }
  }

  Future<void> _delete(Map<String, dynamic> item) async {
    try {
      await VideoApi.deleteHistory(
        '${item['sourceUrl'] ?? ''}',
        '${item['workId'] ?? ''}',
      );
      if (mounted) _load();
    } catch (e) {
      if (mounted) showAppToast(context, '删除失败：$e', mounted: mounted);
    }
  }

  Future<void> _clearAll() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空视频观看历史'),
        content: const Text('此操作不可撤销，是否继续？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await VideoApi.clearHistory();
      if (mounted) _load();
    } catch (e) {
      if (mounted) showAppToast(context, '清空失败：$e', mounted: mounted);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('观看历史'),
        actions: [
          if (_items.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.delete_sweep_outlined),
              tooltip: '清空历史',
              onPressed: _clearAll,
            ),
        ],
      ),
      body: _loading && _items.isEmpty
          ? const Center(child: CircularProgressIndicator())
          : _items.isEmpty
              ? RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    children: [
                      Padding(
                        padding: const EdgeInsets.all(40),
                        child: Center(child: Text(_error ?? '暂无观看历史')),
                      ),
                    ],
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView.separated(
                    itemCount: _items.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final item = _items[index];
                      final title = '${item['title'] ?? ''}';
                      final cover = '${item['cover'] ?? ''}';
                      final epTitle = '${item['epTitle'] ?? ''}';
                      final pos = (item['positionSec'] as num?)?.toInt() ?? 0;
                      final dur = (item['durationSec'] as num?)?.toInt() ?? 0;
                      return Dismissible(
                        key: ValueKey('${item['sourceUrl']}|${item['workId']}|$index'),
                        direction: DismissDirection.endToStart,
                        background: Container(
                          color: Theme.of(context).colorScheme.errorContainer,
                          alignment: Alignment.centerRight,
                          padding: const EdgeInsets.only(right: 20),
                          child: Icon(Icons.delete,
                              color: Theme.of(context).colorScheme.onErrorContainer),
                        ),
                        onDismissed: (_) => _delete(item),
                        child: ListTile(
                          leading: BookCover(
                            name: title,
                            url: cover.isEmpty ? null : cover,
                            width: 48,
                            height: 68,
                            radius: 4,
                            fontSize: 14,
                          ),
                          title: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            [epTitle, _progressText(pos, dur)]
                                .where((s) => s.isNotEmpty)
                                .join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onTap: () => _resume(item),
                        ),
                      );
                    },
                  ),
                ),
    );
  }

  String _progressText(int pos, int dur) {
    if (dur <= 0) return '';
    final percent = (pos * 100 ~/ dur).clamp(0, 100);
    return '已看 $percent%';
  }
}
