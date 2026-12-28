// 本地搜索历史条（续85，MD3 纯色，无渐变、无新图标）。
//
// 曲库页搜索框为空且有历史时显示：左侧「最近搜索」，中间可横向滚动的官方
// ActionChip 历史词条，右侧官方 TextButton「清空」。组件本身不读 Provider /
// ProfileStore，点击只回调，方便 widget 测试。

import 'package:flutter/material.dart';

/// 最近搜索条的高度（固定单行，避免把曲库页布局撑高）。
const double kLocalSearchHistoryBarHeight = 38;

/// 单条历史词条的最大宽度（超长查询在词条内省略，不撑破窄屏）。
const double kLocalSearchHistoryChipMaxWidth = 220;

class LocalSearchHistoryBar extends StatelessWidget {
  const LocalSearchHistoryBar({
    super.key,
    required this.items,
    required this.onPick,
    required this.onClear,
  });

  final List<String> items;
  final ValueChanged<String> onPick;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: kLocalSearchHistoryBarHeight,
      child: Row(
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 18, right: 8),
            child: Text(
              '最近搜索',
              style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
            ),
          ),
          Expanded(
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(vertical: 4),
              itemCount: items.length,
              separatorBuilder: (_, __) => const SizedBox(width: 6),
              itemBuilder: (context, index) {
                final query = items[index];
                return ConstrainedBox(
                  constraints: const BoxConstraints(
                      maxWidth: kLocalSearchHistoryChipMaxWidth),
                  child: ActionChip(
                    key: ValueKey('local-search-history-chip-$index'),
                    label: Text(
                      query,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: scheme.onSurface),
                    ),
                    onPressed: () => onPick(query),
                    backgroundColor: scheme.surfaceContainerHigh,
                    side: BorderSide.none,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                    labelPadding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 0),
                    padding: EdgeInsets.zero,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    visualDensity:
                        const VisualDensity(horizontal: -2, vertical: -4),
                  ),
                );
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(left: 4, right: 8),
            child: TextButton(
              onPressed: onClear,
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: const Size(0, 30),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                visualDensity: VisualDensity.compact,
              ),
              child: const Text('清空', style: TextStyle(fontSize: 12)),
            ),
          ),
        ],
      ),
    );
  }
}
