/// 「歌词文件」面板（续83）：为本地歌曲指定外部 `.lrc` / `.txt`，或恢复默认歌词。
///
/// 默认来源顺序：自定义歌词文件 → 同名 `.lrc` → 内嵌歌词。面板展示此刻实际
/// 生效的来源；绑定文件丢失 / 为空 / 过大时明确提示并说明已回退默认来源。
/// 视觉沿用 MD3 纯色底部面板（无装饰渐变），内容可滚动，窄屏不溢出。
library;

import 'package:flutter/material.dart';
import 'adaptive.dart';
import 'package:provider/provider.dart';

import '../framework/platform/file_picker.dart';
import '../framework/platform/platform_facts.dart';
import '../framework/platform/platform_shell.dart';
import '../library/local_lyrics.dart';
import '../library/lyric_file.dart';
import '../models/models.dart';
import '../state/lyric_controller.dart';
import 'path_prompt.dart';

/// 打开某首本地歌曲的歌词文件面板。
Future<void> showLyricFileSheet(BuildContext context, Song song) {
  final audioPath = (song.filePath ?? '').trim();
  if (audioPath.isEmpty) return Future.value();
  final lyric = context.read<LyricController>();
  return showAdaptiveSheet<void>(
    context: context,
    isScrollControlled: true,
    desktopScrollable: false,
    useSafeArea: true,
    showDragHandle: true,
    builder: (ctx) => LyricFileSheet(
      songName: song.name,
      audioPath: audioPath,
      initialCustomPath: lyric.lyricFileFor(song),
      inspect: (audio, custom) =>
          LocalLyrics.inspect(audio, customPath: custom),
      pickPath: pickLyricFile,
      applyPath: (path) => lyric.setLyricFileFor(song, path),
      clearPath: () => lyric.clearLyricFileFor(song),
      onClose: () => Navigator.of(ctx).pop(),
    ),
  );
}

/// 选一个外部歌词文件：Windows 走系统打开对话框，其它平台退回手输路径。
Future<String?> pickLyricFile(BuildContext context) async {
  if (PlatformShell.instance.hasNativeFileDialog) {
    return pickFile(
      title: '选择歌词文件',
      filter: '歌词文件「*.lrc;*.txt」',
      pattern: '*.lrc;*.txt',
    );
  }
  final home = PlatformFacts.current().homeDir;
  return promptPath(
    context,
    title: '选择歌词文件',
    hint: '/home/you/Music/song.lrc',
    initial: home,
  );
}

/// 歌词文件面板本体（可独立测；不依赖 Provider）。
class LyricFileSheet extends StatefulWidget {
  const LyricFileSheet({
    super.key,
    required this.songName,
    required this.audioPath,
    required this.initialCustomPath,
    this.initialInfo,
    this.inspect,
    this.pickPath,
    this.applyPath,
    this.clearPath,
    this.onClose,
  });

  final String songName;
  final String audioPath;
  final String initialCustomPath;

  /// 已知来源快照时直接展示（测试用）；为空则初始化后调用 [inspect]。
  final LyricSourceInfo? initialInfo;
  final Future<LyricSourceInfo> Function(String audioPath, String customPath)?
      inspect;
  final Future<String?> Function(BuildContext context)? pickPath;
  final Future<LyricFileIssue> Function(String path)? applyPath;
  final Future<bool> Function()? clearPath;
  final VoidCallback? onClose;

  @override
  State<LyricFileSheet> createState() => _LyricFileSheetState();
}

class _LyricFileSheetState extends State<LyricFileSheet> {
  late String _customPath;
  LyricSourceInfo? _info;
  bool _loading = false;
  bool _busy = false;
  String? _feedback;
  bool _feedbackError = false;

  @override
  void initState() {
    super.initState();
    _customPath = widget.initialCustomPath.trim();
    _info = widget.initialInfo;
    if (_info == null) {
      _loading = true;
      _refreshInfo();
    }
  }

  Future<LyricSourceInfo> _loadInfo() async {
    final inspect = widget.inspect;
    if (inspect == null) {
      return LyricSourceInfo(
        origin: LyricOrigin.none,
        customPath: _customPath,
      );
    }
    try {
      return await inspect(widget.audioPath, _customPath);
    } catch (_) {
      return LyricSourceInfo(
        origin: LyricOrigin.none,
        customPath: _customPath,
        customIssue: _customPath.isEmpty ? null : LyricFileIssue.unreadable,
      );
    }
  }

  Future<void> _refreshInfo() async {
    final info = await _loadInfo();
    if (!mounted) return;
    setState(() {
      _info = info;
      _loading = false;
    });
  }

