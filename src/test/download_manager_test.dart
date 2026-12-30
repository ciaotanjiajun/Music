import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/framework/source/song_source_router.dart';
import 'package:music/src/library/download_rules.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/services/download_manager.dart';
import 'package:music/src/services/profile_store.dart';

class _FakeSource extends Fake implements MusicSource {
  _FakeSource(this.id, this.url);

  @override
  final String id;
  final String url;
  int urlCalls = 0;

  @override
  String get displayName => '测试音源';

  @override
  Future<Map<int, SourceStream>> songUrls(List<int> ids,
      {int br = 320000}) async {
    urlCalls++;
    return {
      for (final id in ids) id: SourceStream(url: url),
    };
  }

  @override
  Future<List<Song>> songsDetail(List<int> ids) async => const [];

  @override
  Future<SourceLyric> lyric(int id, {bool withRomaji = false}) async =>
      SourceLyric.empty;
}

class _OtherSource extends Fake implements MusicSource {
  @override
  String get id => 'other';
  @override
  String get displayName => '其他音源';
}

const _song = Song(
  id: 101,
  name: '夜曲',
  artists: ['周杰伦'],
  album: '十一月的萧邦',
  coverUrl: '',
  durationMs: 225000,
  sourceId: 'fake',
);

String _taskJson(List<Map<String, Object?>> tasks) =>
    jsonEncode({'version': 1, 'tasks': tasks});

Map<String, Object?> _persisted(
  Song song, {
  required String status,
  double progress = 0,
  String? error,
  String? path,
}) =>
    {
      'song': song.toSourceJson(),
      'status': status,
      'progress': progress,
      'error': error,
      'path': path,
      'partialPath': path == null ? null : partialPathFor(path),
    };

