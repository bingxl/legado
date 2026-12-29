import 'package:flutter/material.dart';

import '../../../core/bridge/legado_client.dart';
import '../../../core/router/routes.dart';
import '../../../core/widgets/book_cover.dart';
import '../player/video_player_page.dart';
import '../video_api.dart';

/// 视频详情页：封面 / 标签 / 简介 / 分组选集 / 历史续播。
class VideoDetailPage extends StatefulWidget {
  const VideoDetailPage({
    super.key,
    required this.sourceUrl,
    required this.workUrl,
    this.initialTitle = '',
    this.initialCover = '',
  });

  final String sourceUrl;
  final String workUrl;
  final String initialTitle;
  final String initialCover;

  static VideoDetailPage fromRouteArguments(Object? args) {
    final map = args is Map ? args : const <String, Object?>{};
    return VideoDetailPage(
      sourceUrl: '${map['sourceUrl'] ?? ''}',
      workUrl: '${map['workUrl'] ?? ''}',
      initialTitle: '${map['title'] ?? ''}',
      initialCover: '${map['cover'] ?? ''}',
    );
  }

  @override
  State<VideoDetailPage> createState() => _VideoDetailPageState();
}

class _VideoDetailPageState extends State<VideoDetailPage> {
  Map<String, dynamic>? _detail;
  Map<String, dynamic>? _history;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool refresh = false}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await Future.wait([
        VideoApi.detail(widget.sourceUrl, widget.workUrl, refresh: refresh),
        VideoApi.history(100).catchError((Object _) => <Map<String, dynamic>>[]),
      ]);
      final detail = results[0] as Map<String, dynamic>;
      final historyList = results[1] as List<Map<String, dynamic>>;
      Map<String, dynamic>? history;
      for (final item in historyList) {
        if ('${item['sourceUrl']}' == widget.sourceUrl &&
            '${item['workId']}' == widget.workUrl) {
          history = item;
          break;
        }
      }
      if (!mounted) return;
      setState(() {
        _detail = detail;
        _history = history;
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

  void _openEpisode(String epId, {double startAtSec = 0}) {
    final detail = _detail;
    if (detail == null || epId.isEmpty) return;
    final title = '${detail['name'] ?? widget.initialTitle}';
    final cover = '${detail['cover'] ?? widget.initialCover}';
    Navigator.of(context).pushNamed(
      RouteNames.videoPlayer,
      arguments: videoPlaybackArguments(
        sourceUrl: widget.sourceUrl,
        workUrl: widget.workUrl,
        epId: epId,
        title: title,
        cover: cover,
        episodes: VideoApi.episodeMaps(detail['episodes']),
        startAtSec: startAtSec,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final detail = _detail;
    final name = '${detail?['name'] ?? widget.initialTitle}';
    final cover = '${detail?['cover'] ?? widget.initialCover}';
    final episodes = VideoApi.episodeMaps(detail?['episodes']);
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final ep in episodes) {
      groups.putIfAbsent('${ep['group'] ?? '默认'}', () => []).add(ep);
    }
    return Scaffold(
      appBar: AppBar(
        title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: '刷新详情与选集',
            onPressed: () => _load(refresh: true),
          ),
        ],
      ),
      body: _loading && detail == null
          ? const Center(child: CircularProgressIndicator())
          : _error != null && detail == null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(_error!, textAlign: TextAlign.center),
                        const SizedBox(height: 12),
                        FilledButton(
                          onPressed: _load,
                          child: const Text('重试'),
                        ),
                      ],
                    ),
                  ),
                )
              : RefreshIndicator(
                  onRefresh: () => _load(refresh: true),
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 32),
                    children: [
                      _header(name, cover, detail),
                      if (_history != null) ...[
                        const SizedBox(height: 12),
                        _resumeBar(_history!),
                      ],
                      const SizedBox(height: 16),
                      Text(
                        '选集（${episodes.length}）',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      if (episodes.isEmpty)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 24),
                          child: Text('该作品没有解析到选集'),
                        ),
                      for (final entry in groups.entries) ...[
                        Padding(
                          padding: const EdgeInsets.fromLTRB(0, 12, 0, 6),
                          child: Text(
                            entry.key,
                            style: TextStyle(
                              fontSize: 13,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                          ),
                        ),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final ep in entry.value)
                              ActionChip(
                                label: Text('${ep['name'] ?? ''}'),
                                onPressed: () =>
                                    _openEpisode('${ep['epId'] ?? ''}'),
                              ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
    );
  }

  Widget _header(String name, String cover, Map<String, dynamic>? detail) {
    final meta = <String>[];
    for (final key in ['year', 'area', 'actor', 'director', 'tags']) {
      final value = '${detail?[key] ?? ''}'.trim();
      if (value.isNotEmpty) meta.add(value);
    }
    final intro = '${detail?['intro'] ?? ''}'.trim();
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        BookCover(
          name: name,
          url: cover.isEmpty ? null : cover,
          width: 104,
          height: 148,
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                name,
                style: Theme.of(context).textTheme.titleMedium,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              if ('${detail?['sourceName'] ?? ''}'.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  '来源：${detail?['sourceName']}',
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.outline,
                  ),
                ),
              ],
              if (meta.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  meta.join(' · '),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12),
                ),
              ],
              if (intro.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  intro,
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _resumeBar(Map<String, dynamic> history) {
    final epTitle = '${history['epTitle'] ?? ''}';
    final pos = (history['positionSec'] as num?)?.toInt() ?? 0;
    final epId = '${history['epId'] ?? ''}';
    final label = pos > 0
        ? '继续播放 ${epTitle.isEmpty ? '' : '$epTitle '}(${_fmt(pos)})'
        : '继续播放 ${epTitle.isEmpty ? '' : epTitle}';
    return Card(
      child: ListTile(
        leading: const Icon(Icons.play_circle_outline),
        title: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
        trailing: const Icon(Icons.chevron_right),
        onTap: epId.isEmpty ? null : () => _openEpisode(epId, startAtSec: pos.toDouble()),
      ),
    );
  }

  String _fmt(int sec) {
    final m = sec ~/ 60;
    final s = sec % 60;
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }
}
