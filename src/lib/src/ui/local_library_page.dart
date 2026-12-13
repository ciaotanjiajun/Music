import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../services/profile_store.dart';

import '../models/models.dart';
import '../state/player_controller.dart';

/// 本地曲库：扫描本机常见目录 + 用户自定义目录里的音频文件并直接播放（无需联网）。
class LocalLibraryPage extends StatefulWidget {
  const LocalLibraryPage({super.key});

  @override
  State<LocalLibraryPage> createState() => _LocalLibraryPageState();
}

class _LocalLibraryPageState extends State<LocalLibraryPage> {
  static const _exts = {
    '.mp3', '.flac', '.wav', '.m4a', '.aac', '.ogg', '.opus', '.wma',
  };

  /// 自定义扫描目录（持久化）。
  static const _prefsKey = 'local_scan_paths';

  final List<Song> _songs = [];
  final List<String> _customPaths = [];
  bool _scanning = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadCustomPaths().then((_) => _scan());
  }

  Future<void> _loadCustomPaths() async {
    try {
      final prefs = ProfileStore.instance;
      final raw = prefs.getString(_prefsKey);
      if (raw != null && raw.isNotEmpty) {
        _customPaths
          ..clear()
          ..addAll((jsonDecode(raw) as List).whereType<String>());
      }
    } catch (_) {}
    if (mounted) setState(() {});
  }

  Future<void> _saveCustomPaths() async {
    final prefs = ProfileStore.instance;
    await prefs.setString(_prefsKey, jsonEncode(_customPaths));
  }

  List<Directory> _roots() {
    final roots = <Directory>[
      // 自定义目录排最前，优先扫到用户的歌。
      for (final p in _customPaths) Directory(p),
    ];
    final home = Platform.environment['USERPROFILE'] ?? 'C:\\Users\\Admin';
    roots.addAll([
      Directory('$home\\Music'),
      Directory('$home\\Downloads'),
      Directory('$home\\Desktop'),
      Directory('$home\\Documents'),
    ]);
    // 各盘符下的常见音乐目录。
    for (final drive in 'CDEFGHIJKLMNOPQRSTUVWXYZ'.split('')) {
      for (final name in ['Music', '音乐', '歌曲']) {
        final d = Directory('$drive:\\$name');
        if (d.existsSync()) roots.add(d);
      }
    }
    return roots;
  }

  Future<void> _scan() async {
    setState(() {
      _scanning = true;
      _error = null;
      _songs.clear();
    });
    final seen = <String>{};
    try {
      for (final root in _roots()) {
        if (_songs.length > 5000) break;
        if (!root.existsSync()) continue; // 自定义目录可能已被移动/删除
        await for (final entity
            in root.list(recursive: true, followLinks: false)) {
          if (entity is! File) continue;
          final path = entity.path;
          final dot = path.lastIndexOf('.');
          if (dot < 0) continue;
          if (!_exts.contains(path.substring(dot).toLowerCase())) continue;
          if (!seen.add(path.toLowerCase())) continue;
          _songs.add(_songFromFile(File(path)));
          if (_songs.length > 5000) break;
        }
      }
      _songs.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    } catch (e) {
      _error = '扫描出错：$e';
    }
    if (mounted) setState(() => _scanning = false);
  }

  Song _songFromFile(File f) {
    final name = f.uri.pathSegments.isEmpty
        ? f.path
        : f.uri.pathSegments.last;
    final base = name.replaceAll(RegExp(r'\.[^.]+$'), '');
    // “歌手 - 歌名” 命名的文件拆开显示。
    final parts = base.split(' - ');
    final artist = parts.length > 1 ? parts.first.trim() : '本地音乐';
    final title = parts.length > 1
        ? parts.sublist(1).join(' - ').trim()
        : base.trim();
    return Song(
      id: f.path.hashCode & 0x7fffffff,
      name: title,
      artists: [artist],
      album: '本地曲库',
      coverUrl: '',
      durationMs: 0,
      filePath: f.path,
    );
  }

  /// 目录管理：增删自定义扫描路径（保存后自动重扫）。
  Future<void> _managePaths() async {
    final ctrl = TextEditingController();
    String? hint;
    await showDialog<void>(
      context: context,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (dialogCtx, setDialogState) {
          final scheme = Theme.of(dialogCtx).colorScheme;
          void add() {
            final p = ctrl.text.trim().replaceAll('/', '\\');
            if (p.isEmpty) return;
            if (!Directory(p).existsSync()) {
              setDialogState(() => hint = '目录不存在：$p');
              return;
            }
            if (_customPaths.any((e) => e.toLowerCase() == p.toLowerCase())) {
              setDialogState(() => hint = '该目录已在列表中');
              return;
            }
            setDialogState(() {
              _customPaths.add(p);
              hint = null;
              ctrl.clear();
            });
            _saveCustomPaths();
          }

          return AlertDialog(
            title: const Text('扫描目录'),
            content: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('自定义目录会和默认目录（用户 音乐/下载/桌面/文档、各盘 Music）一起扫描。',
                      style: TextStyle(
                          fontSize: 12, color: scheme.onSurfaceVariant)),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: ctrl,
                          decoration: InputDecoration(
                            isDense: true,
                            hintText: '输入目录路径，如 D:\\Music',
                            errorText: hint,
                            border: const OutlineInputBorder(),
                          ),
                          onSubmitted: (_) => add(),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.tonal(
                          onPressed: add, child: const Text('添加')),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Flexible(
                    child: _customPaths.isEmpty
                        ? Padding(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            child: Text('还没有自定义目录',
                                style: TextStyle(color: scheme.onSurfaceVariant)),
                          )
                        : ListView.builder(
                            shrinkWrap: true,
                            itemCount: _customPaths.length,
                            itemBuilder: (_, i) {
                              final p = _customPaths[i];
                              final exists = Directory(p).existsSync();
                              return ListTile(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                leading: Icon(
                                    exists
                                        ? Icons.folder_rounded
                                        : Icons.folder_off_rounded,
                                    color: exists
                                        ? scheme.primary
                                        : scheme.error),
                                title: Text(p,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis),
                                subtitle: exists
                                    ? null
                                    : Text('目录不存在',
                                        style: TextStyle(
                                            fontSize: 11,
                                            color: scheme.error)),
                                trailing: IconButton(
                                  tooltip: '移除',
                                  icon: const Icon(Icons.close_rounded,
                                      size: 18),
                                  onPressed: () {
                                    setDialogState(
                                        () => _customPaths.removeAt(i));
                                    _saveCustomPaths();
                                  },
                                ),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.of(dialogCtx).pop(),
                  child: const Text('关闭')),
            ],
          );
        },
      ),
    );
    ctrl.dispose();
    if (mounted) _scan();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: Row(
            children: [
              const Text('本地曲库',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
              const SizedBox(width: 12),
              Text(_scanning ? '扫描中…' : '共 ${_songs.length} 首',
                  style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                      fontSize: 13)),
              const Spacer(),
              if (_songs.isNotEmpty)
                FilledButton.icon(
                  onPressed: () =>
                      context.read<PlayerController>().playQueue(_songs, 0),
                  icon: const Icon(Icons.play_arrow_rounded),
                  label: const Text('全部播放'),
                ),
              const SizedBox(width: 8),
              IconButton(
                  tooltip: '扫描目录',
                  onPressed: _scanning ? null : _managePaths,
                  icon: const Icon(Icons.create_new_folder_outlined)),
              const SizedBox(width: 2),
              IconButton(
                  tooltip: '重新扫描',
                  onPressed: _scanning ? null : _scan,
                  icon: const Icon(Icons.refresh_rounded)),
            ],
          ),
        ),
        Expanded(
          child: _scanning
              ? const Center(child: CircularProgressIndicator())
              : _error != null
                  ? Center(child: Text(_error!))
                  : _songs.isEmpty
                      ? const Center(
                          child: Text(
                              '没有找到本地音频文件\n（默认扫描：用户 音乐/下载/桌面/文档 及各盘 Music 目录；\n可点右上角文件夹按钮添加自定义目录）',
                              textAlign: TextAlign.center))
                      : ListView.builder(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                          itemCount: _songs.length,
                          itemBuilder: (context, i) {
                            final s = _songs[i];
                            return ListTile(
                              dense: true,
                              leading: const Icon(Icons.audio_file_outlined),
                              title: Text(s.name,
                                  maxLines: 1, overflow: TextOverflow.ellipsis),
                              subtitle: Text(s.filePath ?? '',
                                  maxLines: 1, overflow: TextOverflow.ellipsis),
                              onTap: () => context
                                  .read<PlayerController>()
                                  .playQueue(_songs, i),
                            );
                          },
                        ),
        ),
      ],
    );
  }
}
