import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/bridge/legado_client.dart';
import '../../../core/webview/webview_bridge.dart';
import '../../source/source_login_webview_page.dart';
import '../video_api.dart';

/// 视频源登录面板（对齐书源 [SourceLoginPage] 的交互）。
///
/// - `js` / `request`：填表单 → 点「登录」，内核执行脚本或按 URL 规则发请求；
/// - `page`：打开**内置浏览器**登录（Android 系统 WebView / Windows WebView2），
///   用户手动登录后点「完成」自动回导结构化 cookie（含 HttpOnly）、UA 与
///   localStorage 凭证；面板本身是取消后的落脚点；
/// - `header`：没有 loginUrl，只能粘贴请求头兜底。
///
/// 有内置浏览器时「手动粘贴请求头」默认折叠，避免被误当成唯一入口。
class VideoLoginPage extends StatefulWidget {
  const VideoLoginPage({
    super.key,
    required this.sourceUrl,
    this.sourceName = '',
    this.manual = false,
  });

  final String sourceUrl;
  final String sourceName;

  /// 手动登录入口：直接展示「手动粘贴 Cookie / 请求头」区域，
  /// 不自动弹出内置浏览器。
  final bool manual;

  @override
  State<VideoLoginPage> createState() => _VideoLoginPageState();
}

class _VideoLoginPageState extends State<VideoLoginPage> {
  final Map<String, String> _form = <String, String>{};
  final TextEditingController _headerCtrl = TextEditingController();

  Map<String, dynamic>? _profile;
  bool _loading = true;
  bool _busy = false;
  String? _error;
  String? _message;
  Map<String, dynamic>? _probe;

  /// 是否把「手动粘贴 Cookie / 请求头」置顶并展开。
  late bool _manualView = widget.manual;

