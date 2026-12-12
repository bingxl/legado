import 'package:flutter/material.dart';

import '../settings_api.dart';
import '../settings_store.dart';

/// 代理状态行：把「内核检测到什么」与「现在实际走哪」摊开给用户看。
///
/// 为什么值得单独一块：代理不生效最典型的两个原因——「系统里其实没开代理」
/// 与「地址填错了解析不出来」——从界面上都看不出区别，用户只能去翻日志。
/// 这里两行字直接把根因摆出来。
class ProxyStatusTile extends StatefulWidget {
  const ProxyStatusTile({super.key, required this.store});

  final SettingsStore store;

  @override
  State<ProxyStatusTile> createState() => _ProxyStatusTileState();
}

class _ProxyStatusTileState extends State<ProxyStatusTile> {
  Map<String, dynamic>? _status;
  bool _loading = false;

  /// 上次查询时的「影响代理的键」快照。
  String? _signature;
  bool _scheduled = false;

  String get _signatureNow {
    final values = widget.store.values;
    return '${values['network.proxyMode']}|${values['network.proxyUrl']}';
  }

  @override
  Widget build(BuildContext context) {
    // store 任何改动都会重建到这里（字号、主题都算），所以要比对签名：
    // 只有模式或地址变了才重新问内核，否则调一次字号就打一次 RPC。
    if (_signature != _signatureNow) {
      _signature = _signatureNow;
      _scheduleRefresh(detect: false);
    }

    final scheme = Theme.of(context).colorScheme;
    final status = _status;
    final mode = '${status?['mode'] ?? widget.store.values['network.proxyMode'] ?? 'system'}';
    final systemRaw = status?['systemProxy'] as String?;
    final effective = status?['effective'] as String?;
    final manualValid = status?['manualValid'] as bool? ?? true;
    final systemChecked = status?['systemChecked'] as bool? ?? false;

    final systemText = systemRaw ?? (systemChecked ? '未检测到' : '检测中…');

    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 只有「跟随系统」才谈得上系统代理；手动/不使用时代理来源与
                // 系统设置无关，把「未检测到」摆出来只会误导。
                if (mode == 'system') ...[
                  _line(context, '系统代理', systemText),
                  const SizedBox(height: 2),
                ],
                _line(context, '当前生效', effective ?? '直连'),
                if (!manualValid) ...[
                  const SizedBox(height: 4),
                  Text(
                    '代理地址无法解析（需要 host:port），已按直连处理',
                    style: TextStyle(fontSize: 11, color: scheme.error),
                  ),
                ],
              ],
            ),
          ),
          // 只有「跟随系统」需要重新探测：手动模式与不使用代理都不看系统设置。
          if (mode == 'system')
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: '重新检测系统代理',
              onPressed: _loading ? null : () => _refresh(detect: true),
              icon: _loading
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh, size: 18),
            ),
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

  void _scheduleRefresh({required bool detect}) {
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (mounted) _refresh(detect: detect);
    });
  }

  Future<void> _refresh({required bool detect}) async {
    if (_loading) return;
    setState(() => _loading = true);
    try {
      final status = await SettingsApi.fetchSystemProxy(refresh: detect);
      if (!mounted) return;
      setState(() {
        _status = status;
        _loading = false;
      });
    } catch (_) {
      // 状态行拿不到不是致命错误：设置项本身仍然可用，只是少两行提示。
      if (!mounted) return;
      setState(() => _loading = false);
    }
  }
}
