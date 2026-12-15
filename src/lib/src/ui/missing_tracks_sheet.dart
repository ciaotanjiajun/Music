/// 「N 首暂时找不到文件」的清单，带**重新定位**与**清理**两个出口。
///
/// 为什么需要它：歌单里的路径可以长期失效（外置盘没插、文件被移走、改了名），
/// 老的实现只在页头报个数，用户既看不见是哪几首，也既不能救也不能清——坏歌单
/// 会永远拖着这些影子条目。这里把「个数」变成「可逐条查看 + 逐条重新定位 +
/// 一次性清理」。
///
/// 只做呈现：数据由调用方给（`LocalPlaylistService.missingPathsOf`），动作通过
/// [onRelink] / [onClean] 回传，所以这个文件不 import 任何服务，`flutter test`
/// 直接可测（红线 65）。重新定位成功后就地把那一行从清单里去掉，标题数量同步
/// 递减——用户能立刻看到「少了一条」。
library;

import 'package:flutter/material.dart';

import '../library/local_playlist.dart' show playlistFileName, playlistParentDir;

/// 打开失效条目清单。
///
/// [onRelink] 返回 true 表示这条已经修好（会从清单里消失）；[onClean] 由调用方
/// 负责二次确认与落库。
Future<void> showMissingTracksSheet(
  BuildContext context, {
  required List<String> paths,
  required Future<bool> Function(String oldPath) onRelink,
  Future<List<String>> Function()? onRelinkMany,
  required Future<void> Function() onClean,
}) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetCtx) => MissingTracksSheet(
      paths: paths,
      onRelink: onRelink,
      onRelinkMany: onRelinkMany,
      onClean: () async {
        Navigator.of(sheetCtx).pop();
        await onClean();
      },
    ),
  );
}

class MissingTracksSheet extends StatefulWidget {
  const MissingTracksSheet({
    super.key,
    required this.paths,
    required this.onRelink,
    this.onRelinkMany,
    required this.onClean,
  });

  /// 失效条目的**原始路径**（顺序与歌单一致）。
  final List<String> paths;

  final Future<bool> Function(String oldPath) onRelink;

  /// 一次选一批文件、按文件名自动配对；返回真正修好的旧路径（用于从清单里去掉）。
  final Future<List<String>> Function()? onRelinkMany;

  final Future<void> Function() onClean;

  @override
  State<MissingTracksSheet> createState() => _MissingTracksSheetState();
}

class _MissingTracksSheetState extends State<MissingTracksSheet> {
  late final List<String> _paths = List<String>.from(widget.paths);

  Future<void> _relink(String path) async {
    final ok = await widget.onRelink(path);
    if (!ok || !mounted) return;
    setState(() => _paths.remove(path));
  }

  Future<void> _relinkMany() async {
    final fixed = await widget.onRelinkMany?.call() ?? const <String>[];
    if (fixed.isEmpty || !mounted) return;
    setState(() {
      for (final p in fixed) {
        _paths.remove(p);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final n = _paths.length;
    return SafeArea(
      child: ConstrainedBox(
        // 失效条目可能几十首，给个上限让按钮始终在视野里。
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.7,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
              child: Text(
                n == 0 ? '没有失效条目' : '$n 首暂时找不到文件',
                style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
              child: Text(
                '常见原因是外置盘没插、文件被移动或改名。插回磁盘就自动恢复；'
                '「重新定位」把这一条指回磁盘上的新位置，「清理」只去条目、不删文件。',
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
            ),
            if (n == 0)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                child: Text('目前所有条目都能播放。',
                    style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
              )
            else ...[
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                  itemCount: n,
                  itemBuilder: (_, i) => _MissingRow(
                    path: _paths[i],
                    onRelink: () => _relink(_paths[i]),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                child: Column(
                  children: [
                    if (n > 1 && widget.onRelinkMany != null) ...[
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton(
                          onPressed: _relinkMany,
                          child: Text('批量重新定位这 $n 首…'),
                        ),
                      ),
                      const SizedBox(height: 8),
                    ],
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.tonalIcon(
                        style: FilledButton.styleFrom(
                          backgroundColor: scheme.errorContainer,
                          foregroundColor: scheme.onErrorContainer,
                        ),
                        onPressed: widget.onClean,
                        icon: const Icon(Icons.delete_outline_rounded, size: 18),
                        label: Text('清理这 $n 首'),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _MissingRow extends StatelessWidget {
  const _MissingRow({required this.path, required this.onRelink});

  final String path;
  final VoidCallback onRelink;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final name = playlistFileName(path);
    final dir = playlistParentDir(path);
    // 尾部只放**一个**控件（红线 27/32）：这里是「重新定位」文字按钮。
    // 完整路径放到整行 tooltip，文件名撞车（每张专辑都有 01.flac）时仍能分辨。
    return Tooltip(
      message: path,
      child: ListTile(
        dense: true,
        leading: Icon(Icons.help_outline_rounded,
            size: 20, color: scheme.onSurfaceVariant),
        title: Text(
          name.isEmpty ? path : name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: Text(
          dir.isEmpty ? '（没有目录信息）' : dir,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 11),
        ),
        trailing: TextButton(
          style: TextButton.styleFrom(
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 8),
          ),
          onPressed: onRelink,
          child: const Text('重新定位', style: TextStyle(fontSize: 12)),
        ),
      ),
    );
  }
}