import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/bridge/legado_client.dart';
import '../video/video_api.dart';
import 'source_admin_api.dart';
import 'source_api.dart';
import 'source_debug_raw_page.dart';
import 'source_utils.dart';

/// 一条调试日志（`SourceDebug.Run` 的 `entries[]`）。
class _DebugLog {
  const _DebugLog({
    required this.level,
    required this.stage,
    required this.message,
    required this.timeMs,
    this.elapsedMs,
  });

  final String level;
  final String stage;
  final String message;
  final int timeMs;
  final int? elapsedMs;

  bool get isError => level == 'error';
}

/// 一步抓取的**原始响应**（`captures[]`）。
class _Capture {
  const _Capture({
    required this.step,
    required this.label,
    required this.url,
    required this.statusCode,
    required this.body,
    required this.elapsedMs,
  });

  final String step;
  final String label;
  final String url;
  final int statusCode;
  final String body;
  final int elapsedMs;
}

/// 一次调试的完整结果。
class _Outcome {
  const _Outcome({
    required this.ok,
    required this.elapsedMs,
    required this.logs,
    required this.captures,
  });

  final bool ok;
  final int elapsedMs;
  final List<_DebugLog> logs;
  final List<_Capture> captures;
}

/// 书源调试页（对应原版 `ui/book/source/debug/BookSourceDebugActivity`）。
///
/// 原版调试是「按调试入口真跑一条链路，边跑边打日志，并把每一步的响应原文
/// 留下来」：日志列表在主界面，四个 `menu_*_src` 菜单打开各步原始响应。
/// 这里保持同一套语义，数据来自内核 `SourceDebug.Run`：
///
/// - 日志：阶段 + `[mm:ss.SSS]` 相对时间 + 耗时，错误标红；
/// - 原始返回：搜索 / 发现 / 详情 / 目录 / 正文各页的响应原文，可点开查看与复制。
///
/// 「静态校验」是另一件事（`Source.Validate`，不联网，只查字段与规则语法），
/// 单独一个按钮，不要和调试结果混为一谈。
class SourceDebugPage extends StatefulWidget {
  const SourceDebugPage({
    super.key,
    this.initialSourceId,
    this.kind = 'book',
    this.initialSourceUrl,
  });

  final int? initialSourceId;

  /// `book`（默认，书源）或 `video`（视频源）。
  final String kind;

  /// 视频源初始选中的地址（书源用 [initialSourceId]）。
  final String? initialSourceUrl;

  @override
  State<SourceDebugPage> createState() => _SourceDebugPageState();
}

class _SourceDebugPageState extends State<SourceDebugPage> {
  final _keyword = TextEditingController(text: '我的');

  List<Map<String, dynamic>> _sources = const [];
  bool _loadingSources = true;
  String? _loadError;

  int _sourceId = 0;
  bool _running = false;
  String? _runError;

  _Outcome? _outcome;
  List<Map<String, dynamic>>? _issues;

  /// 重跑用：上次的入口与模式（`debug` / `static`）。
  String _lastKey = '';
  String _lastMode = 'debug';

  @override
  void initState() {
    super.initState();
    _loadSources();
  }

  @override
  void dispose() {
    _keyword.dispose();
    super.dispose();
  }

  Future<void> _loadSources() async {
    setState(() {
      _loadingSources = true;
      _loadError = null;
    });
    try {
      final list = widget.kind == 'video'
          ? _normalizeVideo(await VideoApi.listSources())
          : await SourceApi.list();
      if (!mounted) return;
      setState(() {
        _sources = list;
        _loadingSources = false;
        final want = widget.initialSourceId;
        final wantUrl = widget.initialSourceUrl ?? '';
        if (widget.kind == 'video' && wantUrl.isNotEmpty) {
          final match = list.where((s) => '${s['url']}' == wantUrl).firstOrNull;
          if (match != null) _sourceId = _idOf(match);
        } else if (want != null && list.any((s) => _idOf(s) == want)) {
          _sourceId = want;
        } else if (_sourceId == 0 && list.isNotEmpty) {
          _sourceId = _idOf(list.first);
        }
      });
    } on LegadoError catch (e) {
      if (!mounted) return;
      setState(() {
        _loadError = '${e.code}: ${e.message}';
        _loadingSources = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadError = '$e';
        _loadingSources = false;
      });
    }
  }

