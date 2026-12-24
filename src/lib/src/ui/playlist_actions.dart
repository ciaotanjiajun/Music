/// 歌单操作的两个对话框：重命名、删除确认。
///
/// 抽出来的原因很实际：歌单详情页（AppBar 菜单）与本地曲库的歌单列表
/// （行尾「⋯」）现在都要做同样两件事，各写一份迟早文案跑偏——尤其删除那句
/// 「只删歌单列表，不删磁盘文件」是用户的定心丸，不能只在某一个入口说。
library;

import 'package:flutter/material.dart';

import 'touch_feedback.dart';

/// 问一个歌单名。返回 trim 后的非空串；取消或留空一律返回 null。
///
/// 返回 null 时调用方**不要**落库：`LocalPlaylistService.rename` 会自己再
/// `_cleanName` 一次，但空名不该走到那一步（否则等于静默改名成默认值）。
Future<String?> askPlaylistName(
  BuildContext context,
  String current, {
  String title = '重命名歌单',
  String confirmLabel = '保存',
}) async {
  final ctrl = TextEditingController(text: current);
  final name = await showDialog<String>(
    context: context,
    builder: (dialogCtx) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: ctrl,
        autofocus: true,
        decoration: const InputDecoration(
          isDense: true,
          hintText: '歌单名',
          border: OutlineInputBorder(),
        ),
        onSubmitted: (v) => Navigator.of(dialogCtx).pop(v),
      ),
      actions: [
        TextButton(
            onPressed:
                TouchFeedback.onTap(() => Navigator.of(dialogCtx).pop()),
            child: const Text('取消')),
        FilledButton(
          onPressed: TouchFeedback.onTap(
              () => Navigator.of(dialogCtx).pop(ctrl.text)),
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
  ctrl.dispose();
  final n = (name ?? '').trim();
  return n.isEmpty ? null : n;
}

/// 删除歌单前的确认。取消返回 false。
///
/// 文案必须写明「不删磁盘文件」：歌单只是路径清单，删错了最多重新导入，
/// 说清楚才敢点。
Future<bool> confirmDeletePlaylist(BuildContext context, String name) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (dialogCtx) => AlertDialog(
      title: const Text('删除歌单'),
      content: Text('删除「$name」？\n只删歌单列表，不删磁盘上的音乐文件。',
          style: const TextStyle(fontSize: 13, height: 1.4)),
      actions: [
        TextButton(
            onPressed:
                TouchFeedback.onTap(() => Navigator.of(dialogCtx).pop(false)),
            child: const Text('取消')),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(dialogCtx).colorScheme.error,
            foregroundColor: Theme.of(dialogCtx).colorScheme.onError,
          ),
          onPressed: TouchFeedback.onTap(
              () => Navigator.of(dialogCtx).pop(true),
              haptic: TouchHaptic.heavy),
          child: const Text('删除'),
        ),
      ],
    ),
  );
  return ok == true;
}