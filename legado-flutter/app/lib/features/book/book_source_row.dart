import 'package:flutter/material.dart';

/// 来源名解析：实时书源名 → 入库快照 `originName` → 书源地址兜底。
///
/// 书源被删除后查不到实时名，但入库快照还在（原版就是靠这个快照显示的），
/// 所以不能只用实时值；两者都空时退回地址，至少还能看出是哪一源。
String resolveSourceLabel({
  required String url,
  String? liveName,
  String? storedName,
}) {
  final live = (liveName ?? '').trim();
  if (live.isNotEmpty) return live;
  final stored = (storedName ?? '').trim();
  if (stored.isNotEmpty) return stored;
  return url.trim();
}

/// 详情页的「来源」行（对齐原版 `activity_book_info.xml` 的
/// `tv_origin` + `tv_change_source`：左侧书源名可点、右侧一个「换源」小按钮）。
///
/// 纯展示组件：名字由调用方解析好，两个动作也都由调用方决定能不能点 ——
/// 本地书没有书源、书源被删后也无处可跳，这两种情况传 `null`，组件不猜。
class BookSourceRow extends StatelessWidget {
  const BookSourceRow({
    super.key,
    required this.label,
    this.onOpenSource,
    this.onChangeSource,
    this.hint,
  });

  /// 已解析好的来源名：实时书源名优先，取不到时回落到入库快照 `originName`。
  final String label;

  /// 点来源名跳书源编辑页；`null` 表示不可跳（本地书 / 书源已被删除）。
  final VoidCallback? onOpenSource;

  /// 右侧「换源」；`null` 表示不显示该按钮（本地书 core 明确不支持换源）。
  final VoidCallback? onChangeSource;

  /// 次级说明，例如「书源已删除」。
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final canOpen = onOpenSource != null;

    final labelText = Text(
      '来源：$label',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 13,
        color: canOpen ? scheme.primary : scheme.onSurfaceVariant,
      ),
    );

    return Row(
      children: [
        Icon(Icons.public, size: 16, color: scheme.onSurfaceVariant),
        const SizedBox(width: 6),
        Expanded(
          child: canOpen
              ? InkWell(
                  onTap: onOpenSource,
                  borderRadius: BorderRadius.circular(4),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      children: [
                        Flexible(child: labelText),
                        const SizedBox(width: 2),
                        Icon(
                          Icons.chevron_right,
                          size: 16,
                          color: scheme.primary,
                        ),
                      ],
                    ),
                  ),
                )
              : labelText,
        ),
        if (hint != null) ...[
          const SizedBox(width: 6),
          Text(hint!, style: TextStyle(fontSize: 11, color: scheme.outline)),
        ],
        if (onChangeSource != null) ...[
          const SizedBox(width: 8),
          _ChangeSourceChip(onTap: onChangeSource!),
        ],
      ],
    );
  }
}

class _ChangeSourceChip extends StatelessWidget {
  const _ChangeSourceChip({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(4),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: scheme.secondaryContainer,
          borderRadius: BorderRadius.circular(4),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.swap_horiz, size: 14, color: scheme.onSecondaryContainer),
            const SizedBox(width: 2),
            Text(
              '换源',
              style: TextStyle(
                fontSize: 11,
                color: scheme.onSecondaryContainer,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