  static int _idOf(Map<String, dynamic> s) => (s['id'] as num?)?.toInt() ?? 0;

  static List<Map<String, dynamic>> _normalizeVideo(
    List<Map<String, dynamic>> list,
  ) =>
      [
        for (var i = 0; i < list.length; i++)
          {
            ...list[i],
            'id': i + 1,
            'name': list[i]['videoSourceName'] ?? list[i]['videoSourceUrl'] ?? '',
            'url': list[i]['videoSourceUrl'] ?? '',
          },
      ];

  String get _currentUrl => '${_current?['url'] ?? ''}';
  bool get _isVideo => widget.kind == 'video';

  Map<String, dynamic>? get _current {
    for (final s in _sources) {
      if (_idOf(s) == _sourceId) return s;
    }
    return null;
  }

  // ── 页面 ────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_isVideo ? '视频源调试' : '书源调试'),
        actions: [
          IconButton(
            tooltip: '重跑上一次',
            icon: const Icon(Icons.refresh),
            onPressed: _running || _lastKey.isEmpty ? null : _rerun,
          ),
          IconButton(
            tooltip: '清空结果',
            icon: const Icon(Icons.clear_all),
            onPressed: _running || !_hasResult ? null : _clear,
          ),
        ],
      ),
      body: Column(
        children: [
          _header(),
          const Divider(height: 0.6),
          Expanded(child: _results()),
        ],
      ),
    );
  }

  bool get _hasResult => _outcome != null || _issues != null;

  Widget _header() {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_loadingSources)
            const Padding(
              padding: EdgeInsets.all(8),
              child: LinearProgressIndicator(minHeight: 2),
            )
          else if (_loadError != null)
            Row(
              children: [
                Expanded(
                  child: Text(_loadError!, style: TextStyle(color: scheme.error)),
                ),
                TextButton(onPressed: _loadSources, child: const Text('重试')),
              ],
            )
          else
            DropdownButtonFormField<int>(
              // FormField 只在首帧读 initialValue；书源是异步加载的，
              // 用 key 跟随选中值重建，避免下拉框一直显示空。
              key: ValueKey<int>(_sourceId),
              initialValue: _sourceId == 0 ? null : _sourceId,
              isExpanded: true,
              decoration: InputDecoration(
                labelText: _isVideo ? '视频源' : '书源',
                border: const OutlineInputBorder(),
                isDense: true,
              ),
              items: [
                for (final s in _sources)
                  DropdownMenuItem(
                    value: _idOf(s),
                    child: Text(
                      '${s['name'] ?? ''}  ·  ${SourceUtils.domainOf('${s['url'] ?? ''}')}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: _running
                  ? null
                  : (v) => setState(() => _sourceId = v ?? 0),
            ),
          const SizedBox(height: 10),
          TextField(
            controller: _keyword,
            enabled: !_running,
            decoration: InputDecoration(
              labelText: '调试入口',
              hintText: _isVideo
                  ? '关键词 / 作品地址 / play:… / explore:… / 分类::地址'
                  : '关键词 / 书籍地址 / 分类::地址 / ++目录地址 / --正文地址',
              border: const OutlineInputBorder(),
              isDense: true,
            ),
            onSubmitted: (_) => _runDebug(),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: _running || _sourceId == 0 ? null : _runDebug,
                icon: _running && _lastMode == 'debug'
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.play_arrow, size: 18),
                label: const Text('开始调试'),
              ),
              OutlinedButton.icon(
                onPressed: _running || _sourceId == 0 ? null : _runStatic,
                icon: _running && _lastMode == 'static'
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.rule, size: 18),
                label: const Text('静态校验'),
              ),
            ],
          ),
          if (_runError != null) ...[
            const SizedBox(height: 8),
            Text(_runError!, style: TextStyle(color: scheme.error, fontSize: 12)),
          ],
        ],
      ),
    );
  }

  Widget _results() {
    if (_running && !_hasResult) {
      return const Center(child: CircularProgressIndicator());
    }
    if (!_hasResult) return _empty();
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        if (_outcome != null) ...[
          _summaryCard(_outcome!),
          if (_outcome!.captures.isNotEmpty) _capturesSection(_outcome!),
          _logsSection(_outcome!),
        ],
        if (_issues != null) _issuesSection(_issues!),
      ],
    );
  }

  Widget _empty() {
    final scheme = Theme.of(context).colorScheme;
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        Icon(Icons.bug_report_outlined, size: 40, color: scheme.outline),
        const SizedBox(height: 12),
        Center(child: Text(_isVideo ? '选一个视频源，填调试入口后开始调试' : '选一个书源，填调试入口后开始调试')),
        const SizedBox(height: 16),
        Text(
          '入口形态决定从哪一步开始（对齐原版）：\n'
          '· 关键词 → 搜索页 → 详情 → 目录 → 正文\n'
          '· https://… 绝对地址 → 详情页 → 目录 → 正文\n'
          '· 分类::地址 → 发现页 → 详情 → 目录 → 正文\n'
          '· ++地址 → 直接从目录页开始\n'
          '· --地址 → 直接从正文页开始\n\n'
          '结果分两部分：\n'
          '· 调试日志：每一步的开始/完成、耗时、命中情况，错误标红；\n'
          '· 原始返回：各步抓到的响应原文，可点开查看并复制。\n\n'
          '「静态校验」只查字段与规则语法，不联网。',
          style: TextStyle(fontSize: 12, color: scheme.outline, height: 1.6),
        ),
      ],
    );
  }

  Widget _summaryCard(_Outcome outcome) {
    final scheme = Theme.of(context).colorScheme;
    final errors = outcome.logs.where((l) => l.isError).length;
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 4),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  outcome.ok ? Icons.check_circle_outline : Icons.cancel_outlined,
                  size: 18,
                  color: outcome.ok ? Colors.green : scheme.error,
                ),
                const SizedBox(width: 6),
                Text(
                  outcome.ok ? '调试完成' : '调试中断',
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: outcome.ok ? null : scheme.error,
                  ),
                ),
                const Spacer(),
                if (_current != null)
                  Flexible(
                    child: Text(
                      '${_current!['name'] ?? ''}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: scheme.outline),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 16,
              runSpacing: 4,
              children: [
                _metric('入口', _lastKey),
                _metric('总耗时', '${outcome.elapsedMs}ms'),
                _metric('日志', '${outcome.logs.length} 条'),
                _metric('原始返回', '${outcome.captures.length} 步'),
                if (errors > 0) _metric('错误', '$errors', alert: true),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _metric(String label, String value, {bool alert = false}) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('$label ', style: TextStyle(fontSize: 12, color: scheme.outline)),
        Text(
          value,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: alert ? scheme.error : scheme.onSurface,
          ),
        ),
      ],
    );
  }

  // ── 原始返回 ────────────────────────────────────────────

  Widget _capturesSection(_Outcome outcome) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
          child: Row(
            children: [
              Icon(Icons.data_object, size: 16, color: scheme.primary),
              const SizedBox(width: 6),
              const Text('原始返回', style: TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(width: 6),
              Text(
                '(${outcome.captures.length})',
                style: TextStyle(fontSize: 12, color: scheme.outline),
              ),
              const Spacer(),
              Text(
                '点开看响应原文',
                style: TextStyle(fontSize: 11, color: scheme.outline),
              ),
            ],
          ),
        ),
        for (final capture in outcome.captures)
          Card(
            margin: const EdgeInsets.fromLTRB(12, 2, 12, 2),
            child: ListTile(
              dense: true,
              leading: Icon(_stepIcon(capture.step), size: 20),
              title: Text(
                capture.label.isEmpty ? capture.step : capture.label,
                style: const TextStyle(fontSize: 13),
              ),
              subtitle: Text(
                'HTTP ${capture.statusCode} · ${_fmtSize(capture.body.length)}'
                ' · ${capture.elapsedMs}ms\n${capture.url}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11, color: scheme.outline),
              ),
              trailing: const Icon(Icons.chevron_right, size: 18),
              onTap: () => _openRaw(capture),
            ),
          ),
      ],
    );
  }

  Future<void> _openRaw(_Capture capture) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => SourceDebugRawPage(
          title: capture.label.isEmpty ? capture.step : capture.label,
          body: capture.body,
          url: capture.url,
          statusCode: capture.statusCode,
          elapsedMs: capture.elapsedMs,
        ),
      ),
    );
  }

  IconData _stepIcon(String step) => switch (step) {
        'search' => Icons.search,
        'explore' => Icons.explore_outlined,
        'info' => Icons.info_outline,
        'toc' => Icons.list_alt,
        'content' => Icons.article_outlined,
        _ => Icons.description_outlined,
      };

  // ── 日志 ────────────────────────────────────────────────

  Widget _logsSection(_Outcome outcome) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 8, 4),
          child: Row(
            children: [
              Icon(Icons.terminal, size: 16, color: scheme.primary),
              const SizedBox(width: 6),
              const Text('调试日志', style: TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(width: 6),
              Text(
                '(${outcome.logs.length})',
                style: TextStyle(fontSize: 12, color: scheme.outline),
              ),
              const Spacer(),
              TextButton.icon(
                onPressed: outcome.logs.isEmpty
                    ? null
                    : () => _copyLogs(outcome.logs),
                icon: const Icon(Icons.copy_all_outlined, size: 16),
                label: const Text('复制'),
              ),
            ],
          ),
        ),
        Container(
          margin: const EdgeInsets.fromLTRB(12, 0, 12, 4),
          padding: const EdgeInsets.symmetric(vertical: 4),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final log in outcome.logs) _logRow(log),
            ],
          ),
        ),
      ],
    );
  }

  Widget _logRow(_DebugLog log) {
    final scheme = Theme.of(context).colorScheme;
    final color = log.isError ? scheme.error : scheme.onSurface;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _fmtTime(log.timeMs),
            style: TextStyle(
              fontSize: 11,
              fontFamily: 'monospace',
              color: scheme.outline,
            ),
          ),
          const SizedBox(width: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
            decoration: BoxDecoration(
              color: log.isError
                  ? scheme.errorContainer
                  : scheme.secondaryContainer,
              borderRadius: BorderRadius.circular(3),
            ),
            child: Text(
              log.stage,
              style: TextStyle(
                fontSize: 10,
                color: log.isError
                    ? scheme.onErrorContainer
                    : scheme.onSecondaryContainer,
              ),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: SelectableText(
              log.message,
              style: TextStyle(fontSize: 12.5, color: color, height: 1.35),
            ),
          ),
          if (log.elapsedMs != null)
            Padding(
              padding: const EdgeInsets.only(left: 6),
              child: Text(
                '${log.elapsedMs}ms',
                style: TextStyle(fontSize: 11, color: scheme.outline),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _copyLogs(List<_DebugLog> logs) async {
    final text = [
      for (final log in logs)
        '${_fmtTime(log.timeMs)} [${log.stage}] ${log.message}'
            '${log.elapsedMs == null ? '' : ' (${log.elapsedMs}ms)'}',
    ].join('\n');
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(const SnackBar(content: Text('日志已复制')));
  }

  // ── 静态校验 ────────────────────────────────────────────

  Widget _issuesSection(List<Map<String, dynamic>> results) {
    final scheme = Theme.of(context).colorScheme;
    final rows = <(String, String, String)>[];
    for (final r in results) {
      final issues = (r['issues'] as List?) ?? const [];
      for (final raw in issues) {
        if (raw is! Map) continue;
        rows.add((
          '${raw['level'] ?? 'info'}',
          '${raw['field'] ?? ''}',
          '${raw['message'] ?? ''}',
        ));
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 4),
          child: Row(
            children: [
              Icon(Icons.rule, size: 16, color: scheme.primary),
              const SizedBox(width: 6),
              const Text('静态校验', style: TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(width: 6),
              Text(
                rows.isEmpty ? '通过' : '${rows.length} 项',
                style: TextStyle(fontSize: 12, color: scheme.outline),
              ),
            ],
          ),
        ),
        if (rows.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(
              '字段与规则语法没有发现问题（未联网）',
              style: TextStyle(fontSize: 12, color: scheme.outline),
            ),
          )
        else
          for (final row in rows)
            Container(
              margin: const EdgeInsets.fromLTRB(16, 2, 16, 2),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                border: Border(
                  left: BorderSide(
                    color: row.$1 == 'error' ? scheme.error : Colors.orange,
                    width: 3,
                  ),
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (row.$2.isNotEmpty) ...[
                    Text(
                      row.$2,
                      style: TextStyle(
                        fontSize: 11,
                        fontFamily: 'monospace',
                        color: scheme.outline,
                      ),
                    ),
                    const SizedBox(width: 8),
                  ],
                  Expanded(
                    child: Text(row.$3, style: const TextStyle(fontSize: 12.5)),
                  ),
                ],
              ),
            ),
      ],
    );
  }

  // ── 执行 ────────────────────────────────────────────────

  void _clear() {
    setState(() {
      _outcome = null;
      _issues = null;
      _runError = null;
      _lastKey = '';
    });
  }

  void _rerun() {
    if (_lastMode == 'static') {
      _runStatic();
    } else {
      _runDebug();
    }
  }

  Future<void> _runDebug() async {
    if (_running || _sourceId == 0) return;
    final key = _keyword.text.trim();
    if (key.isEmpty) {
      setState(() => _runError = '请填写调试入口');
      return;
    }
    setState(() {
      _running = true;
      _runError = null;
      _lastMode = 'debug';
      _lastKey = key;
      _outcome = null;
      _issues = null;
    });
    try {
      final json = _isVideo
          ? await SourceAdminApi.debugRun('video', _currentUrl, key)
          : await SourceApi.debugRun(_sourceId, key);
      if (!mounted) return;
      setState(() {
        _outcome = _parseOutcome(json);
        _running = false;
      });
    } on LegadoError catch (e) {
      if (!mounted) return;
      setState(() {
        _runError = '${e.code}: ${e.message}';
        _running = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _runError = '$e';
        _running = false;
      });
    }
  }

  Future<void> _runStatic() async {
    if (_running || _sourceId == 0) return;
    setState(() {
      _running = true;
      _runError = null;
      _lastMode = 'static';
      _lastKey = _keyword.text.trim();
      _issues = null;
      _outcome = null;
    });
    try {
      final issues = _isVideo
          ? await _validateVideo()
          : await SourceApi.validate([_sourceId]);
      if (!mounted) return;
      setState(() {
        _issues = issues;
        _running = false;
      });
    } on LegadoError catch (e) {
      if (!mounted) return;
      setState(() {
        _runError = '${e.code}: ${e.message}';
        _running = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _runError = '$e';
        _running = false;
      });
    }
  }

  Future<List<Map<String, dynamic>>> _validateVideo() async {
    final url = _currentUrl;
    if (url.isEmpty) return const [];
    final result = await VideoApi.validateSource(await VideoApi.getSource(url));
    final errors = (result['errors'] as List?) ?? const [];
    return [
      if (result['ok'] != true)
        for (final err in errors)
          {'level': 'error', 'field': 'rules', 'message': '$err'},
    ];
  }

  _Outcome _parseOutcome(Map<String, dynamic> json) {
    final logs = <_DebugLog>[];
    for (final raw in (json['entries'] as List?) ?? const []) {
      if (raw is! Map) continue;
      logs.add(_DebugLog(
        level: '${raw['level'] ?? 'info'}',
        stage: '${raw['stage'] ?? ''}',
        message: '${raw['message'] ?? ''}',
        timeMs: (raw['timeMs'] as num?)?.toInt() ?? 0,
        elapsedMs: (raw['elapsedMs'] as num?)?.toInt(),
      ));
    }
    final captures = <_Capture>[];
    for (final raw in (json['captures'] as List?) ?? const []) {
      if (raw is! Map) continue;
      captures.add(_Capture(
        step: '${raw['step'] ?? ''}',
        label: '${raw['label'] ?? ''}',
        url: '${raw['url'] ?? ''}',
        statusCode: (raw['statusCode'] as num?)?.toInt() ?? 0,
        body: '${raw['body'] ?? ''}',
        elapsedMs: (raw['elapsedMs'] as num?)?.toInt() ?? 0,
      ));
    }
    return _Outcome(
      ok: json['ok'] == true,
      elapsedMs: (json['elapsedMs'] as num?)?.toInt() ?? 0,
      logs: logs,
      captures: captures,
    );
  }

  /// `[mm:ss.SSS]`，与原版 `Debug.debugTimeFormat` 一致。
  String _fmtTime(int ms) {
    String two(int v) => v.toString().padLeft(2, '0');
    final minutes = ms ~/ 60000;
    final seconds = (ms % 60000) ~/ 1000;
    final millis = ms % 1000;
    return '[${two(minutes)}:${two(seconds)}.${millis.toString().padLeft(3, '0')}]';
  }

  String _fmtSize(int chars) =>
      chars < 1024 ? '$chars 字' : '${(chars / 1024).toStringAsFixed(1)} K 字';
}
