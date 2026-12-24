import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../framework/platform/platform_shell.dart';
import '../framework/source/music_source.dart';
import '../models/models.dart';
import '../state/mv_availability.dart';
import '../state/player_controller.dart';
import 'song_source_route.dart';

/// 播放某首歌的 MV：
/// 先向在线源取 MV 详情与 mp4 直链 → 暂停歌曲 → Android 进原生全屏 Activity /
/// 桌面端交给系统默认播放器 → 返回后恢复原来的播放状态。
///
/// 徽标显示前已探测到可播直链，正常情况下直接复用缓存，不再等待一次网络。
Future<void> playSongMv(BuildContext context, Song song) async {
  final mvid = song.mvId;
  final messenger = ScaffoldMessenger.of(context);
  if (mvid <= 0) {
    messenger.showSnackBar(const SnackBar(content: Text('该歌曲暂无 MV')));
    return;
  }
  final api = resolveSongSource(context, song, action: 'MV');
  final player = context.read<PlayerController>();
  SourceMv mv;
  final cached = MvAvailability.instance.cachedDetail(api.id, mvid);
  if (cached != null) {
    mv = cached;
  } else {
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const PopScope(
        canPop: false,
        child: Center(
          child: Card(
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 24, vertical: 20),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2.4),
                  ),
                  SizedBox(width: 14),
                  Text('正在获取 MV…'),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    try {
      mv = await api.mvDetail(mvid);
    } catch (e) {
      MvAvailability.instance.invalidate(api.id, mvid);
      if (!context.mounted) return;
      Navigator.of(context, rootNavigator: true).pop();
      final msg = e.toString().replaceFirst('Exception: ', '').trim();
      messenger.showSnackBar(
        SnackBar(content: Text(msg.isEmpty ? 'MV 获取失败' : msg)),
      );
      return;
    }
    if (!context.mounted) return;
    Navigator.of(context, rootNavigator: true).pop();
    MvAvailability.instance.remember(api.id, mvid, mv);
  }
  if (mv.url.trim().isEmpty) {
    MvAvailability.instance.invalidate(api.id, mvid);
    messenger.showSnackBar(const SnackBar(content: Text('该歌曲暂无可用 MV')));
    return;
  }
  final wasPlaying = player.playing;
  if (wasPlaying) await player.toggle();
  final mvTitle = mv.artistName.isEmpty
      ? (mv.name.isEmpty ? song.name : mv.name)
      : '${mv.name.isEmpty ? song.name : mv.name} - ${mv.artistName}';
  final ok = await PlatformShell.instance.openMvVideo(
    url: mv.url,
    title: mvTitle,
    headers: mv.headers,
  );
  if (!ok) {
    if (wasPlaying) await player.toggle();
    MvAvailability.instance.invalidate(api.id, mvid);
    messenger.showSnackBar(
      const SnackBar(content: Text('MV 打开失败，请检查网络或系统播放器')),
    );
    return;
  }
  if (Platform.isAndroid) {
    if (wasPlaying) await player.toggle();
  } else {
    messenger.showSnackBar(
      const SnackBar(content: Text('已用系统播放器打开 MV，播完回来点播放继续')),
    );
  }
}