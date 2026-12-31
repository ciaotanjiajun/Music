import 'package:flutter/material.dart';

import '../library/library_service.dart';
import '../library/local_tag_writer.dart';
import '../library/local_track.dart';
import 'adaptive.dart';
import 'touch_feedback.dart';

Future<void> showLocalTagEditorSheet(
  BuildContext context,
  LocalTrack track,
) {
  return showAdaptiveSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    desktopMaxWidth: 520,
    builder: (_) => LocalTagEditorSheet(track: track),
  );
}

class LocalTagEditorSheet extends StatefulWidget {
  const LocalTagEditorSheet({super.key, required this.track});

  final LocalTrack track;

  @override
  State<LocalTagEditorSheet> createState() => _LocalTagEditorSheetState();
}

class _LocalTagEditorSheetState extends State<LocalTagEditorSheet> {
  late final TextEditingController _title;
  late final TextEditingController _artists;
  late final TextEditingController _album;
  late final TextEditingController _albumArtist;
  late final TextEditingController _year;
  late final TextEditingController _trackNo;
  String? _blockReason;
  bool _checking = true;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final t = widget.track;
    _title = TextEditingController(text: t.title);
    _artists = TextEditingController(text: t.artists.join(' / '));
    _album = TextEditingController(text: t.album);
    _albumArtist = TextEditingController(text: t.albumArtist);
    _year = TextEditingController(text: t.year > 0 ? '${t.year}' : '');
    _trackNo = TextEditingController(text: t.trackNo > 0 ? '${t.trackNo}' : '');
    _probeWritable();
  }

  @override
  void dispose() {
    _title.dispose();
    _artists.dispose();
    _album.dispose();
    _albumArtist.dispose();
    _year.dispose();
    _trackNo.dispose();
    super.dispose();
  }

  Future<void> _probeWritable() async {
    final reason = await AudioTagWriter.checkWritable(widget.track.path);
    if (!mounted) return;
    setState(() {
      _checking = false;
      _blockReason = reason;
    });
  }

  LocalTagEdit _currentEdit() => LocalTagEdit(
        title: _title.text.trim(),
        artists: [
          for (final a in _artists.text.split(RegExp(r'\s*/\s*')))
            if (a.trim().isNotEmpty) a.trim(),
        ],
        album: _album.text.trim(),
        albumArtist: _albumArtist.text.trim(),
        year: int.tryParse(_year.text.trim()) ?? 0,
        trackNo: int.tryParse(_trackNo.text.trim()) ?? 0,
      );

  Future<void> _save() async {
    if (_saving || _blockReason != null) return;
    final oldEdit = LocalTagEdit.fromTrack(widget.track);
    final newEdit = _currentEdit();
    if (newEdit.sameAs(oldEdit)) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('标签没有改动')),
      );
      return;
    }
    if (newEdit.title.isEmpty) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('标题不能为空')),
      );
      return;
    }
    final changes = _changes(oldEdit, newEdit);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('确认写入标签'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('写入前将保留完整备份，采用临时文件原子替换，不改变音频编码与时长。'),
              const SizedBox(height: 10),
              for (final line in changes)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(line, style: const TextStyle(fontSize: 12.5)),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: TouchFeedback.onTap(() => Navigator.of(ctx).pop(false)),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('local-tag-confirm'),
            onPressed: TouchFeedback.onTap(() => Navigator.of(ctx).pop(true)),
            child: const Text('确认写入'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _saving = true);
    try {
      final updated = await LibraryService.instance.updateTrackTags(
        widget.track,
        newEdit,
        backupDir: LibraryService.instance.backupDir,
      );
      if (!mounted) return;
      setState(() => _saving = false);
      if (updated == null) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          const SnackBar(content: Text('标签已写入，但刷新本地索引失败，请重新扫描曲库')),
        );
        return;
      }
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('标签已更新并刷新本地索引')),
      );
      Navigator.of(context).maybePop();
    } on TagWriteException catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(e.message)),
      );
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('写入失败 | 原文件未改动')),
      );
    }
  }

  List<String> _changes(LocalTagEdit oldEdit, LocalTagEdit newEdit) {
    String show(String v) => v.trim().isEmpty ? '空' : v.trim();
    final out = <String>[];
    void add(String label, String before, String after) {
      if (before != after) out.add('$label：${show(before)} → ${show(after)}');
    }

    add('标题', oldEdit.title, newEdit.title);
    add('歌手', oldEdit.artists.join(' / '), newEdit.artists.join(' / '));
    add('专辑', oldEdit.album, newEdit.album);
    add('专辑艺人', oldEdit.albumArtist, newEdit.albumArtist);
    add('年份', oldEdit.year > 0 ? '${oldEdit.year}' : '',
        newEdit.year > 0 ? '${newEdit.year}' : '');
    add('曲目号', oldEdit.trackNo > 0 ? '${oldEdit.trackNo}' : '',
        newEdit.trackNo > 0 ? '${newEdit.trackNo}' : '');
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = !_checking && _blockReason == null && !_saving;
    final maxHeight =
        (MediaQuery.sizeOf(context).height * 0.82).clamp(340.0, 680.0);
    return SafeArea(
      child: SizedBox(
        height: maxHeight,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('编辑标签',
                            style: Theme.of(context).textTheme.titleMedium),
                        const SizedBox(height: 2),
                        Text(
                          widget.track.fileName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 12, color: scheme.onSurfaceVariant),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '支持编辑 MP3、FLAC、M4A、OGG、Opus 与 WAV 标签',
                          style: TextStyle(
                              fontSize: 11.5, color: scheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                  TextButton(
                    key: const ValueKey('local-tag-save'),
                    onPressed: enabled ? TouchFeedback.onTap(_save) : null,
                    child: _saving
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2))
                        : const Text('保存'),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            if (_checking)
              const Expanded(
                child:
                    Center(child: CircularProgressIndicator(strokeWidth: 2.4)),
              )
            else ...[
              if (_blockReason != null)
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: scheme.errorContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    '无法编辑：$_blockReason',
                    key: const ValueKey('local-tag-block-reason'),
                    style: TextStyle(
                        fontSize: 12.5, color: scheme.onErrorContainer),
                  ),
                ),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 20),
                  child: Column(
                    children: [
                      _field('标题', _title, enabled,
                          oldValue: widget.track.title),
                      _field('歌手', _artists, enabled,
                          hint: '多个歌手用 / 分隔',
                          oldValue: widget.track.artists.join(' / ')),
                      _field('专辑', _album, enabled,
                          oldValue: widget.track.album),
                      _field('专辑艺人', _albumArtist, enabled,
                          oldValue: widget.track.albumArtist),
                      _field('年份', _year, enabled,
                          keyboard: TextInputType.number,
                          oldValue: widget.track.year > 0
                              ? '${widget.track.year}'
                              : ''),
                      _field('曲目号', _trackNo, enabled,
                          keyboard: TextInputType.number,
                          oldValue: widget.track.trackNo > 0
                              ? '${widget.track.trackNo}'
                              : ''),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _field(
    String label,
    TextEditingController ctrl,
    bool enabled, {
    String? hint,
    String oldValue = '',
    TextInputType? keyboard,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: TextField(
        controller: ctrl,
        enabled: enabled,
        keyboardType: keyboard,
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          helperText: '原值：${oldValue.trim().isEmpty ? '空' : oldValue.trim()}',
          helperStyle:
              TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
          border: const OutlineInputBorder(),
          isDense: true,
        ),
      ),
    );
  }
}
