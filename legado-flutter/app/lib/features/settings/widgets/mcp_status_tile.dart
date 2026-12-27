import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../settings_api.dart';
import '../settings_store.dart';

/// MCP 服务状态行：展示连接地址、Bearer 令牌与工具数，并可轮换令牌。
///
/// 与 [ProxyStatusTile] 一样按「影响状态的设置项」签名触发刷新，避免设置页
/// 改字号之类的重建把每次都变成一次 RPC。内核在设置落库后异步启停服务，
/// 因此签名变化后会补一次延时刷新，确保拿到真正启动后的端口与令牌。
class McpStatusTile extends StatefulWidget {
  const McpStatusTile({super.key, required this.store});

  final SettingsStore store;

  @override
  State<McpStatusTile> createState() => _McpStatusTileState();
}

class _McpStatusTileState extends State<McpStatusTile> {
  Map<String, dynamic>? _status;
  String? _signature;
  bool _scheduled = false;
  Timer? _retry;

  String get _signatureNow {
    final values = widget.store.values;
    return '${values['mcp.enabled']}|${values['mcp.port']}|${values['mcp.token']}';
  }

  @override
  void initState() {
    super.initState();
    _signature = _signatureNow;
  }

  @override
  void dispose() {
    _retry?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_signature != _signatureNow) {
      _signature = _signatureNow;
      _scheduleRefresh();
    }
    final enabled = widget.store.values['mcp.enabled'] == 'true';
    if (!enabled) return const SizedBox.shrink();

    final scheme = Theme.of(context).colorScheme;
    final status = _status;
    final running = status?['running'] == true;
    final url = '${status?['url'] ?? ''}';
    final token = '${status?['token'] ?? ''}';
    final toolCount = status?['toolCount'];
    final error = status?['error'] as String?;

    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                running ? Icons.circle : Icons.circle_outlined,
                size: 10,
                color: running ? Colors.green : scheme.outline,
              ),
              const SizedBox(width: 6),
              Text(
                running ? 'MCP 服务已启动' : 'MCP 服务未启动',
                style: const TextStyle(fontSize: 12),
              ),
              const Spacer(),
              if (running)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: '重新生成访问令牌',
                  icon: const Icon(Icons.refresh, size: 18),
                  onPressed: () => widget.store.setValue('mcp.token', ''),
                ),
            ],
          ),
          if (running) ...[
            const SizedBox(height: 4),
            _copyableLine(context, '地址', url),
            if (token.isNotEmpty) ...[
              const SizedBox(height: 2),
              _copyableLine(context, 'Bearer', token),
            ],
            const SizedBox(height: 2),
            _line(context, '工具', '$toolCount 个'),
            const SizedBox(height: 6),
            Text(
              '仅监听本机回环地址。客户端配置 URL 与 Authorization: Bearer <令牌>，'
              '即可调用书源、缓存、朗读、设置等工具。',
              style: TextStyle(fontSize: 11, color: scheme.outline),
            ),
          ],
          if (error != null && error.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              '启动失败：$error',
              style: TextStyle(fontSize: 11, color: scheme.error),
            ),
          ],
        ],
      ),
    );
  }

  Widget _line(BuildContext context, String label, String value) {
    final scheme = Theme.of(context).colorScheme;
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: '$label  ',
            style: TextStyle(fontSize: 12, color: scheme.outline),
          ),
          TextSpan(text: value, style: const TextStyle(fontSize: 12)),
        ],
      ),
    );
  }

  Widget _copyableLine(BuildContext context, String label, String value) {
    return Row(
      children: [
        Expanded(
          child: GestureDetector(
            onTap: () {
              Clipboard.setData(ClipboardData(text: value));
              ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                SnackBar(content: Text('已复制$label')),
              );
            },
            child: _line(context, label, value),
          ),
        ),
        IconButton(
          visualDensity: VisualDensity.compact,
          tooltip: '复制$label',
          icon: const Icon(Icons.copy, size: 15),
          onPressed: () {
            Clipboard.setData(ClipboardData(text: value));
            ScaffoldMessenger.maybeOf(context)?.showSnackBar(
              SnackBar(content: Text('已复制$label')),
            );
          },
        ),
      ],
    );
  }

  void _scheduleRefresh() {
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted) return;
      _refresh();
      // 内核启停是异步的，等设置防抖落库后再补一次。
      _retry?.cancel();
      _retry = Timer(SettingsStore.debounce + const Duration(milliseconds: 250),
          () {
        if (mounted) _refresh();
      });
    });
  }

  Future<void> _refresh() async {
    try {
      final status = await SettingsApi.fetchMcpStatus();
      if (!mounted) return;
      setState(() => _status = status);
    } catch (_) {
      // 状态行拿不到不影响开关本身。
    }
  }
}
