import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';

import 'package:music/src/framework/platform/noop_shell.dart';
import 'package:music/src/framework/platform/platform_shell.dart';
import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/models/models.dart';
import 'package:music/src/services/app_settings.dart';
import 'package:music/src/services/profile_store.dart';
import 'package:music/src/services/replay_gain.dart';
import 'package:music/src/state/player_controller.dart';

// ------------------------------------------------------------------ 固定音频测试平台

class _FakeAudioHost {
  final Map<String, _FakeAudioPlayerPlatform> players = {};
  _FakeAudioPlayerPlatform? lastActive;

  double get activeVolume => lastActive?.currentVolume ?? 0;
}

class _FakeJustAudioPlatform extends JustAudioPlatform {
  _FakeJustAudioPlatform(this.host);
  final _FakeAudioHost host;
  final Map<String, _FakeAudioPlayerPlatform> players = {};

  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async {
    final player = _FakeAudioPlayerPlatform(request.id, host);
    players[request.id] = player;
    host.players[request.id] = player;
    return player;
  }

  @override
  Future<DisposePlayerResponse> disposePlayer(
      DisposePlayerRequest request) async {
    final p = players.remove(request.id);
    await p?.close();
    return DisposePlayerResponse();
  }

  @override
  Future<DisposeAllPlayersResponse> disposeAllPlayers(
      DisposeAllPlayersRequest request) async {
    for (final p in players.values) {
      await p.close();
    }
    players.clear();
    return DisposeAllPlayersResponse();
  }
}

class _FakeAudioPlayerPlatform extends AudioPlayerPlatform {
  _FakeAudioPlayerPlatform(super.id, this.host);
  final _FakeAudioHost host;
  final _events = StreamController<PlaybackEventMessage>.broadcast();
  final _data = StreamController<PlayerDataMessage>.broadcast();

  double currentVolume = 1.0;

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream => _events.stream;

  @override
  Stream<PlayerDataMessage> get playerDataMessageStream => _data.stream;

  Future<void> close() async {
    await _events.close();
    await _data.close();
  }

  void _emit(ProcessingStateMessage state, Duration pos) {
    _events.add(PlaybackEventMessage(
      processingState: state,
      updateTime: DateTime.now(),
      updatePosition: pos,
      bufferedPosition: pos,
      duration: const Duration(minutes: 3),
      icyMetadata: null,
      currentIndex: 0,
      androidAudioSessionId: 7,
    ));
  }

  @override
  Future<LoadResponse> load(LoadRequest request) async {
    Timer.run(() => _emit(ProcessingStateMessage.ready, Duration.zero));
    const duration = Duration(minutes: 3);
    return LoadResponse(duration: duration);
  }

  @override
  Future<PlayResponse> play(PlayRequest request) async {
    host.lastActive = this;
    return PlayResponse();
  }

  @override
  Future<PauseResponse> pause(PauseRequest request) async => PauseResponse();

  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest request) async {
    currentVolume = request.volume;
    return SetVolumeResponse();
  }

  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest request) async =>
      SetSpeedResponse();

  @override
  Future<SetPitchResponse> setPitch(SetPitchRequest request) async =>
      SetPitchResponse();

  @override
  Future<SetSkipSilenceResponse> setSkipSilence(
          SetSkipSilenceRequest request) async =>
      SetSkipSilenceResponse();

  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest request) async =>
      SetLoopModeResponse();

  @override
  Future<SetShuffleModeResponse> setShuffleMode(
          SetShuffleModeRequest request) async =>
      SetShuffleModeResponse();

  @override
  Future<SeekResponse> seek(SeekRequest request) async => SeekResponse();

  @override
  Future<SetAndroidAudioAttributesResponse> setAndroidAudioAttributes(
          SetAndroidAudioAttributesRequest request) async =>
      SetAndroidAudioAttributesResponse();

  @override
  Future<SetAutomaticallyWaitsToMinimizeStallingResponse>
      setAutomaticallyWaitsToMinimizeStalling(
              SetAutomaticallyWaitsToMinimizeStallingRequest request) async =>
          SetAutomaticallyWaitsToMinimizeStallingResponse();
}

class _FakeSource extends Fake implements MusicSource {
  @override
  String get id => 'fake';

  @override
  String get displayName => '测试音源';

  @override
  Future<Map<int, SourceStream>> songUrls(List<int> ids,
          {int br = 320000}) async =>
      {
        for (final id in ids)
          id: SourceStream(url: 'https://cdn.example.test/$id.mp3'),
      };
}

// ------------------------------------------------------------------ FLAC 标签素材

