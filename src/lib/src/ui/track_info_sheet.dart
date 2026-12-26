/// 本地曲目详情面板（续82）：标签 / 音频参数 / 完整路径 + 复制与定位操作。
///
/// 视觉沿用 MD3 纯色底部面板（无装饰渐变）：surfaceContainerHigh 分组卡、
/// 封面 LocalCover、底部固定操作区；内容超出时可滚动，窄屏不溢出。
library;

import 'package:flutter/material.dart';
import 'adaptive.dart';
import 'package:flutter/services.dart';

import '../framework/platform/platform_shell.dart';
import '../library/local_track.dart';
import '../library/track_details.dart';
import 'local_widgets.dart';

/// 打开本地曲目详情面板；[onViewAlbum] / [onViewArtist] 非空时底部多两个跳转按钮。
Future<void> showLocalTrackInfoSheet(
  BuildContext context,
  LocalTrack track, {
  VoidCallback? onViewAlbum,
  VoidCallback? onViewArtist,
}) {
  return showAdaptiveSheet<void>(
    context: context,
    isScrollControlled: true,
    desktopScrollable: false,
    useSafeArea: true,
    showDragHandle: true,
    builder: (_) => TrackInfoPanel(
      track: track,
      onViewAlbum: onViewAlbum,
      onViewArtist: onViewArtist,
    ),
  );
}

/// 本地曲目详情面板本体（可独立测）。
///
/// [onCopyPath] / [onCopyAll] / [onOpenFolder] 返回要显示在按钮上方的提示文案；
/// 默认实现分别写系统剪贴板、写完整信息、调平台文件管理器打开所在目录。
/// 测试注入假实现即可在不碰平台通道的情况下断言点击。
class TrackInfoPanel extends StatefulWidget {
  const TrackInfoPanel({
    super.key,
    required this.track,
    this.onViewAlbum,
    this.onViewArtist,
    this.onCopyPath,
    this.onCopyAll,
    this.onOpenFolder,
  });

  final LocalTrack track;
  final VoidCallback? onViewAlbum;
  final VoidCallback? onViewArtist;
  final Future<String> Function(String text)? onCopyPath;
  final Future<String> Function(String text)? onCopyAll;
  final Future<String> Function(String folder)? onOpenFolder;

  @override
  State<TrackInfoPanel> createState() => _TrackInfoPanelState();
}

class _TrackInfoPanelState extends State<TrackInfoPanel> {
  String? _feedback;

  Future<void> _run(Future<String> Function() task) async {
    String msg;
    try {
      msg = await task();
    } catch (_) {
      msg = '操作失败，请重试';
    }
    if (!mounted) return;
    setState(() => _feedback = msg);
  }

  Future<String> _defaultCopy(String text, String okText) async {
    await Clipboard.setData(ClipboardData(text: text));
    return okText;
  }

  Future<String> _defaultOpenFolder(String folder) async {
    if (folder.trim().isEmpty) return '找不到文件所在目录';
    try {
      final ok = await PlatformShell.instance.openDirectory(folder);
      return ok ? '已打开所在文件夹' : '无法打开所在文件夹';
    } catch (_) {
      return '无法打开所在文件夹';
    }
  }

  Future<void> _copyPath() {
    final t = widget.track.path;
    if (t.trim().isEmpty) {
      setState(() => _feedback = '没有可复制的文件路径');
      return Future.value();
    }
    return _run(() => widget.onCopyPath?.call(t) ??
        _defaultCopy(t, '已复制文件路径'));
  }

  Future<void> _copyAll() {
    return _run(() => widget.onCopyAll?.call(trackInfoPlainText(widget.track)) ??
        _defaultCopy(trackInfoPlainText(widget.track), '已复制完整歌曲信息'));
  }

  Future<void> _openFolder() {
    final folder = widget.track.folder;
    return _run(() => widget.onOpenFolder?.call(folder) ??
        _defaultOpenFolder(folder));
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final track = widget.track;
    final basic = basicTrackInfo(track);
    final file = fileTrackInfo(track);
    final hasNavigation = widget.onViewAlbum != null || widget.onViewArtist != null;

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.92,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  LocalCover(path: track.coverPath, size: 64, radius: 18),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text('歌曲百科',
                            style: text.titleMedium
                                ?.copyWith(fontWeight: FontWeight.w700)),
                        const SizedBox(height: 4),
                        Text(
                          formatInfoText(track.title),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: text.titleSmall
                              ?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${track.artists.isEmpty ? '未知歌手' : track.artists.join(' / ')} | 本地文件',
                          maxLines: 1,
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
                      _section(context, '基本信息', basic),
                      const SizedBox(height: 10),
                      _section(context, '音频与文件', file),
                      const SizedBox(height: 10),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHigh,
                          borderRadius: BorderRadius.circular(18),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('文件路径',
                                style: text.labelLarge?.copyWith(
                                    color: scheme.primary,
                                    fontWeight: FontWeight.w700)),
                            const SizedBox(height: 6),
                            SelectableText(
                              formatInfoText(track.path),
                              style: text.bodySmall?.copyWith(height: 1.45),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (_feedback != null) ...[
                const SizedBox(height: 8),
                Center(
                  child: Text(
                    _feedback!,
                    style: text.bodySmall?.copyWith(
                        color: scheme.primary, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _copyPath,
                      icon: const Icon(Icons.copy_all_rounded, size: 18),
                      label: const Text('复制文件路径'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _openFolder,
                      icon: const Icon(Icons.folder_open_rounded, size: 18),
                      label: const Text('打开所在文件夹'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 2),
              SizedBox(
                width: double.infinity,
                child: TextButton.icon(
                  onPressed: _copyAll,
                  icon: const Icon(Icons.info_outline_rounded, size: 18),
                  label: const Text('复制完整歌曲信息'),
                ),
              ),
              if (hasNavigation) ...[
                const SizedBox(height: 2),
                Row(
                  children: [
                    if (widget.onViewAlbum != null)
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: widget.onViewAlbum,
                          icon: const Icon(Icons.album_outlined, size: 18),
                          label: const Text('查看本地专辑'),
                        ),
                      ),
                    if (widget.onViewAlbum != null && widget.onViewArtist != null)
                      const SizedBox(width: 10),
                    if (widget.onViewArtist != null)
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: widget.onViewArtist,
                          icon: const Icon(Icons.person_outline_rounded, size: 18),
                          label: const Text('查看本地歌手'),
                        ),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _section(
      BuildContext context, String title, List<TrackInfoEntry> rows) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title,
              style: text.labelLarge?.copyWith(
                  color: scheme.primary, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          for (final entry in rows)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 72,
                    child: Text(entry.label,
                        style: text.bodySmall
                            ?.copyWith(color: scheme.onSurfaceVariant)),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      entry.value,
                      textAlign: TextAlign.right,
                      style: text.bodyMedium,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}