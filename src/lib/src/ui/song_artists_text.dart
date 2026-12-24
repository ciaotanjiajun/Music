import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../framework/source/music_source.dart';
import '../models/models.dart';
import 'artist_page.dart';
import 'song_source_route.dart';

typedef ArtistTapCallback = void Function(
    BuildContext context, int artistId, String artistName);

/// 打开指定歌手页（默认导航方式：在当前 Navigator 上 push）。
/// 捕获当前作用域的在线源，避免多插件并存时新路由落回全局 active 源。
void openArtistPage(BuildContext context, int artistId, String artistName,
    {Song? song, MusicSource? source}) {
  if (artistId == 0) return;
  MusicSource? resolved = source;
  if (resolved == null && song != null) {
    resolved = resolveSongSourceOrNull(context, song, action: '歌手页');
  }
  if (resolved == null) {
    try {
      resolved = context.read<MusicSource>();
    } catch (_) {}
  }
  final pageSource = resolved;
  final page = ArtistPage(artistId: artistId, artistName: artistName);
  Navigator.of(context).push(MaterialPageRoute<void>(
    builder: (_) => pageSource == null
        ? page
        : Provider<MusicSource>.value(value: pageSource, child: page),
  ));
}

/// 曲目歌手文本：多歌手时按「 / 」分隔，每个歌手独立可点并跳到各自的歌手页。
///
/// 之前整行共用一个点击回调，只会取 `artistIds.first`；现在按 [Song.artistIds]
/// 的位置逐一绑定 TapGestureRecognizer，未返回 id（0）的歌手保持普通文本。
class SongArtistsText extends StatefulWidget {
  const SongArtistsText(
    this.song, {
    super.key,
    this.style,
    this.linkStyle,
    this.textAlign,
    this.maxLines = 1,
    this.overflow = TextOverflow.ellipsis,
    this.onOpenArtist,
  });

  final Song song;
  final TextStyle? style;

  /// 可点击歌手的样式；不传时沿用 [style]（保持原有观感）。
  final TextStyle? linkStyle;
  final TextAlign? textAlign;
  final int? maxLines;
  final TextOverflow overflow;
  final ArtistTapCallback? onOpenArtist;

  @override
  State<SongArtistsText> createState() => _SongArtistsTextState();
}

class _SongArtistsTextState extends State<SongArtistsText> {
  final Map<int, TapGestureRecognizer> _recognizers = {};

  @override
  void dispose() {
    for (final r in _recognizers.values) {
      r.dispose();
    }
    _recognizers.clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final song = widget.song;
    final baseStyle = widget.style ?? DefaultTextStyle.of(context).style;
    final linkStyle = widget.linkStyle ?? baseStyle;
    final names = song.artists.isEmpty ? const ['未知歌手'] : song.artists;
    final spans = <InlineSpan>[];
    final active = <int>{};

    for (var i = 0; i < names.length; i++) {
      if (i > 0) spans.add(TextSpan(text: ' / ', style: baseStyle));
      final name = names[i];
      final id = i < song.artistIds.length ? song.artistIds[i] : 0;
      if (id == 0) {
        spans.add(TextSpan(text: name, style: baseStyle));
        continue;
      }
      active.add(i);
      final rec = _recognizers.putIfAbsent(i, TapGestureRecognizer.new);
      rec.onTap = () {
        final cb = widget.onOpenArtist;
        if (cb != null) {
          cb(context, id, name);
        } else {
          openArtistPage(context, id, name, song: song);
        }
      };
      spans.add(TextSpan(text: name, style: linkStyle, recognizer: rec));
    }

    final stale = _recognizers.keys.where((k) => !active.contains(k)).toList();
    if (stale.isNotEmpty) {
      final old = <TapGestureRecognizer>[];
      for (final k in stale) {
        final r = _recognizers.remove(k);
        if (r != null) old.add(r);
      }
      // 等本帧渲染对象换成新 span 后再释放旧 recognizer。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        for (final r in old) {
          r.dispose();
        }
      });
    }

    return Text.rich(
      TextSpan(children: spans),
      maxLines: widget.maxLines,
      overflow: widget.overflow,
      textAlign: widget.textAlign,
    );
  }
}
