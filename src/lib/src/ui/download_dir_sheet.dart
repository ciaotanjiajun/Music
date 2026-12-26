import 'adaptive.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../framework/platform/platform_shell.dart';
import '../library/download_http.dart';
import '../services/download_manager.dart';

/// 下载保存位置选择面板：支持系统文件夹选择（桌面原生对话框）、
/// 手动输入绝对路径与恢复默认目录；保存前校验可创建、可写。
Future<void> showDownloadDirSheet(BuildContext context) {
  return showAdaptiveSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (_) => const DownloadDirSheet(),
  );
}

class DownloadDirSheet extends StatefulWidget {
  const DownloadDirSheet({super.key});

  @override
  State<DownloadDirSheet> createState() => _DownloadDirSheetState();
}

class _DownloadDirSheetState extends State<DownloadDirSheet> {
  late final TextEditingController _controller;
  String? _error;
  bool _saving = false;
  bool _picking = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: DownloadManager.instance.dir);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _pickFromSystem() async {
    if (_picking || _saving) return;
    setState(() => _picking = true);
    try {
      final picked = await PlatformShell.instance
          .pickDirectory(initial: _controller.text.trim());
      if (!mounted) return;
      if (picked != null && picked.trim().isNotEmpty) {
        setState(() {
          _controller.text = picked.trim();
          _error = null;
        });
      }
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _useDefault() async {
    if (_picking || _saving) return;
    final d = await DownloadManager.resolveDefaultDir();
    if (!mounted) return;
    setState(() {
      _controller.text = d;
      _error = null;
    });
  }

  bool _needsAndroidPermission(String path) {
    final p = path.replaceAll('\\', '/');
    return p.startsWith('/storage/') &&
        !p.contains('/Android/data/') &&
        !p.contains('/Android/obb/');
  }

  Future<void> _save() async {
    if (_saving) return;
    final raw = _controller.text.trim();
    if (raw.isEmpty) {
      setState(() => _error = '保存位置不能为空');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final android = defaultTargetPlatform == TargetPlatform.android;
      if (android && _needsAndroidPermission(raw)) {
        final shell = PlatformShell.instance;
        if (!await shell.hasAllFilesAccess()) {
          final granted = await shell.requestAllFilesAccess();
          if (!mounted) return;
          if (!granted) {
            setState(() {
              _saving = false;
              _error = '未授予「所有文件访问权限」\n无法写入该文件夹，请授权后重试或改用默认位置';
            });
            return;
          }
        }
      }
      await DownloadManager.instance.setDir(raw);
      if (!mounted) return;
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(
          content: Text('已保存下载位置\n后续下载的歌曲会存到这里'),
          behavior: SnackBarBehavior.floating,
          duration: Duration(seconds: 2),
        ));
    } on DownloadException catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = '保存失败\n$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final nativePicker = PlatformShell.instance.hasNativeDirectoryDialog;
    final inset = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: inset),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 8, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '下载保存位置',
                      style: Theme.of(context)
                          .textTheme
                          .titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    icon: const Icon(Icons.close_rounded),
                    onPressed:
                        _saving ? null : () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
              child: Text(
                '下载的歌曲、同名封面与歌词会保存到这个文件夹\n并自动加入本地曲库。',
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.4,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: TextField(
                controller: _controller,
                enabled: !_saving,
                minLines: 1,
                maxLines: 2,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: '文件夹路径',
                  hintText: defaultTargetPlatform == TargetPlatform.android
                      ? '/storage/emulated/0/Music'
                      : r'C:\Users\<用户名>\Music',
                  prefixIcon: const Icon(Icons.folder_outlined),
                  border: const OutlineInputBorder(),
                ),
                onChanged: (_) {
                  if (_error != null) setState(() => _error = null);
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
              child: Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  if (nativePicker)
                    OutlinedButton.icon(
                      onPressed: _picking || _saving ? null : _pickFromSystem,
                      icon: const Icon(Icons.drive_folder_upload_outlined,
                          size: 18),
                      label: Text(_picking ? '正在打开…' : '选择文件夹'),
                    ),
                  OutlinedButton.icon(
                    onPressed: _saving ? null : _useDefault,
                    icon: const Icon(Icons.restart_alt_rounded, size: 18),
                    label: const Text('恢复默认位置'),
                  ),
                ],
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
                child: Text(
                  _error!.trim(),
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.4,
                    fontWeight: FontWeight.w600,
                    color: scheme.error,
                  ),
                ),
              ),
            const SizedBox(height: 16),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
              child: Row(
                children: [
                  Expanded(
                    child: TextButton(
                      onPressed:
                          _saving ? null : () => Navigator.of(context).pop(),
                      child: const Text('取消'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton(
                      onPressed: _saving ? null : _save,
                      child: Text(_saving ? '正在保存…' : '保存'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}