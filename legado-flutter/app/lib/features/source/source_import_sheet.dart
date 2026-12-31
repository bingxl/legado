import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

/// 导入方式。
enum SourceImportMode { paste, file, url }

/// 一次导入请求：页面拿到后只需按 mode 调对应 RPC。
class SourceImportRequest {
  const SourceImportRequest({
    required this.mode,
    this.text = '',
    this.url = '',
    this.texts = const [],
    this.labels = const [],
    this.unreadable = const [],
    this.overwrite = true,
  });

  final SourceImportMode mode;
  final String text;
  final String url;
  final List<String> texts;
  final List<String> labels;

  /// 读取失败 / 空内容的文件名（仅提示用，不进入导入）。
  final List<String> unreadable;
  final bool overwrite;
}

/// 书源 / 视频源共用的导入弹层。
///
/// 底部菜单固定三项：粘贴 JSON / 从文件（可多选）/ 从 URL；选定后弹出对应
/// 输入框与「覆盖同地址」开关。目录读取与解析全部在调用方转交 core 完成，
/// 本函数只收集用户意图，保证两套页面不再各写一份导入流程。
Future<SourceImportRequest?> showSourceImportSheet(
  BuildContext context, {
  required String kindLabel,
  bool showCreate = false,
  VoidCallback? onCreate,
}) async {
  final action = await showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showCreate)
            ListTile(
              leading: const Icon(Icons.add_box_outlined),
              title: Text('新建$kindLabel'),
              onTap: () => Navigator.pop(ctx, 'create'),
            ),
          ListTile(
            leading: const Icon(Icons.content_paste_go),
            title: const Text('粘贴 JSON 导入'),
            onTap: () => Navigator.pop(ctx, 'paste'),
          ),
          ListTile(
            leading: const Icon(Icons.folder_open_outlined),
            title: const Text('从文件导入'),
            onTap: () => Navigator.pop(ctx, 'file'),
          ),
          ListTile(
            leading: const Icon(Icons.link),
            title: const Text('从 URL 导入'),
            onTap: () => Navigator.pop(ctx, 'url'),
          ),
          const SizedBox(height: 8),
        ],
      ),
    ),
  );
  if (action == null || action == 'create') {
    if (action == 'create') onCreate?.call();
    return null;
  }
  if (!context.mounted) return null;
  switch (action) {
    case 'paste':
      return _pasteDialog(context, kindLabel);
    case 'url':
      return _urlDialog(context, kindLabel);
    case 'file':
      return _fileFlow(context, kindLabel);
  }
  return null;
}

Future<SourceImportRequest?> _pasteDialog(
  BuildContext context,
  String kindLabel,
) async {
  final controller = TextEditingController();
  var overwrite = true;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => _ControllerScope(
      controller: controller,
      child: StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text('粘贴$kindLabel JSON'),
          content: SizedBox(
            width: 560,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: controller,
                  minLines: 6,
                  maxLines: 12,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                  decoration: InputDecoration(
                    hintText: '支持单个$kindLabel对象、$kindLabel数组或备份文件',
                    border: const OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: overwrite,
                  onChanged: (v) => setLocal(() => overwrite = v),
                  title: Text('覆盖同地址$kindLabel'),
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
              child: const Text('导入'),
            ),
          ],
        ),
      ),
    ),
  );
  if (ok != true) return null;
  final text = controller.text;
  if (text.trim().isEmpty) return null;
  return SourceImportRequest(
    mode: SourceImportMode.paste,
    text: text,
    overwrite: overwrite,
  );
}

Future<SourceImportRequest?> _urlDialog(
  BuildContext context,
  String kindLabel,
) async {
  final controller = TextEditingController();
  var overwrite = true;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => _ControllerScope(
      controller: controller,
      child: StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('从 URL 导入'),
          content: SizedBox(
            width: 520,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: controller,
                  autofocus: true,
                  decoration: InputDecoration(
                    labelText: '$kindLabel JSON 地址',
                    hintText: kindLabel == '视频源'
                        ? 'https://…/videoSources.json'
                        : 'https://…/bookSource.json',
                    border: const OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: overwrite,
                  onChanged: (v) => setLocal(() => overwrite = v),
                  title: Text('覆盖同地址$kindLabel'),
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
              child: const Text('导入'),
            ),
          ],
        ),
      ),
    ),
  );
  if (ok != true) return null;
  final url = controller.text.trim();
  if (url.isEmpty) return null;
  return SourceImportRequest(
    mode: SourceImportMode.url,
    url: url,
    overwrite: overwrite,
  );
}

Future<SourceImportRequest?> _fileFlow(
  BuildContext context,
  String kindLabel,
) async {
  List<PlatformFile> picked;
  try {
    picked = await FilePicker.pickFiles(
      dialogTitle: '选择$kindLabel JSON 文件（可多选）',
      type: FileType.custom,
      allowedExtensions: const ['json', 'txt'],
    );
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('打开文件失败: $e')));
    }
    return null;
  }
  if (picked.isEmpty) return null;

  final texts = <String>[];
  final labels = <String>[];
  final unreadable = <String>[];
  for (final file in picked) {
    try {
      final text = utf8.decode(await file.readAsBytes(), allowMalformed: true);
      if (text.trim().isEmpty) {
        unreadable.add('${file.name}（内容为空）');
        continue;
      }
      texts.add(text);
      labels.add(file.name);
    } catch (e) {
      unreadable.add('${file.name}（$e）');
    }
  }
  if (!context.mounted) return null;
  if (texts.isEmpty) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text('没有可导入的内容：${unreadable.join('、')}')),
      );
    return null;
  }

  var overwrite = true;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) {
        final scheme = Theme.of(ctx).colorScheme;
        return AlertDialog(
          title: Text('导入$kindLabel文件'),
          content: SizedBox(
            width: 380,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  labels.length == 1 ? labels.single : '共 ${labels.length} 个文件',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (labels.length > 1) ...[
                  const SizedBox(height: 4),
                  for (final name in labels.take(5))
                    Text(
                      '· $name',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  if (labels.length > 5)
                    Text(
                      '…等 ${labels.length} 个文件',
                      style: TextStyle(
                        fontSize: 12,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                ],
                if (unreadable.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    '${unreadable.length} 个文件读取失败，已跳过：${unreadable.first}',
                    style: TextStyle(fontSize: 12, color: scheme.error),
                  ),
                ],
                const SizedBox(height: 8),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: overwrite,
                  onChanged: (v) => setLocal(() => overwrite = v),
                  title: Text('覆盖同地址$kindLabel'),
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
              child: const Text('导入'),
            ),
          ],
        );
      },
    ),
  );
  if (ok != true) return null;
  return SourceImportRequest(
    mode: SourceImportMode.file,
    texts: texts,
    labels: labels,
    unreadable: unreadable,
    overwrite: overwrite,
  );
}

/// 让 dialog 里的 controller 随 dialog 一起销毁（同 `source_list_page` 旧实现）。
class _ControllerScope extends StatefulWidget {
  const _ControllerScope({required this.controller, required this.child});

  final TextEditingController controller;
  final Widget child;

  @override
  State<_ControllerScope> createState() => _ControllerScopeState();
}

class _ControllerScopeState extends State<_ControllerScope> {
  @override
  Widget build(BuildContext context) => widget.child;

  @override
  void dispose() {
    widget.controller.dispose();
    super.dispose();
  }
}
