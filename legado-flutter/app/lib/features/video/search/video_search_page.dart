import 'package:flutter/material.dart';

import '../../../core/widgets/app_toast.dart';
import '../video_api.dart';
import '../video_work_grid.dart';

/// 视频聚合搜索页（调用 `Video.SearchAll`）。
class VideoSearchPage extends StatefulWidget {
  const VideoSearchPage({super.key, this.initialKeyword = ''});

  final String initialKeyword;

  @override
  State<VideoSearchPage> createState() => _VideoSearchPageState();
}

class _VideoSearchPageState extends State<VideoSearchPage> {
  final _ctrl = TextEditingController();
  String _keyword = '';

  @override
  void initState() {
    super.initState();
    _keyword = widget.initialKeyword.trim();
    _ctrl.text = _keyword;
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _submit() {
    final text = _ctrl.text.trim();
    if (text.isEmpty) {
      showAppToast(context, '请输入关键词', mounted: mounted);
      return;
    }
    setState(() => _keyword = text);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: TextField(
          controller: _ctrl,
          autofocus: _keyword.isEmpty,
          decoration: const InputDecoration(
            hintText: '搜索视频',
            border: InputBorder.none,
          ),
          onSubmitted: (_) => _submit(),
        ),
        actions: [
          IconButton(icon: const Icon(Icons.search), onPressed: _submit),
        ],
      ),
      body: _keyword.isEmpty
          ? const Center(child: Text('输入关键词搜索视频源'))
          : VideoWorkGrid(
              key: ValueKey('video-search-$_keyword'),
              title: '搜索：$_keyword',
              loadPage: (page) => VideoApi.searchAll(_keyword, page),
            ),
    );
  }
}
