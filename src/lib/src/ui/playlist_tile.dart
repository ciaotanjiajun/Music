/// 本地自建歌单的一行。
///
/// 从 `local_library_page.dart` 抽出来的：这一行现在承载三件事——封面、
/// 「N 首」、以及**有几首暂时打不开**。最后一项是用户真正会追问的信息
/// （移动了目录、删了文件），以前和「N 首」同样颜色，扫一眼分不出异常。
///
/// 抽成独立文件的第二个理由和歌词那行一样：`local_library_page.dart` 拖着
/// 播放器与平台插件，`flutter test` 进不来（红线 65）；只有这个纯视觉组件
/// 可以单独断言。
library;

import 'package:flutter/material.dart';

import 'local_widgets.dart';
import 'touch_feedback.dart';

class PlaylistTile extends StatelessWidget {
  const PlaylistTile({
    super.key,
    required this.name,
    required this.count,
    required this.onTap,
    this.missing = 0,
    this.coverPath = '',
    this.onMenu,
    this.menuTooltip = '歌单操作',
  });

  final String name;

  /// 歌单里的曲目总数（含暂时不可用的）。
  final int count;

  /// 其中路径已失效的条数；> 0 时用 error 色标出来。
  final int missing;

  /// 首曲封面（本地文件路径）；空串或读不到就走占位图标。
  final String coverPath;

  final VoidCallback onTap;

  /// 行尾「⋯」。为空时不画按钮、退回 chevron（详情页这类没有行内操作的场景）。
  final VoidCallback? onMenu;

  final String menuTooltip;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // 尾部只放**一个**控件，且不能用 IconButton / Row（红线 27/32：release 下
    // 只画第一个孩子）。这里沿用曲目行的 InkResponse + 裸 Icon。
    final Widget trailing = onMenu == null
        ? Icon(Icons.chevron_right_rounded, color: scheme.onSurfaceVariant)
        : Tooltip(
            message: menuTooltip,
            child: InkResponse(
              onTap: TouchFeedback.onTap(onMenu),
              radius: 20,
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Icon(Icons.more_vert_rounded,
                    size: 20, color: scheme.onSurfaceVariant),
              ),
            ),
          );

    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 8),
      leading: LocalCover(path: coverPath, size: 48),
      title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text.rich(
        TextSpan(
          children: [
            TextSpan(text: '$count 首'),
            if (missing > 0)
              TextSpan(
                text: ' | $missing 首暂不可用',
                style: TextStyle(color: scheme.error),
              ),
          ],
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
      ),
      trailing: trailing,
      onTap: TouchFeedback.onTap(onTap),
    );
  }
}