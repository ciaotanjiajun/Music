/// 「搜索语法」面板（续84）：本地曲库支持的字段筛选、排除与引号写法。
///
/// 面板里的字段表与示例直接取自 [local_search.dart] 的同一份定义；点任意示例
/// 会把该查询原样填进曲库搜索框，避免「看得见、抄不会」。视觉沿用 MD3 纯色
/// 底部面板（无装饰渐变），正文可滚动，窄屏不溢出。
library;

import 'package:flutter/material.dart';
import 'adaptive.dart';

import '../library/local_search.dart';

/// 打开搜索语法面板；返回用户点中的示例查询（直接关闭返回 null）。
Future<String?> showSearchSyntaxSheet(BuildContext context) {
  return showAdaptiveSheet<String>(
    context: context,
    isScrollControlled: true,
    desktopScrollable: false,
    useSafeArea: true,
    showDragHandle: true,
    builder: (ctx) => SearchSyntaxSheet(
      onPick: (query) => Navigator.of(ctx).pop(query),
      onClose: () => Navigator.of(ctx).pop(),
    ),
  );
}

/// 搜索语法面板本体（可独立测；不依赖 Provider）。
class SearchSyntaxSheet extends StatelessWidget {
  const SearchSyntaxSheet({super.key, this.onPick, this.onClose});

  /// 点击示例时回调（面板外由 [showSearchSyntaxSheet] 负责关闭并返回）。
  final ValueChanged<String>? onPick;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.9,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      color: scheme.primaryContainer,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Icon(Icons.search_rounded,
                        color: scheme.onPrimaryContainer),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text('搜索语法',
                            style: text.titleMedium
                                ?.copyWith(fontWeight: FontWeight.w700)),
                        const SizedBox(height: 3),
                        Text(
                          '在曲库搜索框里按 字段:值 筛选，空格并列，减号排除',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: text.bodySmall
                              ?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHigh,
                          borderRadius: BorderRadius.circular(18),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _tip(context, '字段:值', '只看这个字段，如 歌手:林火'),
                            _tip(context, '空格', '多个条件要同时满足'),
                            _tip(context, '-条件', '排除，如 -格式:mp3'),
                            _tip(context, '"引号"', '值里有空格时包起来'),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),
                      Text('支持的字段',
                          style: text.labelLarge?.copyWith(
                              color: scheme.primary,
                              fontWeight: FontWeight.w700)),
                      const SizedBox(height: 6),
                      _fieldGrid(context),
                      const SizedBox(height: 14),
                      Text('点一下示例即可填入搜索框',
                          style: text.labelLarge?.copyWith(
                              color: scheme.primary,
                              fontWeight: FontWeight.w700)),
                      const SizedBox(height: 6),
                      for (var i = 0; i < kLocalSearchExamples.length; i++) ...[
                        if (i > 0) const SizedBox(height: 8),
                        _exampleTile(context, kLocalSearchExamples[i]),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: TextButton(
                  onPressed: onClose,
                  child: const Text('关闭'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _tip(BuildContext context, String label, String body) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 66,
            child: Text(
              label,
              style: text.labelMedium?.copyWith(
                color: scheme.primary,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              body,
              style: text.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _fieldGrid(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final twoCols = constraints.maxWidth >= 520;
      const gap = 10.0;
      final width =
          twoCols ? (constraints.maxWidth - gap) / 2 : constraints.maxWidth;
      return Wrap(
        spacing: gap,
        runSpacing: 10,
        children: [
          for (final doc in kLocalSearchFieldDocs)
            SizedBox(width: width, child: _fieldItem(context, doc)),
        ],
      );
    });
  }

  Widget _fieldItem(BuildContext context, LocalSearchFieldDoc doc) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 46,
          child: Text(
            localSearchFieldLabel(doc.field),
            style: text.labelMedium?.copyWith(
              color: scheme.primary,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                doc.aliases,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: text.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 1),
              Text(
                doc.description,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: text.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                  height: 1.3,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _exampleTile(BuildContext context, LocalSearchExample example) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => onPick?.call(example.query),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      example.query,
                      style: text.titleSmall
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      example.note,
                      style: text.bodySmall
                          ?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Text(
                '填入',
                style: text.labelLarge?.copyWith(
                  color: scheme.primary,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}