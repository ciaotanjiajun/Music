/// 歌单封面面板（续81）：给本地歌单挑一张自定义封面，或恢复默认首曲封面。
///
/// 两个入口共用：曲库页歌单行「⋯」→「歌单封面…」、歌单详情页 AppBar 菜单。
/// 图片会复制到 `<数据根>\library\playlist_covers\`，原图之后移动 / 删除也不影响；
/// 读取与清理规则都在 `library/local_playlist.dart` 里（纯 Dart 可自检）。
library;

import 'package:flutter/material.dart';
import 'adaptive.dart';

import '../framework/platform/file_picker.dart';
import '../framework/platform/platform_facts.dart';
import '../framework/platform/platform_shell.dart';
import '../library/local_playlist.dart';
import '../library/local_playlist_service.dart';
import 'local_widgets.dart';
import 'path_prompt.dart';

/// 封面面板的选择结果：挑图 / 恢复默认。
enum PlaylistCoverAction { pick, clear }

/// 打开歌单封面面板并执行选图 / 恢复默认，结果通过 [onToast] 回报。
Future<void> editPlaylistCover(
  BuildContext context,
  LocalPlaylist playlist, {
  required void Function(String message) onToast,
}) async {
  final svc = LocalPlaylistService.instance;
  final tracks = svc.tracksOf(playlist);
  final firstCover = tracks.isEmpty ? '' : tracks.first.coverPath;
  final current = resolvePlaylistCover(playlist.coverPath, firstCover);
  final hasCustom = playlist.coverPath.trim().isNotEmpty;

  final action = await showPlaylistCoverSheet(
    context,
    name: playlist.name,
    coverPath: current,
    hasCustomCover: hasCustom,
  );
  if (action == null || !context.mounted) return;

  if (action == PlaylistCoverAction.clear) {
    final ok = await svc.clearCover(playlist.id);
    if (!context.mounted) return;
    onToast(ok ? '已恢复默认封面' : '当前没有自定义封面');
    return;
  }

  final picked = await pickPlaylistCoverPath(context);
  if (picked == null || !context.mounted) return;
  final result = await svc.setCoverFromFile(playlist.id, picked);
  if (!context.mounted) return;
  onToast(playlistCoverIssueMessage(result.issue));
}

/// 选一张本地图片：Windows 走系统打开对话框，其它平台退回手输路径。
Future<String?> pickPlaylistCoverPath(BuildContext context) async {
  if (PlatformShell.instance.hasNativeFileDialog) {
    return pickFile(
      title: '选择歌单封面',
      filter: '图片「*.png;*.jpg;*.jpeg;*.webp」',
      pattern: '*.png;*.jpg;*.jpeg;*.webp',
    );
  }
  final home = PlatformFacts.current().homeDir;
  return promptPath(
    context,
    title: '选择歌单封面',
    hint: '/home/you/Pictures/cover.jpg',
    initial: home,
  );
}

/// 打开 MD3 纯色底部面板（无渐变）。
Future<PlaylistCoverAction?> showPlaylistCoverSheet(
  BuildContext context, {
  required String name,
  required String coverPath,
  required bool hasCustomCover,
}) {
  final scheme = Theme.of(context).colorScheme;
  return showAdaptiveSheet<PlaylistCoverAction>(
    context: context,
    isScrollControlled: true,
    desktopScrollable: false,
    backgroundColor: scheme.surfaceContainerHigh,
    builder: (ctx) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(ctx).size.height * 0.88,
        ),
        child: PlaylistCoverPanel(
          name: name,
          coverPath: coverPath,
          hasCustomCover: hasCustomCover,
          onPick: () => Navigator.of(ctx).pop(PlaylistCoverAction.pick),
          onClear: () => Navigator.of(ctx).pop(PlaylistCoverAction.clear),
          onClose: () => Navigator.of(ctx).pop(),
        ),
      ),
    ),
  );
}

/// 纯展示 + 回调的封面面板（不依赖服务，便于 widget 测试与 golden）。
class PlaylistCoverPanel extends StatelessWidget {
  const PlaylistCoverPanel({
    super.key,
    required this.name,
    required this.coverPath,
    required this.hasCustomCover,
    required this.onPick,
    required this.onClear,
    required this.onClose,
  });

  final String name;
  final String coverPath;
  final bool hasCustomCover;
  final VoidCallback onPick;
  final VoidCallback onClear;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final source = hasCustomCover
        ? '正在使用自定义封面'
        : (coverPath.isEmpty ? '还没有封面，默认显示占位图标' : '正在使用首曲封面');
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.image_outlined, size: 24, color: scheme.primary),
              const SizedBox(width: 8),
              const Text(
                '歌单封面',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Align(
            alignment: Alignment.center,
            child: LocalCover(path: coverPath, size: 128, radius: 24),
          ),
          const SizedBox(height: 12),
          Text(
            name,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 4),
          Text(
            source,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 4),
          Text(
            '自定义图片会复制一份到数据目录\n原图之后移动或删除也能正常显示。',
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
                fontSize: 12, height: 1.4, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 18),
          FilledButton.tonalIcon(
            onPressed: onPick,
            icon: const Icon(Icons.image_outlined, size: 18),
            label: Text(hasCustomCover ? '更换图片…' : '选择图片…'),
          ),
          if (hasCustomCover) ...[
            const SizedBox(height: 10),
            OutlinedButton(
              onPressed: onClear,
              child: const Text('恢复默认封面'),
            ),
          ],
          const SizedBox(height: 6),
          TextButton(
            onPressed: onClose,
            child: const Text('取消'),
          ),
        ],
      ),
    );
  }
}