import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/bridge/legado_client.dart';
import '../../../core/widgets/app_toast.dart';
import '../../source/source_admin_api.dart';
import '../../source/source_debug_page.dart';
import '../../source/source_import_sheet.dart';
import '../../source/source_utils.dart';
import '../login/video_login_page.dart';
import '../video_api.dart';

const String _kVideo = 'video';

/// 视频源管理页：列表 / 分组 / 批量 / 排序 / 开关 / 编辑 / 导入（粘贴·文件·URL）
/// / 导出 / 订阅 / 变量 / 登录 / 调试。
///
/// 公共能力（导入弹层、分组批量排序、变量、调试入口）走 `SourceAdmin.*`，
/// 与书源管理页共用同一套语义。
class VideoSourcePage extends StatefulWidget {
  const VideoSourcePage({super.key});

  @override
  State<VideoSourcePage> createState() => _VideoSourcePageState();
}

class _VideoSourcePageState extends State<VideoSourcePage> {
  List<Map<String, dynamic>> _sources = const [];
  List<Map<String, dynamic>> _groups = const [];
  String _filterGroup = '';
  bool _loading = true;
  String? _error;
  bool _selecting = false;
  final Set<String> _selected = <String>{};
  bool _busy = false;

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
      final results = await Future.wait([
        VideoApi.listSources(),
        SourceAdminApi.listGroups(_kVideo),
      ]);
      if (!mounted) return;
      final list = results[0];
      final groups = results[1];
      setState(() {
        _sources = list;
        _groups = groups;
        _loading = false;
        // 分组被删空时回到「全部」，避免筛出空列表。
        if (_filterGroup.isNotEmpty &&
            !groups.any((g) => '${g['name']}' == _filterGroup)) {
          _filterGroup = '';
        }
        _selected.removeWhere(
          (url) => !list.any((s) => '${s['videoSourceUrl']}' == url),
        );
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

  List<Map<String, dynamic>> get _visibleSources {
    if (_filterGroup.isEmpty) return _sources;
    return [
      for (final s in _sources)
        if (SourceUtils.splitGroups('${s['videoSourceGroup'] ?? ''}')
            .contains(_filterGroup))
          s,
    ];
  }

  List<String> _refs(Iterable<Map<String, dynamic>> list) => [
        for (final s in list) '${s['videoSourceUrl'] ?? ''}',
      ]..removeWhere((e) => e.isEmpty);

  void _toast(String msg) {
    if (mounted) showAppToast(context, msg, mounted: mounted);
  }

  // ── 单条操作 ─────────────────────────────────────────────

  Future<void> _toggleEnabled(Map<String, dynamic> source, bool value) async {
    try {
      await VideoApi.setSourceEnabled('${source['videoSourceUrl']}', value);
      _load();
    } catch (e) {
      _toast('更新失败：$e');
    }
  }

  Future<void> _toggleExplore(Map<String, dynamic> source, bool value) async {
    try {
      await VideoApi.setSourceExploreEnabled(
          '${source['videoSourceUrl']}', value);
      _load();
    } catch (e) {
      _toast('更新失败：$e');
    }
  }

  Future<bool> _confirm(String title, String content) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(content),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _delete(String url) async {
    if (!await _confirm('删除视频源', url)) return;
    try {
      await VideoApi.deleteSource(url);
      if (mounted) _load();
    } catch (e) {
      _toast('删除失败：$e');
    }
  }

  Future<void> _edit([String url = '']) async {
    final raw = url.isEmpty ? '' : await VideoApi.getSource(url);
    if (!mounted) return;
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => VideoSourceEditPage(raw: raw)),
    );
    if (changed == true) _load();
  }

