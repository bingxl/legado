import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/bridge/legado_client.dart';
import '../../../core/widgets/app_toast.dart';
import '../login/video_login_page.dart';
import '../video_api.dart';

/// 视频源管理页：列表 / 开关 / 编辑 / 导入 / 导出 / 静态校验。
class VideoSourcePage extends StatefulWidget {
  const VideoSourcePage({super.key});

  @override
  State<VideoSourcePage> createState() => _VideoSourcePageState();
}

class _VideoSourcePageState extends State<VideoSourcePage> {
  List<Map<String, dynamic>> _sources = const [];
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
      final list = await VideoApi.listSources();
      if (!mounted) return;
      setState(() {
        _sources = list;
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

  Future<void> _toggleEnabled(Map<String, dynamic> source, bool value) async {
    try {
      await VideoApi.setSourceEnabled('${source['videoSourceUrl']}', value);
      _load();
    } catch (e) {
      if (mounted) showAppToast(context, '更新失败：$e', mounted: mounted);
    }
  }

  Future<void> _toggleExplore(Map<String, dynamic> source, bool value) async {
    try {
      await VideoApi.setSourceExploreEnabled('${source['videoSourceUrl']}', value);
      _load();
    } catch (e) {
      if (mounted) showAppToast(context, '更新失败：$e', mounted: mounted);
    }
  }

  Future<void> _delete(String url) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除视频源'),
        content: Text(url),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await VideoApi.deleteSource(url);
      if (mounted) _load();
    } catch (e) {
      if (mounted) showAppToast(context, '删除失败：$e', mounted: mounted);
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

  Future<void> _import() async {
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('导入视频源'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.of(ctx).pop('file'),
            child: const Text('从 JSON 文件导入'),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.of(ctx).pop('paste'),
            child: const Text('粘贴 JSON 或 Base64'),
          ),
        ],
      ),
    );
    if (choice == null) return;
    String? text;
    if (choice == 'file') {
      final picked = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['json', 'txt'],
      );
      if (picked.isEmpty) return;
      text = utf8.decode(await picked.single.readAsBytes(), allowMalformed: true);
    } else {
      text = await _showPasteDialog();
    }
    if (text == null || text.trim().isEmpty || !mounted) return;
    try {
      final trimmed = text.trim();
      final base64 = (trimmed.startsWith('{') || trimmed.startsWith('['))
          ? base64Encode(utf8.encode(trimmed))
          : trimmed;
      final result = await VideoApi.importSources(base64);
      if (!mounted) return;
      showAppToast(
        context,
        '导入完成：新增 ${result['added'] ?? 0}，更新 ${result['updated'] ?? 0}，失败 ${result['failed'] ?? 0}',
        mounted: mounted,
      );
      _load();
    } catch (e) {
      if (mounted) showAppToast(context, '导入失败：$e', mounted: mounted);
    }
  }

  Future<String?> _showPasteDialog() async {
    final ctrl = TextEditingController();
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('粘贴视频源'),
        content: TextField(
          controller: ctrl,
          maxLines: 8,
          decoration: const InputDecoration(hintText: '视频源 JSON 或 Base64'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text),
            child: const Text('导入'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    return result;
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
                if (mounted) showAppToast(context, '已复制到剪贴板', mounted: mounted);
              },
              child: const Text('复制'),
            ),
          ],
        ),
      );
    } catch (e) {
      if (mounted) showAppToast(context, '导出失败：$e', mounted: mounted);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('视频源管理'),
        actions: [
          IconButton(
            icon: const Icon(Icons.download_outlined),
            tooltip: '导出',
            onPressed: _export,
          ),
          IconButton(
            icon: const Icon(Icons.upload_outlined),
            tooltip: '导入',
            onPressed: _import,
          ),
          IconButton(
            icon: const Icon(Icons.add),
            tooltip: '新增视频源',
            onPressed: () => _edit(),
          ),
        ],
      ),
      body: _loading && _sources.isEmpty
          ? const Center(child: CircularProgressIndicator())
          : _sources.isEmpty
              ? RefreshIndicator(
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
                )
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView.separated(
                    itemCount: _sources.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final source = _sources[index];
                      final url = '${source['videoSourceUrl'] ?? ''}';
                      return ListTile(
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
                        trailing: PopupMenuButton<String>(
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
                            const PopupMenuItem(value: 'edit', child: Text('编辑')),
                            const PopupMenuItem(value: 'delete', child: Text('删除')),
                          ],
                        ),
                        onTap: () => _edit(url),
                      );
                    },
                  ),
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