Uint8List _flacWithComments(List<String> comments) {
  final stream = Uint8List(34);
  final v = (44100 << 44) | (1 << 41) | (15 << 36) | 441000;
  for (var i = 0; i < 8; i++) {
    stream[10 + i] = (v >> (8 * (7 - i))) & 0xFF;
  }
  final vendor = utf8.encode('rg-test');
  final vc = BytesBuilder();
  void le(int n) =>
      vc.add([n & 0xFF, (n >> 8) & 0xFF, (n >> 16) & 0xFF, (n >> 24) & 0xFF]);
  le(vendor.length);
  vc.add(vendor);
  le(comments.length);
  for (final c in comments) {
    final b = utf8.encode(c);
    le(b.length);
    vc.add(b);
  }
  final vcBytes = vc.takeBytes();
  final out = BytesBuilder()
    ..add(utf8.encode('fLaC'))
    ..add([0x00, 0x00, 0x00, 34])
    ..add(stream)
    ..add([
      0x84,
      (vcBytes.length >> 16) & 0xFF,
      (vcBytes.length >> 8) & 0xFF,
      vcBytes.length & 0xFF,
    ])
    ..add(vcBytes)
    ..add([1, 2, 3, 4]);
  return out.takeBytes();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final host = _FakeAudioHost();
  final originalPlatform = JustAudioPlatform.instance;
  late Directory temp;

  setUpAll(() {
    JustAudioPlatform.instance = _FakeJustAudioPlatform(host);
  });

  tearDownAll(() {
    JustAudioPlatform.instance = originalPlatform;
  });

  setUp(() async {
    PlatformShell.debugOverride(NoopShell());
    await AppSettings.instance.setFadeInOut(false);
    await AppSettings.instance.setSmartFade(false);
    await AppSettings.instance.setReplayGainEnabled(false);
    temp = await Directory.systemTemp.createTemp('music_replay_gain_');
  });

  tearDown(() async {
    try {
      await AppSettings.instance.setReplayGainEnabled(false);
    } catch (_) {}
    try {
      if (await temp.exists()) await temp.delete(recursive: true);
    } catch (_) {}
  });

  group('ReplayGain 公式与常量', () {
    test('目标响度、峰值上限、增益边界与线性换算', () {
      expect(ReplayGain.targetLufs, -14.0);
      expect(ReplayGain.peakCeilingDbfs, -1.0);
      expect(ReplayGain.minGainDb, -12.0);
      expect(ReplayGain.maxGainDb, 12.0);
      // 线性换算：10^(dB/20)
      expect(ReplayGain.linearFromDb(0), closeTo(1.0, 1e-9));
      expect(ReplayGain.linearFromDb(6), closeTo(1.995262, 1e-5));
      expect(ReplayGain.linearFromDb(-6), closeTo(0.501187, 1e-5));
      expect(ReplayGain.linearToDb(ReplayGain.linearFromDb(4.5)),
          closeTo(4.5, 1e-9));

      expect(ReplayGain.gainDbFor(lufs: -14, peak: 0.5), closeTo(0, 1e-9));
      expect(ReplayGain.gainDbFor(lufs: -20, peak: 0.1), closeTo(6, 1e-9));
      // 低于最小增益边界
      expect(ReplayGain.gainDbFor(lufs: -2, peak: 0.1), -12.0);
      // 高于最大增益边界
      expect(ReplayGain.gainDbFor(lufs: -30, peak: 0.01), 12.0);
      // 峰值保护：+6 dB 会从 0.95 推到 1.897 远超 -1 dBFS 上限。
      final protected =
          ReplayGain.gainDbFor(lufs: -20, peak: 0.95);
      expect(protected, lessThan(0));
      final ceiling = ReplayGain.linearFromDb(ReplayGain.peakCeilingDbfs);
      expect(0.95 * ReplayGain.linearFromDb(protected),
          closeTo(ceiling, 1e-9));
      // 峰值限制后的增益仍落在统一范围内。
      final quietHot = ReplayGain.gainDbFor(lufs: -10, peak: 0.999);
      expect(quietHot, greaterThanOrEqualTo(ReplayGain.minGainDb));
      expect(quietHot, lessThanOrEqualTo(ReplayGain.maxGainDb));
      expect(quietHot, lessThan(0));
      expect(0.999 * ReplayGain.linearFromDb(quietHot),
          lessThanOrEqualTo(ceiling + 1e-9));
      // 无峰值信息/零峰值不触发峰值保护，但仍夹取。
      expect(ReplayGain.gainDbFor(lufs: -20, peak: 0), closeTo(6, 1e-9));
      // 非法输入回退 0 dB。
      expect(ReplayGain.gainDbFor(lufs: double.nan, peak: 0.1), 0);
      expect(ReplayGain.gainDbFor(lufs: -14, peak: -0.1), 0);
      expect(ReplayGain.gainLinearFor(lufs: -14, peak: 0.9),
          closeTo(1.0, 1e-9));
    });

    test('已有标签增益校验与峰值保护', () {
      expect(ReplayGain.tagGainDb(null, null), isNull);
      expect(ReplayGain.tagGainDb(double.infinity, 0.5), isNull);
      expect(ReplayGain.tagGainDb(-5, 101), isNull);
      expect(ReplayGain.tagGainDb(-5, 0.2), closeTo(-5, 1e-9));
      expect(ReplayGain.tagGainDb(-50, 0.2), -12.0);
      expect(ReplayGain.tagGainDb(50, 0.01), 12.0);
      final protected = ReplayGain.tagGainDb(6, 0.95)!;
      expect(protected, lessThan(0));
      expect(0.95 * ReplayGain.linearFromDb(protected),
          closeTo(ReplayGain.linearFromDb(-1), 1e-9));
    });

    test('设置开关默认关闭且持久化', () async {
      await AppSettings.instance.setReplayGainEnabled(false);
      await AppSettings.instance.load();
      expect(AppSettings.instance.replayGainEnabled, isFalse);
      await AppSettings.instance.setReplayGainEnabled(true);
      expect(AppSettings.instance.replayGainEnabled, isTrue);
      expect(ProfileStore.instance.getBool('app_replay_gain'), isTrue);
      await AppSettings.instance.load();
      expect(AppSettings.instance.replayGainEnabled, isTrue);
      await AppSettings.instance.setReplayGainEnabled(false);
      await AppSettings.instance.load();
      expect(AppSettings.instance.replayGainEnabled, isFalse);
      expect(ProfileStore.instance.getBool('app_replay_gain'), isFalse);
    });
  });

  group('ReplayGainService 标签优先、缓存与分析', () {
    test('文件内 ReplayGain 标签优先，不触发后台分析', () async {
      final file = File('${temp.path}/tagged.flac');
      await file.writeAsBytes(_flacWithComments([
        'TITLE=带标签的歌曲',
        'ARTIST=歌手',
        'REPLAYGAIN_TRACK_GAIN=-6.0 dB',
        'REPLAYGAIN_TRACK_PEAK=0.95',
      ]), flush: true);
      var calls = 0;
      final service = ReplayGainService(
        cacheDir: '${temp.path}/cache',
        analyzer: (path) async {
          calls++;
          return {'ok': true, 'lufs': -30.0, 'peak': 0.1, 'duration': 1};
        },
      );
      final linear = await service.gainLinearForFile(file.path);
      expect(calls, 0);
      expect(linear, closeTo(ReplayGain.linearFromDb(-6.0), 1e-6));
      expect(await File('${temp.path}/cache/replay_gain_cache.json').exists(),
          isFalse);
    });

    test('缓存命中、大小或修改时间变化后失效、失败分析回退 1.0', () async {
      final file = File('${temp.path}/plain.mp3');
      await file.writeAsBytes(List<int>.generate(64, (i) => i), flush: true);
      final cacheDir = '${temp.path}/cache';
      var calls = 0;
      Future<Map<String, dynamic>?> analyzer(String path) async {
        calls++;
        return {'ok': true, 'lufs': -20.0, 'peak': 0.1, 'duration': 2.0};
      }

      final s1 = ReplayGainService(cacheDir: cacheDir, analyzer: analyzer);
      final first = await s1.gainLinearForFile(file.path);
      expect(calls, 1);
      expect(first, closeTo(ReplayGain.gainLinearFor(lufs: -20, peak: 0.1),
          1e-9));
      // 同一实例第二次命中内存缓存，不再分析。
      final second = await s1.gainLinearForFile(file.path);
      expect(calls, 1);
      expect(second, first);
      expect(File('$cacheDir/replay_gain_cache.json').existsSync(), isTrue);

      // 新实例从磁盘读缓存仍命中。
      final s2 = ReplayGainService(cacheDir: cacheDir, analyzer: analyzer);
      final third = await s2.gainLinearForFile(file.path);
      expect(calls, 1);
      expect(third, first);

      // 大小变化：缓存失效并重新分析。
      await file.writeAsBytes(
          List<int>.generate(65, (i) => i), flush: true);
      await s2.gainLinearForFile(file.path);
      expect(calls, 2);

      // 内容大小不变但修改时间变化：同样失效。
      final before = await file.stat();
      await file.setLastModified(
          before.modified.add(const Duration(seconds: 5)));
      await s2.gainLinearForFile(file.path);
      expect(calls, 3);

      // 即使同大小同 mtime 的文件内容变化也无法检测，但缓存键规则只要求
      // 路径/大小/修改时间；这里验证键构造。
      final st = await file.stat();
      expect(
        ReplayGainService.cacheKeyFor(
            file.path, st.size, st.modified.millisecondsSinceEpoch),
        '${file.path}|${st.size}|${st.modified.millisecondsSinceEpoch}',
      );

      // 后台分析失败返回原音量且不写坏缓存。
      final failingFile = File('${temp.path}/unsupported.bin');
      await failingFile.writeAsBytes([1, 2, 3], flush: true);
      final failService = ReplayGainService(
        cacheDir: cacheDir,
        analyzer: (path) async => {'ok': false, 'error': 'unsupported'},
      );
      expect(await failService.gainLinearForFile(failingFile.path), 1.0);
      // 不存在文件也安全返回 1.0，不抛出。
      expect(await failService.gainLinearForFile('${temp.path}/none.mp3'),
          1.0);
    });
  });

  group('PlayerController 响度增益接入', () {
    const localA = Song(
      id: 101,
      name: '本地甲',
      artists: ['甲'],
      album: '专辑',
      coverUrl: '',
      durationMs: 180000,
      sourceId: 'local',
      filePath: r'C:\rg_test\a.mp3',
    );
    const localB = Song(
      id: 102,
      name: '本地乙',
      artists: ['乙'],
      album: '专辑',
      coverUrl: '',
      durationMs: 180000,
      sourceId: 'local',
      filePath: r'C:\rg_test\b.mp3',
    );
    const online = Song(
      id: 1,
      name: '在线歌',
      artists: ['在线歌手'],
      album: '在线专辑',
      coverUrl: '',
      durationMs: 180000,
      sourceId: 'fake',
    );

    test('响度系数参与音量缩放，静音仍有效，输出夹到 0..1', () async {
      await AppSettings.instance.setReplayGainEnabled(true);
      final player = PlayerController(
        _FakeSource(),
        replayGainResolver: (path) async => 0.5,
        replayGainApplyDuration: Duration.zero,
      );
      addTearDown(player.dispose);
      await player.setVolume(0.8);
      expect(player.volume, closeTo(0.8, 1e-9));
      await player.playQueue(const [localA], 0);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(player.replayGainLinear, closeTo(0.5, 1e-6));
      expect(host.activeVolume, closeTo(0.8 * 0.5, 1e-6));

      // 静音时输出为 0，不因响度增益绕过静音。
      await player.setMuted(true);
      expect(host.activeVolume, 0);
      // 取消静音后恢复到 主音量 × 增益。
      await player.setMuted(false);
      expect(host.activeVolume, closeTo(0.4, 1e-6));

      // 用户调音量后仍乘响度系数。
      await player.setVolume(0.5);
      expect(host.activeVolume, closeTo(0.25, 1e-6));
    });

    test('换歌先重置为 1.0，得到结果后平滑应用并夹取上限；关闭开关恢复 1.0', () async {
      await AppSettings.instance.setReplayGainEnabled(true);
      final bCompleter = Completer<double>();
      final resolved = <String>[];
      final player = PlayerController(
        _FakeSource(),
        replayGainResolver: (path) {
          resolved.add(path);
          if (path.endsWith('b.mp3')) return bCompleter.future;
          return Future<double>.value(0.5);
        },
        replayGainApplyDuration: Duration.zero,
      );
      addTearDown(player.dispose);
      await player.setVolume(0.8);
      await player.playQueue(const [localA, localB], 0);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(player.replayGainLinear, closeTo(0.5, 1e-6));
      expect(host.activeVolume, closeTo(0.4, 1e-6));

      await player.playAt(1);
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(resolved.any((p) => p.endsWith('b.mp3')), isTrue);
      // 新歌结果未返回前已恢复 1.0，不沿用上一首增益。
      expect(player.replayGainLinear, 1.0);
      expect(host.activeVolume, closeTo(0.8, 1e-6));

      // 结果返回后应用，并因增益过大被夹到 1.0 避免爆音。
      bCompleter.complete(10.0);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(player.replayGainLinear, closeTo(10.0, 1e-6));
      expect(host.activeVolume, 1.0);

      // 关闭开关立即恢复 1.0，输出回到主音量。
      await AppSettings.instance.setReplayGainEnabled(false);
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(player.replayGainLinear, 1.0);
      expect(host.activeVolume, closeTo(0.8, 1e-6));
    });

    test('在线流媒体不解析响度增益，保持原音量', () async {
      await AppSettings.instance.setReplayGainEnabled(true);
      final resolved = <String>[];
      final player = PlayerController(
        _FakeSource(),
        replayGainResolver: (path) async {
          resolved.add(path);
          return 0.2;
        },
        replayGainApplyDuration: Duration.zero,
      );
      addTearDown(player.dispose);
      await player.setVolume(0.8);
      await player.playQueue(const [online], 0);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(resolved, isEmpty);
      expect(player.replayGainLinear, 1.0);
      expect(host.activeVolume, closeTo(0.8, 1e-6));
    });
  });
}