  Future<void> _login(Map<String, dynamic> source, {bool manual = false}) async {
    final url = '${source['videoSourceUrl'] ?? ''}';
    if (url.isEmpty || !mounted) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => VideoLoginPage(
          sourceUrl: url,
          sourceName: '${source['videoSourceName'] ?? ''}',
          manual: manual,
        ),
      ),
    );
    if (mounted) _load();
  }

  Future<void> _openDebug(String url) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => SourceDebugPage(kind: 'video', initialSourceUrl: url),
      ),
    );
  }

  Future<void> _editVariable(String url) async {
    final ctrl = TextEditingController();
    String? comment = '';
    try {
      final view = await SourceAdminApi.getVariable(_kVideo, url);
      comment = '${view['comment'] ?? ''}';
      ctrl.text = '${view['variable'] ?? '{}'}';
    } catch (e) {
      _toast('读取变量失败：$e');
      ctrl.dispose();
      return;
    }
    if (!mounted) {
      ctrl.dispose();
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('视频源变量'),
        content: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (comment != null && comment.trim().isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(comment, style: const TextStyle(fontSize: 12)),
                ),
              TextField(
                controller: ctrl,
                minLines: 6,
                maxLines: 12,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                decoration: const InputDecoration(
                  hintText: '{"key": "value"}',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                '保存后在规则模板里以 {{变量名}} 读取；留空保存即清除。',
                style: TextStyle(fontSize: 11),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (ok == true) {
      try {
        await SourceAdminApi.setVariable(_kVideo, url, ctrl.text);
        _toast('变量已保存');
      } catch (e) {
        _toast('保存变量失败：$e');
      }
    }
    ctrl.dispose();
  }

  // ── 导入 / 导出 ───────────────────────────────────────────

  Future<void> _import() async {
    final req = await showSourceImportSheet(context, kindLabel: '视频源');
    if (req == null || !mounted) return;
    if (req.mode == SourceImportMode.paste && req.text.trim().isEmpty) {
      _toast('内容为空');
      return;
    }
    await _runImport(() {
      switch (req.mode) {
        case SourceImportMode.paste:
          return SourceAdminApi.importText(
            _kVideo,
            req.text,
            overwrite: req.overwrite,
          );
        case SourceImportMode.file:
          return SourceAdminApi.importFiles(
            _kVideo,
            req.texts,
            labels: req.labels,
            overwrite: req.overwrite,
          );
        case SourceImportMode.url:
          return SourceAdminApi.importFromUrl(
            _kVideo,
            req.url,
            overwrite: req.overwrite,
          );
      }
    });
  }

  Future<void> _runImport(
    Future<Map<String, dynamic>> Function() task, {
    bool reload = true,
  }) async {
    setState(() => _busy = true);
    try {
      final result = await task();
      if (!mounted) return;
      final msg = SourceUtils.importSummary(result);
      final failure = SourceUtils.firstImportFailure(result);
      _toast(failure == null ? msg : '$msg（$failure）');
      if (reload) await _load();
    } on LegadoError catch (e) {
      _toast('${e.code}: ${e.message}');
    } catch (e) {
      _toast('导入失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _export() async {
    try {
      final base64 = await VideoApi.exportSources();
      final json = utf8.decode(base64Decode(base64));
      if (!mounted) return;
      showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('导出视频源'),
          content: SizedBox(
            width: double.maxFinite,
            child: SelectableText(json, maxLines: 12),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('关闭'),
            ),
            FilledButton(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: json));
                if (ctx.mounted) Navigator.of(ctx).pop();
                _toast('已复制到剪贴板');
              },
              child: const Text('复制'),
            ),
          ],
        ),
      );
    } catch (e) {
      _toast('导出失败：$e');
    }
  }

  // ── 分组管理 ──────────────────────────────────────────────

  Future<void> _manageGroups() async {
    await showDialog<void>(
      context: context,
      builder: (ctx) {
        var groups = _groups;
        return StatefulBuilder(
          builder: (ctx, setLocal) {
            Future<void> refresh() async {
              final next = await SourceAdminApi.listGroups(_kVideo);
              if (ctx.mounted) setLocal(() => groups = next);
              _load();
            }

            Future<void> rename(String oldName) async {
              final ctrl = TextEditingController(text: oldName);
              final ok = await showDialog<bool>(
                context: ctx,
                builder: (inner) => AlertDialog(
                  title: const Text('重命名分组'),
                  content: TextField(controller: ctrl),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(inner, false),
                      child: const Text('取消'),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(inner, true),
                      child: const Text('保存'),
                    ),
                  ],
                ),
              );
              final name = ctrl.text.trim();
              ctrl.dispose();
              if (ok != true || name.isEmpty || name == oldName) return;
              try {
                await SourceAdminApi.renameGroup(_kVideo, oldName, name);
                if (mounted && _filterGroup == oldName) _filterGroup = name;
                await refresh();
              } catch (e) {
                _toast('重命名失败：$e');
              }
            }

            Future<void> remove(String name) async {
              try {
                await SourceAdminApi.deleteGroup(_kVideo, name);
                if (mounted && _filterGroup == name) _filterGroup = '';
                await refresh();
              } catch (e) {
                _toast('删除分组失败：$e');
              }
            }

            Future<void> addToUngrouped() async {
              final ctrl = TextEditingController();
              final ok = await showDialog<bool>(
                context: ctx,
                builder: (inner) => AlertDialog(
                  title: const Text('新增分组'),
                  content: TextField(
                    controller: ctrl,
                    decoration: const InputDecoration(
                      labelText: '分组名',
                      hintText: '未分组视频源会归入该组',
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(inner, false),
                      child: const Text('取消'),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(inner, true),
                      child: const Text('确定'),
                    ),
                  ],
                ),
              );
              final name = ctrl.text.trim();
              ctrl.dispose();
              if (ok != true || name.isEmpty) return;
              try {
                await SourceAdminApi.addGroupToNoGroup(_kVideo, name);
                await refresh();
              } catch (e) {
                _toast('新增分组失败：$e');
              }
            }

            return AlertDialog(
              title: const Text('管理视频源分组'),
              content: SizedBox(
                width: 380,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (groups.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 12),
                        child: Text('暂无分组'),
                      )
                    else
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 280),
                        child: ListView(
                          shrinkWrap: true,
                          children: [
                            for (final g in groups)
                              ListTile(
                                dense: true,
                                title: Text('${g['name']}'),
                                subtitle: Text('${g['count']} 个源'),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IconButton(
                                      tooltip: '重命名',
                                      icon: const Icon(Icons.edit_outlined),
                                      onPressed: () => rename('${g['name']}'),
                                    ),
                                    IconButton(
                                      tooltip: '删除分组',
                                      icon: const Icon(Icons.delete_outline),
                                      onPressed: () => remove('${g['name']}'),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                    const SizedBox(height: 8),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: addToUngrouped,
                        icon: const Icon(Icons.add),
                        label: const Text('新增分组（归入未分组）'),
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                FilledButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('完成'),
                ),
              ],
            );
          },
        );
      },
    );
    if (mounted) _load();
  }

  // ── 批量操作 ──────────────────────────────────────────────

  void _enterSelection([String? url]) {
    setState(() {
      _selecting = true;
      if (url != null && url.isNotEmpty) _selected.add(url);
    });
  }

  void _exitSelection() {
    setState(() {
      _selecting = false;
      _selected.clear();
    });
  }

  void _toggleSelected(String url) {
    setState(() {
      if (!_selected.remove(url)) _selected.add(url);
    });
  }

  Future<void> _batchSetEnabled(bool enabled) async {
    if (_selected.isEmpty) return;
    try {
      await SourceAdminApi.setEnabledBatch(
          _kVideo, _selected.toList(), enabled);
      _exitSelection();
      await _load();
    } catch (e) {
      _toast('更新失败：$e');
    }
  }

  Future<void> _batchSetExplore(bool enabled) async {
    if (_selected.isEmpty) return;
    try {
      await SourceAdminApi.setExploreEnabledBatch(
          _kVideo, _selected.toList(), enabled);
      _exitSelection();
      await _load();
    } catch (e) {
      _toast('更新失败：$e');
    }
  }

  Future<void> _batchDelete() async {
    if (_selected.isEmpty) return;
    if (!await _confirm('批量删除', '将删除 ${_selected.length} 个视频源及其缓存/变量/登录态，确定？')) {
      return;
    }
    try {
      await SourceAdminApi.deleteBatch(_kVideo, _selected.toList());
      _exitSelection();
      await _load();
    } catch (e) {
      _toast('删除失败：$e');
    }
  }

  Future<void> _batchGroup({required bool add}) async {
    if (_selected.isEmpty) return;
    final groups = _groups.map((g) => '${g['name']}').toList();
    final ctrl = TextEditingController();
    String? picked;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text(add ? '添加到分组' : '移出分组'),
          content: SizedBox(
            width: 340,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final g in groups)
                      ChoiceChip(
                        label: Text(g),
                        selected: picked == g,
                        onSelected: (v) =>
                            setLocal(() => picked = v ? g : null),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: ctrl,
                  onChanged: (v) {
                    if (v.trim().isNotEmpty) setLocal(() => picked = v.trim());
                  },
                  decoration: const InputDecoration(labelText: '或输入分组名'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('确定'),
            ),
          ],
        ),
      ),
    );
    final group = (picked ?? ctrl.text).trim();
    ctrl.dispose();
    if (ok != true || group.isEmpty) return;
    try {
      if (add) {
        await SourceAdminApi.addToGroup(_kVideo, _selected.toList(), group);
      } else {
        await SourceAdminApi.removeFromGroup(_kVideo, _selected.toList(), group);
      }
      _exitSelection();
      await _load();
    } catch (e) {
      _toast('操作失败：$e');
    }
  }

  Future<void> _batchMove({required bool top}) async {
    if (_selected.isEmpty) return;
    try {
      if (top) {
        await SourceAdminApi.moveTop(_kVideo, _selected.toList());
      } else {
        await SourceAdminApi.moveBottom(_kVideo, _selected.toList());
      }
      _exitSelection();
      await _load();
    } catch (e) {
      _toast('排序失败：$e');
    }
  }

  // ── 订阅 ─────────────────────────────────────────────────

  Future<void> _showSubscriptions() async {
    await showDialog<void>(
      context: context,
      builder: (ctx) {
        var subs = <Map<String, dynamic>>[];
        var loading = true;
        String? error;
        void load(StateSetter setLocal) {
          SourceAdminApi.listSubscriptions(_kVideo).then((list) {
            if (!ctx.mounted) return;
            setLocal(() {
              subs = list;
              loading = false;
            });
          }).catchError((Object e) {
            if (!ctx.mounted) return;
            setLocal(() {
              error = '$e';
              loading = false;
            });
          });
        }

        return StatefulBuilder(
          builder: (ctx, setLocal) {
            void reload() => load(setLocal);
            if (loading && subs.isEmpty && error == null) load(setLocal);

            Future<void> editSub([Map<String, dynamic>? sub]) async {
              final nameCtrl = TextEditingController(text: '${sub?['name'] ?? ''}');
              final urlCtrl = TextEditingController(text: '${sub?['url'] ?? ''}');
              var enabled = sub?['enabled'] != false;
              final order = (sub?['order'] as num?)?.toInt() ?? subs.length;
              final ok = await showDialog<bool>(
                context: ctx,
                builder: (inner) => StatefulBuilder(
                  builder: (inner, setInner) => AlertDialog(
                    title: Text(sub == null ? '新增视频源订阅' : '编辑订阅'),
                    content: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        TextField(
                          controller: nameCtrl,
                          decoration: const InputDecoration(labelText: '名称'),
                        ),
                        const SizedBox(height: 8),
                        TextField(
                          controller: urlCtrl,
                          decoration: const InputDecoration(
                            labelText: '视频源 JSON 地址',
                            hintText: 'https://…/videoSources.json',
                          ),
                        ),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          value: enabled,
                          onChanged: (v) => setInner(() => enabled = v),
                          title: const Text('自动更新'),
                        ),
                      ],
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(inner, false),
                        child: const Text('取消'),
                      ),
                      FilledButton(
                        onPressed: () => Navigator.pop(inner, true),
                        child: const Text('保存'),
                      ),
                    ],
                  ),
                ),
              );
              final name = nameCtrl.text.trim();
              final url = urlCtrl.text.trim();
              nameCtrl.dispose();
              urlCtrl.dispose();
              if (ok != true || url.isEmpty) return;
              try {
                await SourceAdminApi.saveSubscription(
                  _kVideo,
                  id: (sub?['id'] as num?)?.toInt() ?? 0,
                  name: name,
                  url: url,
                  enabled: enabled,
                  order: order,
                );
                if (ctx.mounted) reload();
              } catch (e) {
                _toast('保存订阅失败：$e');
              }
            }

            Future<void> syncOne(Map<String, dynamic> sub) async {
              try {
                final r = await SourceAdminApi.syncSubscription(
                  _kVideo,
                  (sub['id'] as num).toInt(),
                );
                final msg = SourceUtils.importSummary({
                  'imported': r['imported'] ?? 0,
                  'updated': r['updated'] ?? 0,
                  'skipped': r['skipped'] ?? 0,
                  'failures': [
                    for (final e in ((r['errors'] as List?) ?? const []))
                      {'name': '', 'reason': '$e'},
                  ],
                });
                _toast('同步完成：$msg');
                await _load();
                if (ctx.mounted) reload();
              } catch (e) {
                _toast('同步失败：$e');
              }
            }

            Future<void> syncAll() async {
              try {
                final list = await SourceAdminApi.syncAllSubscriptions(_kVideo);
                _toast('已同步 ${list.length} 条订阅');
                await _load();
                if (ctx.mounted) reload();
              } catch (e) {
                _toast('同步失败：$e');
              }
            }

            return AlertDialog(
              title: const Text('视频源订阅'),
              content: SizedBox(
                width: 420,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (loading && subs.isEmpty)
                      const Padding(
                        padding: EdgeInsets.all(16),
                        child: CircularProgressIndicator(),
                      )
                    else if (error != null && subs.isEmpty)
                      Text('加载失败：$error')
                    else if (subs.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 12),
                        child: Text('暂无订阅：点下方「新增订阅」填 JSON 地址'),
                      )
                    else
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 300),
                        child: ListView(
                          shrinkWrap: true,
                          children: [
                            for (final sub in subs)
                              ListTile(
                                dense: true,
                                title: Text('${sub['name']}'.isEmpty
                                    ? '${sub['url']}'
                                    : '${sub['name']}'),
                                subtitle: Text(
                                  '${sub['url']}${sub['enabled'] == true ? ' · 自动更新' : ''}',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 11),
                                ),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IconButton(
                                      tooltip: '同步',
                                      icon: const Icon(Icons.sync),
                                      onPressed: () => syncOne(sub),
                                    ),
                                    PopupMenuButton<String>(
                                      onSelected: (action) async {
                                        if (action == 'edit') {
                                          await editSub(sub);
                                        } else if (action == 'delete') {
                                          await SourceAdminApi.deleteSubscription(
                                            _kVideo,
                                            (sub['id'] as num).toInt(),
                                          );
                                          if (ctx.mounted) reload();
                                        }
                                      },
                                      itemBuilder: (_) => const [
                                        PopupMenuItem(
                                          value: 'edit',
                                          child: Text('编辑'),
                                        ),
                                        PopupMenuItem(
                                          value: 'delete',
                                          child: Text('删除'),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () => editSub(),
                        icon: const Icon(Icons.add),
                        label: const Text('新增订阅'),
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: subs.isEmpty ? null : syncAll,
                  child: const Text('全部同步'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('关闭'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  // ── 构建 ─────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final visible = _visibleSources;
    return Scaffold(
      appBar: AppBar(
        leading: _selecting
            ? IconButton(
                tooltip: '退出选择',
                icon: const Icon(Icons.close),
                onPressed: _exitSelection,
              )
            : null,
        title: Text(_selecting ? '已选 ${_selected.length}' : '视频源管理'),
        actions: _selecting
            ? [
                TextButton(
                  onPressed: () => setState(() {
                    _selected
                      ..clear()
                      ..addAll(_refs(visible));
                  }),
                  child: const Text('全选'),
                ),
              ]
            : [
                IconButton(
                  tooltip: '订阅',
                  icon: const Icon(Icons.subscriptions_outlined),
                  onPressed: _showSubscriptions,
                ),
                IconButton(
                  tooltip: '分组管理',
                  icon: const Icon(Icons.folder_outlined),
                  onPressed: _manageGroups,
                ),
                IconButton(
                  tooltip: '导出',
                  icon: const Icon(Icons.download_outlined),
                  onPressed: _export,
                ),
                IconButton(
                  tooltip: '导入',
                  icon: const Icon(Icons.upload_outlined),
                  onPressed: _busy ? null : _import,
                ),
                IconButton(
                  tooltip: '新增视频源',
                  icon: const Icon(Icons.add),
                  onPressed: () => _edit(),
                ),
              ],
      ),
      body: Column(
        children: [
          _groupBar(),
          if (_busy) const LinearProgressIndicator(minHeight: 2),
          Expanded(child: _body(visible)),
        ],
      ),
      bottomNavigationBar: _selecting ? _batchBar() : null,
    );
  }

  Widget _groupBar() {
    if (_groups.isEmpty && _filterGroup.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      height: 46,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: ChoiceChip(
              label: const Text('全部'),
              selected: _filterGroup.isEmpty,
              onSelected: (_) => setState(() => _filterGroup = ''),
            ),
          ),
          for (final g in _groups)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(
                label: Text('${g['name']}（${g['count']}）'),
                selected: _filterGroup == '${g['name']}',
                onSelected: (_) =>
                    setState(() => _filterGroup = '${g['name']}'),
              ),
            ),
        ],
      ),
    );
  }

  Widget _body(List<Map<String, dynamic>> visible) {
    if (_loading && _sources.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_sources.isEmpty) {
      return RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            Padding(
              padding: const EdgeInsets.all(40),
              child: Center(
                child: Text(
                  _error ?? '暂无视频源，点右上角 + 添加或导入',
                  textAlign: TextAlign.center,
                ),
              ),
            ),
          ],
        ),
      );
    }
    if (visible.isEmpty) {
      return RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: const [
            Padding(
              padding: EdgeInsets.all(40),
              child: Center(child: Text('该分组下暂无视频源')),
            ),
          ],
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.separated(
        itemCount: visible.length,
        separatorBuilder: (_, __) => const Divider(height: 1),
        itemBuilder: (context, index) {
          final source = visible[index];
          final url = '${source['videoSourceUrl'] ?? ''}';
          final selected = _selected.contains(url);
          return ListTile(
            leading: _selecting
                ? Checkbox(
                    value: selected,
                    onChanged: (_) => _toggleSelected(url),
                  )
                : null,
            selected: _selecting && selected,
            title: Text(
              '${source['videoSourceName'] ?? url}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              '${source['videoSourceGroup'] ?? ''} · $url',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 11),
            ),
            trailing: _selecting
                ? null
                : PopupMenuButton<String>(
                    onSelected: (action) {
                      switch (action) {
                        case 'enable':
                          _toggleEnabled(source, source['enabled'] != true);
                          break;
                        case 'explore':
                          _toggleExplore(source, source['enabledExplore'] != true);
                          break;
                        case 'login':
                          _login(source);
                          break;
                        case 'manualLogin':
                          _login(source, manual: true);
                          break;
                        case 'debug':
                          _openDebug(url);
                          break;
                        case 'variable':
                          _editVariable(url);
                          break;
                        case 'edit':
                          _edit(url);
                          break;
                        case 'delete':
                          _delete(url);
                          break;
                      }
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        value: 'enable',
                        child: Text(source['enabled'] == true ? '停用' : '启用'),
                      ),
                      PopupMenuItem(
                        value: 'explore',
                        child: Text(
                            source['enabledExplore'] == true ? '关闭发现' : '开启发现'),
                      ),
                      const PopupMenuItem(value: 'login', child: Text('登录')),
                      const PopupMenuItem(
                        value: 'manualLogin',
                        child: Text('手动粘贴 Cookie/请求头'),
                      ),
                      const PopupMenuItem(value: 'debug', child: Text('调试')),
                      const PopupMenuItem(value: 'variable', child: Text('变量')),
                      const PopupMenuItem(value: 'edit', child: Text('编辑')),
                      const PopupMenuItem(value: 'delete', child: Text('删除')),
                    ],
                  ),
            onTap: _selecting ? () => _toggleSelected(url) : () => _edit(url),
            onLongPress: _selecting ? null : () => _enterSelection(url),
          );
        },
      ),
    );
  }

  Widget _batchBar() {
    final hasSel = _selected.isNotEmpty;
    return BottomAppBar(
      child: Row(
        children: [
          IconButton(
            tooltip: '启用',
            icon: const Icon(Icons.play_circle_outline),
            onPressed: hasSel ? () => _batchSetEnabled(true) : null,
          ),
          IconButton(
            tooltip: '停用',
            icon: const Icon(Icons.pause_circle_outline),
            onPressed: hasSel ? () => _batchSetEnabled(false) : null,
          ),
          IconButton(
            tooltip: '添加到分组',
            icon: const Icon(Icons.drive_file_move_outlined),
            onPressed: hasSel ? () => _batchGroup(add: true) : null,
          ),
          IconButton(
            tooltip: '移出分组',
            icon: const Icon(Icons.folder_delete_outlined),
            onPressed: hasSel ? () => _batchGroup(add: false) : null,
          ),
          PopupMenuButton<String>(
            enabled: hasSel,
            onSelected: (action) {
              switch (action) {
                case 'top':
                  _batchMove(top: true);
                  break;
                case 'bottom':
                  _batchMove(top: false);
                  break;
                case 'exploreOn':
                  _batchSetExplore(true);
                  break;
                case 'exploreOff':
                  _batchSetExplore(false);
                  break;
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'top', child: Text('置顶')),
              PopupMenuItem(value: 'bottom', child: Text('置底')),
              PopupMenuItem(value: 'exploreOn', child: Text('开启发现')),
              PopupMenuItem(value: 'exploreOff', child: Text('关闭发现')),
            ],
          ),
          const Spacer(),
          IconButton(
            tooltip: '删除',
            icon: const Icon(Icons.delete_outline),
            onPressed: hasSel ? _batchDelete : null,
          ),
        ],
      ),
    );
  }
}