  /// `page` 方式是否已经自动打开过内置浏览器（取消后不再自动弹）。
  bool _autoOpened = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _headerCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final profile = await VideoApi.loginProfile(widget.sourceUrl);
      if (!mounted) return;
      _headerCtrl.text = '${profile['header'] ?? ''}';
      setState(() {
        _profile = profile;
        _loading = false;
      });
      final hasForm = ((profile['fields'] as List?) ?? const []).isNotEmpty;
      if (!_autoOpened &&
          !widget.manual &&
          !hasForm &&
          '${profile['kind']}' == 'page' &&
          WebViewBridge.supported) {
        _autoOpened = true;
        await _login();
      }
    } on LegadoError catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _loading = false;
      });
    } catch (e) {
      // bridge 未初始化时 LegadoClient.instance 会抛 StateError，别把红屏丢给用户。
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _run(
    Future<Map<String, dynamic>> Function() action, {
    bool reload = true,
  }) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final result = await action();
      if (!mounted) return;
      final message = '${result['message'] ?? ''}';
      final openUrl = '${result['openUrl'] ?? ''}';
      final opensInApp = openUrl.isNotEmpty && WebViewBridge.supported;
      setState(() {
        _message = message.isEmpty || opensInApp ? null : message;
        _probe = null;
      });
      if (openUrl.isNotEmpty) {
        await _showOpenUrl(openUrl);
      } else {
        _snack(message.isEmpty ? '完成' : message);
      }
      if (reload) await _load();
    } on LegadoError catch (e) {
      _snack('失败：${e.message}');
    } catch (e) {
      _snack('失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _login() =>
      _run(() => VideoApi.login(widget.sourceUrl, _form));

  Future<void> _saveHeader() => _run(
        () => VideoApi.saveLoginHeader(widget.sourceUrl, _headerCtrl.text),
      );

  Future<void> _check() => _run(
        () async {
          final result = await VideoApi.checkLogin(widget.sourceUrl, '');
          if (mounted) setState(() => _probe = result);
          return <String, dynamic>{'message': '${result['detail'] ?? ''}'};
        },
        reload: false,
      );

  Future<void> _clear(bool withForm) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清除登录态'),
        content: Text(
          withForm
              ? '将清除 cookie 与粘贴的请求头，下次抓取会重新要求登录。'
              : '只清除 cookie 与登录回执，保留粘贴的请求头。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('清除'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _run(() async {
      await VideoApi.clearLogin(widget.sourceUrl, withForm);
      return <String, dynamic>{'message': '已清除登录态'};
    });
  }

  Future<void> _showOpenUrl(String url) async {
    if (!mounted) return;

    // 支持内置浏览器的平台（Android / Windows）直接开 WebView 登录：
    // 点「完成」后回导含 HttpOnly 的 cookie、UA 与 localStorage 凭证。
    if (WebViewBridge.supported) {
      final headers = await VideoApi.loginHeaders(widget.sourceUrl);
      if (!mounted) return;
      final name = '${_profile?['sourceName'] ?? ''}'.trim();
      final result = await Navigator.of(context).push<Map<String, dynamic>>(
        MaterialPageRoute(
          fullscreenDialog: true,
          builder: (_) => SourceLoginWebViewPage(
            sourceName: name.isEmpty ? '视频源登录' : name,
            loginUrl: url,
            headers: headers,
            importCookies: (cookie, userAgent, jar) =>
                VideoApi.importWebCookies(
              widget.sourceUrl,
              cookie,
              userAgent,
              jar: jar,
            ),
            importTokens: (tokens) async {
              await VideoApi.importWebTokens(widget.sourceUrl, tokens);
            },
          ),
        ),
      );
      if (!mounted) return;
      if (result != null && result.isNotEmpty) {
        final message = '${result['message'] ?? ''}';
        _snack(message.isEmpty ? '完成' : message);
      }
      return;
    }

    // 宿主没有内置浏览器：退回「复制地址 + 粘贴请求头」。
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('需要网页登录'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('这个视频源只能人工登录。请复制下面的地址，在浏览器里登录，'
                '然后把「网络」面板里的请求头（含 Cookie 那一行）粘贴到本页下方。'),
            const SizedBox(height: 12),
            SelectableText(url, style: const TextStyle(fontSize: 12)),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: url));
              if (ctx.mounted) Navigator.pop(ctx);
              _snack('地址已复制');
            },
            child: const Text('复制地址'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final title = '${_profile?['sourceName'] ?? widget.sourceName}'.trim();
    return Scaffold(
      appBar: AppBar(
        title: Text(title.isEmpty ? '视频源登录' : title),
        actions: [
          if (!_manualView)
            IconButton(
              tooltip: '手动粘贴 Cookie/请求头',
              icon: const Icon(Icons.content_paste_go_outlined),
              onPressed: _busy || _loading
                  ? null
                  : () => setState(() {
                        _manualView = true;
                        _autoOpened = true;
                      }),
            ),
          IconButton(
            tooltip: '检测登录状态',
            icon: const Icon(Icons.health_and_safety_outlined),
            onPressed: _busy || _loading ? null : _check,
          ),
          PopupMenuButton<int>(
            tooltip: '清除',
            onSelected: (v) => _clear(v == 1),
            itemBuilder: (_) => const [
              PopupMenuItem(value: 0, child: Text('清除 cookie（保留请求头）')),
              PopupMenuItem(value: 1, child: Text('清除全部（含请求头）')),
            ],
          ),
        ],
      ),
      body: _body(),
    );
  }

  Widget _body() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    final error = _error;
    if (error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('加载失败：$error', textAlign: TextAlign.center),
            const SizedBox(height: 12),
            FilledButton(onPressed: _load, child: const Text('重试')),
          ],
        ),
      );
    }
    final profile = _profile ?? const <String, dynamic>{};
    final kind = '${profile['kind'] ?? 'header'}';
    final fields = (profile['fields'] as List?) ?? const [];
    final inputFields = fields
        .whereType<Map>()
        .where((f) => '${f['type']}' != 'button')
        .toList();

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
      children: [
        _statusCard(profile, kind),
        if (_manualView) ...[
          const SizedBox(height: 16),
          _headerSection(kind),
        ],
        if (inputFields.isNotEmpty) ...[
          const SizedBox(height: 16),
          const Text('登录表单', style: TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          for (final field in inputFields)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: TextField(
                decoration: InputDecoration(
                  labelText: '${field['name'] ?? ''}',
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
                obscureText: '${field['type']}' == 'password',
                onChanged: (v) => _form['${field['name'] ?? ''}'] = v,
              ),
            ),
        ],
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: _busy ? null : _login,
          icon: _busy
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Icon(kind == 'page' ? Icons.open_in_browser : Icons.login),
          label: Text(
            kind != 'page'
                ? '登录'
                : WebViewBridge.supported
                    ? '打开登录页'
                    : '获取登录地址',
          ),
        ),
        if (_message != null) ...[
          const SizedBox(height: 12),
          _hintCard(_message!),
        ],
        if (_probe != null) ...[
          const SizedBox(height: 12),
          _probeCard(_probe!),
        ],
        if (!_manualView) ...[
          const Divider(height: 32),
          _headerSection(kind),
        ],
      ],
    );
  }

  /// 手动粘贴 Cookie / 请求头：支持整段请求头或裸 Cookie 字符串。
  Widget _headerSection(String kind) {
    final expanded = _manualView || kind == 'header';
    final scheme = Theme.of(context).colorScheme;
    return ExpansionTile(
      initiallyExpanded: expanded,
      key: ValueKey('video-login-header-$expanded'),
      tilePadding: EdgeInsets.zero,
      childrenPadding: EdgeInsets.zero,
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      title: const Text(
        '手动粘贴 Cookie / 请求头',
        style: TextStyle(fontWeight: FontWeight.w600),
      ),
      subtitle: Text(
        _manualView
            ? '直接粘贴 Cookie 或整段 HTTP 请求头即可保存，无需打开登录页'
            : expanded
                ? '该视频源没有配置登录地址，只能从浏览器复制请求头'
                : '兜底方式：手动粘贴 Cookie 或从浏览器复制请求头',
        style: TextStyle(fontSize: 12, color: scheme.outline),
      ),
      children: [
        Text(
          '可直接粘贴 Cookie 字符串（如 a=1; b=2），或从浏览器开发者工具'
          '「网络」面板复制某次请求的整段请求头（含 Cookie 那一行）。'
          'Cookie 会导入登录态，UA / Referer 等其余头也会一并用于抓取。',
          style: TextStyle(fontSize: 12, color: scheme.outline),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _headerCtrl,
          minLines: 4,
          maxLines: 10,
          style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
          decoration: const InputDecoration(
            border: OutlineInputBorder(),
            hintText: 'Cookie: a=1; b=2\nUser-Agent: ...\n\n（也可以只粘贴 a=1; b=2）',
            isDense: true,
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: FilledButton.tonalIcon(
                onPressed: _busy ? null : _saveHeader,
                icon: const Icon(Icons.save_outlined),
                label: const Text('保存 Cookie / 请求头'),
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton(
              onPressed: _busy
                  ? null
                  : () {
                      _headerCtrl.clear();
                      _saveHeader();
                    },
              child: const Text('清空'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _statusCard(Map<String, dynamic> profile, String kind) {
    final scheme = Theme.of(context).colorScheme;
    final hasCookie = profile['hasCookie'] == true;
    final kindLabel = switch (kind) {
      'js' => '脚本登录（loginUrl 带 JS）',
      'request' => '接口登录（loginUrl 是 URL 规则）',
      'page' => WebViewBridge.supported
          ? '网页登录（内置浏览器）'
          : '网页登录（需人工在浏览器完成）',
      _ => '仅支持粘贴请求头',
    };
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  hasCookie ? Icons.lock_outline : Icons.lock_open_outlined,
                  size: 18,
                  color: hasCookie ? scheme.primary : scheme.outline,
                ),
                const SizedBox(width: 8),
                Text(
                  hasCookie ? '已登录' : '未登录',
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: hasCookie ? scheme.primary : scheme.outline,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            _kv('登录方式', kindLabel),
            _kv('视频源地址', '${profile['sourceUrl'] ?? ''}'),
            if ('${profile['cookieMask'] ?? ''}'.isNotEmpty)
              _kv('Cookie', '${profile['cookieMask']}'),
            if ('${profile['info'] ?? ''}'.isNotEmpty)
              _kv('最近回执', '${profile['info']}'),
            if ('${profile['checkJs'] ?? ''}'.isNotEmpty)
              _kv('检测脚本', '已配置 loginCheckJs'),
          ],
        ),
      ),
    );
  }

  Widget _kv(String key, String value) => Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 84,
              child: Text(
                key,
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.outline,
                ),
              ),
            ),
            Expanded(
              child: Text(value, style: const TextStyle(fontSize: 12)),
            ),
          ],
        ),
      );

  Widget _hintCard(String message) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(message, style: const TextStyle(fontSize: 12)),
    );
  }

  Widget _probeCard(Map<String, dynamic> probe) {
    final needLogin = probe['needLogin'] == true;
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: needLogin
            ? scheme.errorContainer.withValues(alpha: 0.5)
            : scheme.primaryContainer.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            needLogin ? '需要登录' : '登录有效',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
          Text(
            'HTTP ${probe['statusCode'] ?? 0} · ${probe['detail'] ?? ''}',
            style: const TextStyle(fontSize: 12),
          ),
        ],
      ),
    );
  }
}
