/// 本地曲库共用的小组件：封面、曲目行、时长/格式文案。
///
/// 抽出来的原因很实际：曲库页、专辑页、艺术家页都要画同一套「本地封面 +
/// 曲目行」，各写一份迟早长歪（尺寸、选中色、时长格式各不相同）。
library;

import 'package:flutter/material.dart';

import '../library/local_track.dart';
import 'adaptive.dart';
import 'brand_mark.dart';
import 'source_image.dart';
import 'touch_feedback.dart';

/// 本地封面：读盘渲染，缺失/损坏一律退回占位图标。
///
/// 只认**文件路径**（曲库把内嵌封面落地到 `library\covers\`），不碰网络。
class LocalCover extends StatelessWidget {
  const LocalCover({
    super.key,
    required this.path,
    required this.size,
    this.circular = false,
    this.radius = 10,
  });

  final String path;
  final double size;
  final bool circular;

  /// 非圆形时的圆角；圆形时忽略。
  final double radius;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final br = BorderRadius.circular(circular ? size / 2 : radius);
    Widget fallback = circular
        ? Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest,
              borderRadius: br,
            ),
            child: Icon(
              Icons.person_rounded,
              size: size * 0.45,
              color: scheme.onSurfaceVariant,
            ),
          )
        : ClipRRect(
            borderRadius: br,
            child: BrandMark(size: size),
          );
    if (path.isEmpty) return fallback;
    return ClipRRect(
      borderRadius: br,
      child: sourceImage(
        path,
        width: size,
        height: size,
        fit: BoxFit.cover,
        placeholder: fallback,
        errorBuilder: (_, __, ___) => fallback,
      ),
    );
  }
}

/// 本地曲目行：曲库页、专辑页、艺术家页共用。
///
/// `indexLabel` 给了就显示序号（专辑按音轨号，其他按列表序号）；不给就显示封面。
class LocalTrackTile extends StatelessWidget {
  const LocalTrackTile({
    super.key,
    required this.track,
    required this.playing,
    required this.onTap,
    this.indexLabel,
    this.showAlbum = true,
    this.showCover = false,
    this.dense = true,
    this.onMenu,
    this.onLongPress,
    this.contextMenuBuilder,
    this.checked,
    this.playCount = 0,
    this.note,
  });

  final LocalTrack track;
  final bool playing;
  final VoidCallback onTap;
  final String? indexLabel;
  final bool showAlbum;
  final bool showCover;
  final bool dense;

  /// 多选模式下传 true/false，leading 换成勾选框；为 null（默认）时保持原样。
  /// 勾选框的点击等同于点整行，避免「点了框没反应、点了行才选中」的错位感。
  final bool? checked;

  /// 行尾「⋯」：打开曲目菜单（添加到歌单等）。为空则不画按钮，
  /// 歌单页这类「行尾已经有操作」的场景就不重复放。
  final VoidCallback? onMenu;

  /// 长按整行（续86：曲库多选入口；歌单页不传则保持原行为）。
  final VoidCallback? onLongPress;

  /// 桌面右键菜单构建器；为空时右键不弹菜单。手机端透传，不影响长按。
  final List<ContextMenuItem> Function(BuildContext context)? contextMenuBuilder;

  /// 播放次数（S1.7）：>0 时在副标题末尾加「听过 N 次」，0 不占地方。
  /// 放在**文字**里而不是行尾控件：尾部放 Row 会丢图（红线 27/32）。
  final int playCount;

