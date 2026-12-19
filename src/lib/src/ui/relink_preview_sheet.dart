/// 批量重新定位的「应用前预览」对话框（续52 从 `local_playlist_page.dart` 抽出）。
///
/// 为什么单独成文件：这段 UI 以前埋在歌单页里，而歌单页 import 了播放器与平台插件，
/// widget test 一碰就会拖进整个在线侧（红线 65），于是**批量操作唯一的确认环节没有测试**。
/// 抽出来之后它只依赖 Flutter + 纯 Dart 模型：不读磁盘、不认识播放器，大小由调用方
/// 先量好传进来（`newSizeBytes`），这里只负责「把三条信息摆在用户眼前」。
///
/// 三条信息的取舍（沿用续49/续50 的结论）：
/// - 原文件名：用户认得出的标识；
/// - 新目录 + 新文件大小：配错专辑时，目录这一行立刻能看出来；
/// - 记录（旧大小 · 时长）：只在有快照时出现；差超过 5% 转 error 色并写明差多少。
///   不自动拒绝——重编码会让大小合理变化，最终决定权在人。
library;

import 'package:flutter/material.dart';

import '../library/local_playlist.dart';
import '../library/relink_flow.dart';

// 续53：`RelinkPreviewItem` 移到 `library\relink_flow.dart`——流程层和界面层
// 共用同一个数据结构，避免「预览里显示的」和「实际落库的」是两份东西。

/// 人类可读的大小。0 或负数一律「读不到大小」——不显示 `0 KB` 骗人。
String formatBytes(int bytes) {
  if (bytes <= 0) return '读不到大小';
  if (bytes >= 1024 * 1024) return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  return '${(bytes / 1024).round()} KB';
}

/// 毫秒 → `m:ss`；非正数返回空串（调用方据此省掉分隔符）。
String formatDuration(int ms) {
  if (ms <= 0) return '';
  final total = (ms / 1000).round();
  final m = total ~/ 60;
  final s = total % 60;
  return '$m:${s.toString().padLeft(2, '0')}';
}

/// 预览本体。放进任何 `MaterialApp` 都能独立渲染（测试与真机同一棵树）。
class RelinkPreviewSheet extends StatelessWidget {
  const RelinkPreviewSheet({super.key, required this.entries});

  final List<RelinkPreviewItem> entries;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text('确认重新定位 ${entries.length} 首'),
      content: SizedBox(
        width: 520,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 380),
          child: ListView.separated(
            shrinkWrap: true,
            itemCount: entries.length,
            separatorBuilder: (_, __) => const SizedBox(height: 12),
            itemBuilder: (_, i) => _row(scheme, entries[i]),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: Text('应用 ${entries.length} 条'),
        ),
      ],
    );
  }

  Widget _row(ColorScheme scheme, RelinkPreviewItem e) {
    final snap = e.snapshot;
    final delta = snapshotSizeDeltaPercent(snap, e.newSizeBytes);
    final warn = delta != null && delta > 5;
    final dur = snap == null ? '' : formatDuration(snap.durationMs);
    final recorded = snap == null
        ? ''
        : '记录：${formatBytes(snap.sizeBytes)}${dur.isEmpty ? '' : ' | $dur'}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          playlistFileName(e.oldPath),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        Text(
          '→ ${playlistParentDir(e.newPath)} | ${formatBytes(e.newSizeBytes)}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
        ),
        if (recorded.isNotEmpty || warn)
          Text(
            warn ? '$recorded | 与记录相差 $delta%，请确认' : recorded,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              color: warn ? scheme.error : scheme.onSurfaceVariant,
            ),
          ),
      ],
    );
  }
}

/// 弹出预览，返回用户是否确认（点返回/点外面关闭按「没确认」处理）。
Future<bool?> showRelinkPreview(
  BuildContext context,
  List<RelinkPreviewItem> entries,
) =>
    showDialog<bool>(
      context: context,
      builder: (_) => RelinkPreviewSheet(entries: entries),
    );