Future<void> _waitUntil(bool Function() condition, {String? reason}) async {
  final sw = Stopwatch()..start();
  while (!condition()) {
    if (sw.elapsed > const Duration(seconds: 8)) {
      fail('等待超时：${reason ?? '条件未满足'}');
    }
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
}

void main() {
  final manager = DownloadManager.instance;
  late Directory tmp;
  late HttpServer server;
  late _FakeSource source;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('music_dm_test_');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final body = List<int>.generate(256, (i) => i & 0xff);
      req.response.statusCode = HttpStatus.ok;
      req.response.contentLength = body.length;
      req.response.add(body);
      await req.response.close();
    });
    source = _FakeSource('fake', 'http://127.0.0.1:${server.port}/track.mp3');
    manager.debugResetForTesting();
    await ProfileStore.instance.setString('app_download_tasks', '');
    await ProfileStore.instance.setString('app_download_dir', tmp.path);
  });

  tearDown(() async {
    manager.debugResetForTesting();
    await server.close(force: true);
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  test('下载中任务重启恢复为等待；插件未就绪不失败，就绪后自动继续完成', () async {
    final finalPath =
        '${tmp.path}${Platform.pathSeparator}${downloadFileName(stem: '周杰伦 - 夜曲', extension: '.mp3')}';
    await File(partialPathFor(finalPath)).writeAsBytes(List<int>.filled(32, 1));
    await ProfileStore.instance.setString(
      'app_download_tasks',
      _taskJson([
        _persisted(_song,
            status: 'downloading', progress: 0.35, path: finalPath),
      ]),
    );
    var ready = false;
    manager.attachSourceRouter(SongSourceRouter(
      active: _OtherSource(),
      lookup: (id) => ready && id == 'fake' ? source : null,
    ));
    await manager.init();
    expect(manager.tasks.length, 1);
    final task = manager.tasks.single;
    expect(task.status, DownloadStatus.waiting);
    expect(task.progress, 0.35);
    expect(task.error, isNull);
    expect(task.path, finalPath);

    // 插件尚未就绪：保持等待，不能标失败，不能错误回退到 active 音源。
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(task.status, DownloadStatus.waiting);
    expect(task.error, isNull);
    expect(source.urlCalls, 0);

    // 插件就绪通知后自动继续，复用已有 .part 续传并完成。
    ready = true;
    manager.resumePending();
    await _waitUntil(
      () => task.status == DownloadStatus.done,
      reason: '任务未自动继续完成',
    );
    expect(source.urlCalls, 1);
    expect(task.progress, 1);
    expect(task.error, isNull);
    expect(task.path, finalPath);
    expect(await File(finalPath).exists(), isTrue);
    expect(await File(partialPathFor(finalPath)).exists(), isFalse);
    expect(await File(partialMetaPathFor(finalPath)).exists(), isFalse);

    // 已完成任务不再写入持久化恢复列表。
    final raw = ProfileStore.instance.getString('app_download_tasks') ?? '';
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    expect(decoded['tasks'], isEmpty);
  });

  test('失败与取消任务恢复为可重试记录，并保留进度、错误与路径', () async {
    final p1 = '${tmp.path}${Platform.pathSeparator}a.mp3';
    final p2 = '${tmp.path}${Platform.pathSeparator}b.mp3';
    manager.attachSourceRouter(SongSourceRouter(
      active: _OtherSource(),
      lookup: (id) => id == 'fake' ? source : null,
    ));
    await ProfileStore.instance.setString(
      'app_download_tasks',
      _taskJson([
        _persisted(_song,
            status: 'error',
            progress: 0.42,
            error: '网络错误',
            path: p1),
        _persisted(
          const Song(
            id: 102,
            name: '稻香',
            artists: ['周杰伦'],
            album: '魔杰座',
            coverUrl: '',
            durationMs: 223000,
            sourceId: 'fake',
          ),
          status: 'canceled',
          progress: 0,
          path: p2,
        ),
        _persisted(
          const Song(
            id: 103,
            name: '已下载完成',
            artists: ['周杰伦'],
            album: '魔杰座',
            coverUrl: '',
            durationMs: 223000,
            sourceId: 'fake',
          ),
          status: 'done',
          progress: 1,
          path: '${tmp.path}${Platform.pathSeparator}done.mp3',
        ),
      ]),
    );
    await manager.init();
    expect(manager.tasks.length, 2);
    expect(manager.tasks[0].status, DownloadStatus.error);
    expect(manager.tasks[0].progress, 0.42);
    expect(manager.tasks[0].error, '网络错误');
    expect(manager.tasks[0].path, p1);
    expect(manager.tasks[0].canRetry, isTrue);
    expect(manager.tasks[1].status, DownloadStatus.canceled);
    expect(manager.tasks[1].canRetry, isTrue);
    expect(manager.tasks[1].path, p2);
  });

  test('同一首歌重复入队按 sourceId + id 去重，移除任务清理 .part 与元信息', () async {
    manager.attachSourceRouter(SongSourceRouter(
      active: _OtherSource(),
      lookup: (id) => id == 'fake' ? source : null,
    ));
    await manager.init();
    manager.enqueue(_song, source);
    manager.enqueue(_song, source);
    expect(manager.tasks.length, 1);
    final task = manager.tasks.single;
    await _waitUntil(
      () => task.status == DownloadStatus.done,
      reason: '下载未完成',
    );
    // 完成后再次加入同一首仍按 sourceId + id 去重。
    manager.enqueue(_song, source);
    expect(manager.tasks.length, 1);

    // 移除任务只清理临时文件与元信息，不删除已下载成品。
    final finalPath = task.path!;
    final part = File(partialPathFor(finalPath));
    final meta = File(partialMetaPathFor(finalPath));
    await part.writeAsBytes([1, 2, 3]);
    await meta.writeAsString('{"etag":"x"}');
    manager.remove(task);
    await _waitUntil(
      () => !part.existsSync() && !meta.existsSync(),
      reason: '临时文件未清理',
    );
    expect(manager.tasks, isEmpty);
    expect(await File(finalPath).exists(), isTrue);
  });

  test('取消等待任务删除 .part 与元信息并落盘为可重试记录', () async {
    // 插件未就绪使任务保持 waiting，便于测试非下载中的取消清理。
    manager.attachSourceRouter(SongSourceRouter(
      active: _OtherSource(),
      lookup: (_) => null,
    ));
    final finalPath = '${tmp.path}${Platform.pathSeparator}wait.mp3';
    final part = File(partialPathFor(finalPath));
    final meta = File(partialMetaPathFor(finalPath));
    await part.writeAsBytes([1, 2]);
    await meta.writeAsString('{"etag":"x"}');
    await ProfileStore.instance.setString(
      'app_download_tasks',
      _taskJson([
        _persisted(_song, status: 'waiting', progress: 0.2, path: finalPath),
      ]),
    );
    await manager.init();
    final task = manager.tasks.single;
    expect(task.status, DownloadStatus.waiting);
    await manager.cancel(task);
    expect(task.status, DownloadStatus.canceled);
    expect(task.path, isNull);
    expect(task.progress, 0);
    expect(await part.exists(), isFalse);
    expect(await meta.exists(), isFalse);
    final raw = ProfileStore.instance.getString('app_download_tasks') ?? '';
    expect(raw, contains('"status":"canceled"'));
  });
}
