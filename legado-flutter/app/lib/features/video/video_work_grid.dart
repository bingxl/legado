import 'package:flutter/material.dart';

import '../../core/bridge/legado_client.dart';
import '../../core/router/routes.dart';
import '../../core/widgets/book_cover.dart';
import 'player/video_player_page.dart';

/// 视频作品网格（发现分类与搜索结果共用）。
///
/// [loadPage] 从 1 开始；返回空列表视为没有更多页。点卡片进 [RouteNames.videoDetail]。
class VideoWorkGrid extends StatefulWidget {
  const VideoWorkGrid({
    super.key,
    required this.title,
    required this.loadPage,
  });

  final String title;
  final Future<List<Map<String, dynamic>>> Function(int page) loadPage;

  @override
  State<VideoWorkGrid> createState() => _VideoWorkGridState();
}

class _VideoWorkGridState extends State<VideoWorkGrid> {
  final _scroll = ScrollController();
  final List<Map<String, dynamic>> _items = [];
  int _page = 0;
  bool _loading = false;
  bool _hasMore = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _load();
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_scroll.position.extentAfter < 240 && !_loading && _hasMore) _load();
  }

  Future<void> _load() async {
    if (_loading || !_hasMore) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final page = _page + 1;
      final items = await widget.loadPage(page);
      if (!mounted) return;
      setState(() {
        _page = page;
        _items.addAll(items);
        _hasMore = items.isNotEmpty;
        _loading = false;
      });
    } on LegadoError catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '${e.code}: ${e.message}';
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: RefreshIndicator(
        onRefresh: () async {
          setState(() {
            _items.clear();
            _page = 0;
            _hasMore = true;
          });
          await _load();
        },
        child: _items.isEmpty && _loading
            ? const Center(child: CircularProgressIndicator())
            : _items.isEmpty && _error != null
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
                : _items.isEmpty
                    ? const Center(child: Text('暂无内容'))
                    : GridView.builder(
                        controller: _scroll,
                        padding: const EdgeInsets.all(8),
                        gridDelegate:
                            const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 3,
                          mainAxisSpacing: 10,
                          crossAxisSpacing: 8,
                          childAspectRatio: 0.68,
                        ),
                        itemCount: _items.length + (_hasMore ? 1 : 0),
                        itemBuilder: (context, index) {
                          if (index == _items.length) {
                            return _loading
                                ? const Center(child: CircularProgressIndicator())
                                : const Center(child: Text('上拉加载更多'));
                          }
                          return _WorkCard(work: _items[index]);
                        },
                      ),
      ),
    );
  }
}

class _WorkCard extends StatelessWidget {
  const _WorkCard({required this.work});

  final Map<String, dynamic> work;

  @override
  Widget build(BuildContext context) {
    final name = '${work['name'] ?? ''}';
    final cover = '${work['cover'] ?? ''}';
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () => Navigator.pushNamed(
        context,
        RouteNames.videoDetail,
        arguments: videoPlaybackArguments(
          sourceUrl: '${work['sourceUrl'] ?? ''}',
          workUrl: '${work['workUrl'] ?? ''}',
          epId: '',
          title: name,
          cover: cover,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: BookCover(
              name: name,
              url: cover.isEmpty ? null : cover,
              width: double.infinity,
              height: double.infinity,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12),
          ),
          if ('${work['sourceName'] ?? ''}'.isNotEmpty)
            Text(
              '${work['sourceName']}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 10, color: Theme.of(context).colorScheme.outline),
            ),
        ],
      ),
    );
  }
}

