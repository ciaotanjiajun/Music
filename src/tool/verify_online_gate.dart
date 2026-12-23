// 在线能力门闸自检：在线能力只可能来自就绪插件，插件缺席必须**失败**。
//
// 这是「插件就是插件」的契约证据：没有在线源插件时，
// HostMusicSource 的所有在线方法直接抛 SourceException，绝不内置任何直连实现。
// 用法（在 src 目录）：dart run tool/verify_online_gate.dart
import 'dart:io';

import '../lib/src/framework/source/host_music_source.dart';
import '../lib/src/framework/source/source_exception.dart';

Future<void> main() async {
  final api = HostMusicSource(() => null);
  stdout.writeln('id="${api.id}" displayName="${api.displayName}" '
      'hasSession=${api.hasSession} supports(search)=${api.supports('search')}');

  var failed = false;
  Future<void> expectBlocked(String label, Future<Object?> Function() call) async {
    try {
      final v = await call();
      stdout.writeln('$label 竟然成功：$v');
      failed = false;
    } on SourceException catch (e) {
      failed = true;
      stdout.writeln('$label 抛出：${e.message}');
    } catch (e) {
      stdout.writeln('$label 抛出了非 SourceException：$e');
      failed = false;
    }
  }

  await expectBlocked('searchTracks', () => api.searchTracks('测试', limit: 1));
  await expectBlocked('songUrls', () => api.songUrls([1]));
  await expectBlocked('dailySongs', () => api.dailySongs());
  await expectBlocked('account', () => api.account());
  final probe = await api.probeStream(
    'https://example.com/a.mp3',
    headers: const {
      'Referer': 'https://example.com/',
      'User-Agent': 'MusicTest/1.0',
      'Cookie': 'uin=1; qm_keyst=test',
    });
  stdout.writeln('probeStream=${probe.ok} ${probe.description}');
  final ok = failed && !api.hasSession && !api.supports('search') && !probe.ok;
  stdout.writeln('RESULT ${ok ? 'OK' : 'FAIL（在线能力没有被门闸挡住）'}');
  if (!ok) exit(1);
}