  Future<void> _pick() async {
    if (_busy) return;
    setState(() => _busy = true);
    String? raw;
    try {
      raw = await (widget.pickPath?.call(context) ?? pickLyricFile(context));
    } catch (_) {
      raw = null;
      if (mounted) {
        setState(() {
          _busy = false;
          _feedback = '没能打开文件选择框，请重试';
          _feedbackError = true;
        });
      }
      return;
    }
    if (!mounted) return;
    if (raw == null) {
      setState(() => _busy = false);
      return;
    }
    final path = raw.trim();
    if (path.isEmpty) {
      setState(() {
        _busy = false;
        _feedback = lyricFileIssueMessage(LyricFileIssue.emptyPath);
        _feedbackError = true;
      });
      return;
    }

    LyricFileIssue issue;
    try {
      issue = await (widget.applyPath?.call(path) ??
          Future.value(LyricFileIssue.none));
    } catch (_) {
      issue = LyricFileIssue.unreadable;
    }
    if (!mounted) return;
    if (issue != LyricFileIssue.none) {
      setState(() {
        _busy = false;
        _feedback = lyricFileIssueMessage(issue);
        _feedbackError = true;
      });
      return;
    }
    final nextCustom = path;
    final info = await _inspectWith(nextCustom);
    if (!mounted) return;
    setState(() {
      _customPath = nextCustom;
      _info = info;
      _busy = false;
      _feedback = '已设置歌词文件：${lyricFileName(nextCustom)}';
      _feedbackError = false;
    });
  }

  Future<LyricSourceInfo> _inspectWith(String custom) async {
    final inspect = widget.inspect;
    if (inspect == null) {
      return LyricSourceInfo(
        origin: LyricOrigin.custom,
        path: custom,
        customPath: custom,
      );
    }
    try {
      return await inspect(widget.audioPath, custom);
    } catch (_) {
      return LyricSourceInfo(
        origin: LyricOrigin.none,
        customPath: custom,
        customIssue: LyricFileIssue.unreadable,
      );
    }
  }

  Future<void> _clear() async {
    if (_busy) return;
    setState(() => _busy = true);
    bool ok = false;
    try {
      ok = await (widget.clearPath?.call() ?? Future.value(false));
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    if (!ok) {
      setState(() {
        _busy = false;
        _feedback = '当前没有自定义歌词文件';
        _feedbackError = false;
      });
      return;
    }
    final info = await _inspectWith('');
    if (!mounted) return;
    setState(() {
      _customPath = '';
      _info = info;
      _busy = false;
      _feedback = '已恢复默认歌词';
      _feedbackError = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final info = _info;
    final sourceLabel = info == null ? '正在读取…' : lyricOriginLabel(info.origin);
    final effectivePath = info?.path ?? '';
    final effectiveFile = effectivePath.isEmpty
        ? '—'
        : lyricFileName(effectivePath);
    final boundPath = _customPath.isNotEmpty ? _customPath : (info?.customPath ?? '');
    final hasCustomBinding = boundPath.isNotEmpty;
    final canAct = !_busy && !_loading;
    final warning = info?.customIssue;

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.92,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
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
                    child: Icon(Icons.lyrics_outlined,
                        color: scheme.onPrimaryContainer),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text('歌词文件',
                            style: text.titleMedium
                                ?.copyWith(fontWeight: FontWeight.w700)),
                        const SizedBox(height: 3),
                        Text(
                          widget.songName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: text.titleSmall
                              ?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '外部 .lrc / .txt 优先于同名歌词与内嵌歌词',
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
                            Text('当前歌词',
                                style: text.labelLarge?.copyWith(
                                    color: scheme.primary,
                                    fontWeight: FontWeight.w700)),
                            const SizedBox(height: 4),
                            _row(context, '来源', _loading ? '正在读取…' : sourceLabel),
                            _row(context, '文件', _loading ? '—' : effectiveFile),
                          ],
                        ),
                      ),
                      if (warning != null) ...[
                        const SizedBox(height: 10),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                          decoration: BoxDecoration(
                            color: scheme.errorContainer,
                            borderRadius: BorderRadius.circular(18),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(Icons.info_outline_rounded,
                                  size: 18, color: scheme.onErrorContainer),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  '自定义歌词文件不可用：${lyricFileIssueMessage(warning)}，已回退默认歌词',
                                  style: text.bodySmall?.copyWith(
                                    color: scheme.onErrorContainer,
                                    height: 1.4,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      if (hasCustomBinding) ...[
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
                              Text('已关联的歌词文件',
                                  style: text.labelLarge?.copyWith(
                                      color: scheme.primary,
                                      fontWeight: FontWeight.w700)),
                              const SizedBox(height: 6),
                              SelectableText(
                                boundPath,
                                style: text.bodySmall?.copyWith(height: 1.45),
                              ),
                            ],
                          ),
                        ),
                      ],
                      if (_feedback != null) ...[
                        const SizedBox(height: 10),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.fromLTRB(14, 9, 14, 9),
                          decoration: BoxDecoration(
                            color: _feedbackError
                                ? scheme.errorContainer
                                : scheme.secondaryContainer,
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Text(
                            _feedback!,
                            style: text.bodySmall?.copyWith(
                              color: _feedbackError
                                  ? scheme.onErrorContainer
                                  : scheme.onSecondaryContainer,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: canAct ? _pick : null,
                  icon: const Icon(Icons.folder_open_rounded, size: 18),
                  label: Text(hasCustomBinding ? '更换歌词文件…' : '选择歌词文件…'),
                ),
              ),
              const SizedBox(height: 6),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton(
                  onPressed: canAct && hasCustomBinding ? _clear : null,
                  child: const Text('恢复默认歌词'),
                ),
              ),
              SizedBox(
                width: double.infinity,
                child: TextButton(
                  onPressed: widget.onClose,
                  child: const Text('关闭'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _row(BuildContext context, String label, String value) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 64,
            child: Text(label,
                style: text.bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant)),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: text.bodyMedium,
            ),
          ),
        ],
      ),
    );
  }
}