import 'package:flutter/material.dart';

import '../../../core/bridge/legado_client.dart';
import '../../../core/widgets/app_toast.dart';
import '../../explore/widgets/explore_kind_flex.dart';
import '../video_api.dart';
import '../video_work_grid.dart';

/// 视频发现页：视频源列表 → 展开分类 → 分类作品列表。
///
/// 复用书源的 `ExploreKindFlex` 排版五字段；`group=true`（`url` 空）只作分组标题，
/// 不可点击。与书源发现缓存通过 `video_explore_` 前缀隔离。
class VideoExplorePage extends StatefulWidget {
  const VideoExplorePage({super.key});

  @override
  State<VideoExplorePage> createState() => _VideoExplorePageState();
}

class _VideoExplorePageState extends State<VideoExplorePage> {
  final _queryCtrl = TextEditingController();
  List<Map<String, dynamic>> _sources = const [];
  final Map<String, List<Map<String, dynamic>>> _kinds = {};
  final Set<String> _loading = {};
  String? _expanded;
  String _query = '';
  bool _loadingSources = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _queryCtrl.addListener(() => setState(() => _query = _queryCtrl.text.trim()));
    _loadSources();
  }

  @override
  void dispose() {
    _queryCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadSources() async {
    setState(() {
      _loadingSources = true;
      _error = null;
    });
    try {
      final list = await VideoApi.listExploreSources();
      if (!mounted) return;
      setState(() {
        _sources = list;
        _loadingSources = false;
      });
    } on LegadoError catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '${e.code}: ${e.message}';
        _loadingSources = false;
      });
    }
  }

  Future<void> _toggle(String url) async {
    if (_expanded == url) {
      setState(() => _expanded = null);
      return;
    }
    setState(() => _expanded = url);
    if (_kinds.containsKey(url)) return;
    setState(() => _loading.add(url));
    try {
      final kinds = await VideoApi.exploreKinds(url);
      if (!mounted) return;
      setState(() {
        _kinds[url] = kinds;
        _loading.remove(url);
      });
    } on LegadoError catch (e) {
      if (!mounted) return;
      setState(() {
        _kinds[url] = const [];
        _loading.remove(url);
      });
      showAppToast(context, '分类解析失败：${e.message}', mounted: mounted);
    }
  }

  Future<void> _refreshKinds(String url) async {
    try {
      await VideoApi.clearExploreCache(url);
      _kinds.remove(url);
      setState(() => _expanded = null);
      await _toggle(url);
    } catch (e) {
      if (mounted) showAppToast(context, '刷新失败：$e', mounted: mounted);
    }
  }

  List<Map<String, dynamic>> _visibleSources() {
    if (_query.isEmpty) return _sources;
    final lower = _query.toLowerCase();
    return _sources.where((s) {
      final name = '${s['videoSourceName'] ?? ''}'.toLowerCase();
      final group = '${s['videoSourceGroup'] ?? ''}'.toLowerCase();
      return name.contains(lower) || group.contains(lower);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final visible = _visibleSources();
    return Scaffold(
      appBar: AppBar(
        title: const Text('视频发现'),
        actions: [
          SizedBox(
            width: 180,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: TextField(
                controller: _queryCtrl,
                decoration: InputDecoration(
                  hintText: '筛选源',
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 10),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _loadSources,
        child: _loadingSources && _sources.isEmpty
            ? const Center(child: CircularProgressIndicator())
            : visible.isEmpty
                ? ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    children: [
                      Padding(
                        padding: const EdgeInsets.all(40),
                        child: Center(
                          child: Text(
                            _error ?? '暂无开启发现的视频源，请到「我的 → 视频源管理」添加',
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ),
                    ],
                  )
                : ListView.separated(
                    padding: const EdgeInsets.only(bottom: 24),
                    itemCount: visible.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final source = visible[index];
                      final url = '${source['videoSourceUrl'] ?? ''}';
                      final expanded = _expanded == url;
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          ListTile(
                            title: Text('${source['videoSourceName'] ?? url}'),
                            subtitle: ('${source['videoSourceGroup'] ?? ''}'.isEmpty)
                                ? null
                                : Text('${source['videoSourceGroup']}'),
                            trailing: expanded
                                ? IconButton(
                                    icon: const Icon(Icons.refresh, size: 18),
                                    onPressed: () => _refreshKinds(url),
                                  )
                                : Icon(expanded ? Icons.expand_less : Icons.expand_more),
                            onTap: () => _toggle(url),
                          ),
                          if (expanded) _kindSection(url),
                        ],
                      );
                    },
                  ),
      ),
    );
  }

  Widget _kindSection(String sourceUrl) {
    if (_loading.contains(sourceUrl)) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 12),
        child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
      );
    }
    final kinds = _kinds[sourceUrl] ?? const [];
    if (kinds.isEmpty) {
      return const Padding(
        padding: EdgeInsets.fromLTRB(16, 4, 16, 12),
        child: Text('该源没有分类', style: TextStyle(fontSize: 12)),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 12),
      child: ExploreKindFlex(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final kind in kinds)
            ExploreKindFlexItem(
              layout: ExploreKindLayout.fromJson(kind['style']),
              child: _KindChip(
                title: '${kind['title'] ?? ''}',
                isGroup: kind['group'] == true,
                onTap: kind['group'] == true
                    ? null
                    : () => Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => VideoKindWorksPage(
                              sourceUrl: sourceUrl,
                              kindUrl: '${kind['url'] ?? ''}',
                              title: '${kind['title'] ?? '视频发现'}',
                            ),
                          ),
                        ),
              ),
            ),
        ],
      ),
    );
  }
}

class _KindChip extends StatelessWidget {
  const _KindChip({
    required this.title,
    required this.isGroup,
    required this.onTap,
  });

  final String title;
  final bool isGroup;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (isGroup) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Text(
          title,
          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: scheme.primary),
        ),
      );
    }
    return Material(
      color: scheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          child: Text(
            title,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12),
          ),
        ),
      ),
    );
  }
}

/// 发现分类的作品列表页。
class VideoKindWorksPage extends StatelessWidget {
  const VideoKindWorksPage({
    super.key,
    required this.sourceUrl,
    required this.kindUrl,
    this.title = '视频发现',
  });

  final String sourceUrl;
  final String kindUrl;
  final String title;

  @override
  Widget build(BuildContext context) => VideoWorkGrid(
        title: title,
        loadPage: (page) => VideoApi.explore(sourceUrl, kindUrl, page),
      );
}