  /// 副标题末尾的附加说明（「最近」页签传「今天 21:12」这类相对时间）。
  final String? note;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // 列表行只保留最必要的「歌手 | 专辑 / 备注」；
    // 码率、格式、时长、播放次数这类小字不再堆在副标题里。
    final sub = [
      if (track.artistText.isNotEmpty) track.artistText,
      if (showAlbum && track.album.isNotEmpty) track.album,
      if (note != null && note!.isNotEmpty) note!,
    ].join(' | ');
    final tapWithFeedback = TouchFeedback.onTap(onTap);
    Widget? leading;
    if (checked != null) {
      leading = SizedBox(
        width: 40,
        child: Checkbox(
          value: checked,
          onChanged: (_) => tapWithFeedback?.call(),
          visualDensity: VisualDensity.compact,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
      );
    } else if (showCover) {
      leading = LocalCover(path: track.coverPath, size: 44);
    } else if (indexLabel != null) {
      leading = SizedBox(
        width: 32,
        child: Center(
          child: Text(indexLabel!,
              style: TextStyle(
                fontSize: 13,
                color: playing ? scheme.onPrimaryContainer : scheme.onSurfaceVariant,
                fontFeatures: const [FontFeature.tabularFigures()],
              )),
        ),
      );
    }
    final tile = ListTile(
      dense: dense,
      selected: playing,
      selectedTileColor: scheme.secondaryContainer,
      // 选中底色跟随圆角，不再铺成一整条贴边直角矩形。
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      // 列表页统一由外层给 16dp 页边距（与标题、搜索框、卡片对齐），
      // 行内不再额外缩进，选中圆角底色正好与页面栅格齐平。
      contentPadding: EdgeInsets.zero,
      leading: leading,
      title: Text(
        track.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontWeight: playing ? FontWeight.w700 : FontWeight.w500,
          color: playing ? scheme.onSecondaryContainer : null,
        ),
      ),
      subtitle: sub.isEmpty
          ? null
          : Text(
              sub,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                color: playing
                    ? scheme.onSecondaryContainer.withValues(alpha: 0.78)
                    : scheme.onSurfaceVariant,
              ),
            ),
      // 尾部只能放**一个**控件，而且不要用 IconButton：release 下
      // `ListTile.trailing` 里放 `Row(时长 + ⋯)` 只有第一个孩子会画出来，
      // 换成单个 IconButton 也不出图（S1.4.1 整窗取证才发现，以前抓图被裁、
      // 一直以为是「被挡住」）。用 InkResponse + 裸 Icon 才稳定。
      trailing: onMenu == null
          ? null
          : InkResponse(
              onTap: TouchFeedback.onTap(onMenu),
              radius: 20,
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Icon(
                  Icons.more_vert_rounded,
                  size: 20,
                  color: playing
                      ? scheme.onSecondaryContainer
                      : scheme.onSurfaceVariant,
                ),
              ),
            ),
      onTap: tapWithFeedback,
      enableFeedback: false,
      onLongPress: onLongPress == null
          ? null
          : () {
              TouchFeedback.fire(TouchHaptic.heavy);
              onLongPress!();
            },
    );
    final builder = contextMenuBuilder;
    if (builder == null) return tile;
    return AdaptiveContextMenuRegion(
      menuBuilder: builder,
      child: tile,
    );
  }
}

/// 时长文案：未知显示 `--:--`。
String localDuration(int ms) {
  if (ms <= 0) return '--:--';
  final total = (ms / 1000).round();
  final m = total ~/ 60;
  final s = total % 60;
  return '$m:${s.toString().padLeft(2, '0')}';
}

/// 尾部小字：格式 + 码率（拿不到码率就只给格式）。
String localFormatOf(LocalTrack t) {
  final ext = t.extension.replaceFirst('.', '').toUpperCase();
  if (t.bitrate <= 0) return ext;
  final kbps = (t.bitrate / 1000).round();
  return '$ext $kbps kbps';
}

/// 曲目总时长（页头「N 首 · 1 小时 12 分」用）。
///
/// 不足 1 分钟给「XX 秒」：本地曲库常被拿来试听/放短样本，四舍五入成「0 分钟」
/// 看着像算错了。
String localTotalDuration(Iterable<LocalTrack> tracks) {
  final ms = tracks.fold<int>(0, (a, t) => a + t.durationMs);
  if (ms <= 0) return '';
  if (ms < 60000) return '${(ms / 1000).round()} 秒';
  final min = (ms / 60000).round();
  if (min < 60) return '$min 分钟';
  return '${min ~/ 60} 小时 ${min % 60} 分';
}

