/// 没有原生文件对话框时的兜底：手动输入 / 粘贴路径。
///
/// 为什么需要它：Win32 的 `GetOpenFileNameW` / `GetSaveFileNameW` 只有 Windows 有，
/// 本项目又刻意不引 `file_picker` / `file_selector` 这类带原生插件注册的依赖
/// （离线环境要能 `dart analyze` 与 AOT 构建）。于是非 Windows 上「导入 M3U」
/// 「导出 M3U」「导入插件包」这些入口原本点了**毫无反应**——比报错更让人困惑。
///
/// 现在的口径：
/// - 壳层有原生对话框（`PlatformShell.hasNativeFileDialog`）→ 走系统对话框；
/// - 没有 → 走这个对话框，让用户把路径粘进来。功能仍然成立，只是多一步。
library;

import 'dart:io';

import 'package:flutter/material.dart';

import 'touch_feedback.dart';

/// 弹一个「路径输入」对话框。返回绝对路径；取消返回 null。
///
/// [mustExist] 为 true 时校验文件存在（导入场景），否则只校验非空（导出场景）。
Future<String?> promptPath(
  BuildContext context, {
  required String title,
  String hint = '',
  String initial = '',
  bool mustExist = true,
}) {
  return showDialog<String>(
    context: context,
    builder: (c) => _PathPromptDialog(
      title: title,
      hint: hint,
      initial: initial,
      mustExist: mustExist,
    ),
  );
}

class _PathPromptDialog extends StatefulWidget {
  const _PathPromptDialog({
    required this.title,
    required this.hint,
    required this.initial,
    required this.mustExist,
  });

  final String title;
  final String hint;
  final String initial;
  final bool mustExist;

  @override
  State<_PathPromptDialog> createState() => _PathPromptDialogState();
}

class _PathPromptDialogState extends State<_PathPromptDialog> {
  late final TextEditingController _c =
      TextEditingController(text: widget.initial);
  String? _error;

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  void _submit() {
    final path = _c.text.trim().replaceAll('"', '');
    if (path.isEmpty) {
      setState(() => _error = '路径不能为空');
      return;
    }
    if (widget.mustExist && !File(path).existsSync()) {
      setState(() => _error = '找不到这个文件：$path');
      return;
    }
    Navigator.of(context).pop(path);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('当前平台没有系统文件对话框，把完整路径粘贴到下面即可。',
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
            const SizedBox(height: 12),
            TextField(
              controller: _c,
              autofocus: true,
              maxLines: 1,
              decoration: InputDecoration(
                labelText: '路径',
                hintText: widget.hint.isEmpty ? null : widget.hint,
                border: const OutlineInputBorder(),
                errorText: _error,
              ),
              onSubmitted: (_) => _submit(),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
            onPressed: TouchFeedback.onTap(() => Navigator.of(context).pop()),
            child: const Text('取消')),
        FilledButton(
            onPressed: TouchFeedback.onTap(_submit), child: const Text('确定')),
      ],
    );
  }
}