/// 视频源 JSON 编辑页：编辑后先走静态校验再保存。
class VideoSourceEditPage extends StatefulWidget {
  const VideoSourceEditPage({super.key, required this.raw});

  final String raw;

  @override
  State<VideoSourceEditPage> createState() => _VideoSourceEditPageState();
}

class _VideoSourceEditPageState extends State<VideoSourceEditPage> {
  late final TextEditingController _ctrl = TextEditingController(text: widget.raw);
  List<String> _errors = const [];
  bool _saving = false;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _validate() async {
    try {
      final result = await VideoApi.validateSource(_ctrl.text);
      final errors = (result['errors'] as List?)
              ?.map((e) => '$e')
              .toList() ??
          const <String>[];
      if (!mounted) return;
      setState(() => _errors = errors);
      showAppToast(
        context,
        result['ok'] == true ? '校验通过' : '校验未通过：${errors.join('；')}',
        mounted: mounted,
      );
    } catch (e) {
      if (mounted) showAppToast(context, '校验失败：$e', mounted: mounted);
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await VideoApi.saveSource(_ctrl.text);
      if (mounted) Navigator.of(context).pop(true);
    } on LegadoError catch (e) {
      if (mounted) showAppToast(context, '保存失败：${e.code} ${e.message}', mounted: mounted);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.raw.isEmpty ? '新增视频源' : '编辑视频源'),
        actions: [
          TextButton(onPressed: _validate, child: const Text('校验')),
          TextButton(
            onPressed: _saving ? null : _save,
            child: Text(_saving ? '保存中…' : '保存'),
          ),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          children: [
            Expanded(
              child: TextField(
                controller: _ctrl,
                maxLines: null,
                expands: true,
                textAlignVertical: TextAlignVertical.top,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                decoration: const InputDecoration(
                  hintText: '粘贴视频源 JSON，需包含 videoSourceUrl、videoSourceName 与 ruleVideoPlay.streams',
                  border: OutlineInputBorder(),
                ),
              ),
            ),
            if (_errors.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  _errors.join('；'),
                  style: TextStyle(color: Theme.of(context).colorScheme.error, fontSize: 12),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
