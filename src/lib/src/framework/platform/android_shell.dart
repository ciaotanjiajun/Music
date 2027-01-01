/// Android 平台壳：通过 `music/platform` MethodChannel 接主程序的 Kotlin 壳，
/// 提供 Android 媒体会话（MediaSession + MediaStyle 通知栏 / 锁屏控制 / 耳机键 /
/// 音频焦点）与系统悬浮歌词（`TYPE_APPLICATION_OVERLAY` 原生窗）。
///
/// 与 Windows 壳的差异只在实现：业务侧仍然只调 [PlatformShell] 的同一组接口。
library;

import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';

import 'platform_shell.dart';

bool get androidShellSupported => Platform.isAndroid;

class AndroidShell extends PlatformShell {
  AndroidShell() {
    _mediaActions = StreamController<int>.broadcast(
      sync: true,
      onListen: () => scheduleMicrotask(_flushQueuedMediaActions),
    );
    _openPathsReady = StreamController<void>.broadcast(
      sync: true,
      onListen: () => scheduleMicrotask(_onOpenPathsListenerReady),
    );
    _channel.setMethodCallHandler(_handleNative);
    // 冷启动若在事件通道注册前已有原生待处理音频，这里主动拉取一次。
    unawaited(_drainIncoming());
  }

  static const MethodChannel _channel = MethodChannel('music/platform');

  final Queue<int> _actions = Queue<int>();
  late final StreamController<int> _mediaActions;
  late final StreamController<void> _openPathsReady;

  @override
  Stream<int> get mediaActions => _mediaActions.stream;

  @override
  Stream<void> get openPathsReady => _openPathsReady.stream;

  void _enqueueMediaAction(int action) {
    if (action == 0) return;
    if (_mediaActions.hasListener) {
      _mediaActions.add(action);
    } else {
      _actions.add(action);
    }
  }

  void _flushQueuedMediaActions() {
    while (_actions.isNotEmpty && _mediaActions.hasListener) {
      _mediaActions.add(_actions.removeFirst());
    }
  }

  Future<void> _onOpenPathsListenerReady() async {
    await _drainIncoming();
    if (_pendingOpenPaths.isNotEmpty && _openPathsReady.hasListener) {
      _openPathsReady.add(null);
    }
  }
  int _seekMs = 0;

  final List<String> _pendingOpenPaths = <String>[];
  final List<String> _pendingOpenErrors = <String>[];
  Future<void>? _incomingDrain;

  bool _floatAlive = false;
  double? _sleepLevel;
  Timer? _floatThrottle;
  int _lastFloatSendMs = 0;
  String _pendingMain = '';
  String _pendingSub = '';
  double _pendingProgress = 0;
  bool _pendingWordTiming = true;

  Future<Object?> _handleNative(MethodCall call) async {
    if (call.method == 'mediaAction') {
      final args = call.arguments;
      if (args is Map) {
        final a = (args['action'] as num?)?.toInt() ?? 0;
        _enqueueMediaAction(a);
        final pos = (args['position'] as num?)?.toInt();
        if (pos != null && pos >= 0) _seekMs = pos;
      } else if (args is num) {
        _enqueueMediaAction(args.toInt());
      }
    } else if (call.method == 'sleepSoundLevel') {
      final args = call.arguments;
      final raw = args is Map ? args['level'] : args;
      if (raw is num) {
        _sleepLevel = raw.toDouble().clamp(0.0, 1.0);
      }
    } else if (call.method == 'incomingAudioReady') {
      // 原生复制完外部音频后发来的即时提醒；真正的路径仍由 takeIncomingAudio
      // 原子取走，避免冷启动早于通道就绪时丢失。
      unawaited(_drainIncoming());
    }
    return null;
  }

  Future<void> _drainIncoming() {
    final inFlight = _incomingDrain;
    if (inFlight != null) return inFlight;
    final task = () async {
      try {
        final raw = await _channel.invokeMethod<Object?>('takeIncomingAudio');
        var addedPaths = 0;
        if (raw is Map) {
          final paths = raw['paths'];
          if (paths is List) {
            for (final p in paths) {
              if (p is String && p.isNotEmpty) {
                _pendingOpenPaths.add(p);
                addedPaths++;
              }
            }
          }
          final errors = raw['errors'];
          if (errors is List) {
            for (final e in errors) {
              if (e is String && e.isNotEmpty) _pendingOpenErrors.add(e);
            }
          }
        }
        if (addedPaths > 0 && _openPathsReady.hasListener) {
          _openPathsReady.add(null);
        }
      } catch (_) {
        // 通道尚未就绪或原生异常：路径继续留在原生 pending 列表，下次轮询再取。
      } finally {
        _incomingDrain = null;
      }
    }();
    _incomingDrain = task;
    return task;
  }

  Future<T?> _invoke<T>(String method, [Object? args]) async {
    try {
      return await _channel.invokeMethod<T>(method, args);
    } catch (_) {
      return null;
    }
  }

  void _fire(String method, [Object? args]) {
    unawaited(_invoke<Object?>(method, args));
  }

  // ---------------------------------------------------------------- 标识与能力

  @override
  String get id => 'android';

  @override
  bool get hasNativeCore => true;

  @override
  bool get hasMediaSession => true;

  @override
  bool get hasTray => false;

  @override
  bool get hasFloatLyric => true;

  @override
  bool get hasNativeFileDialog => false;

  @override
  bool get hasNativeDirectoryDialog => true;

  @override
  bool get hasPluginFilePicker => true;

  @override
  Future<String?> pickDirectory({String? initial}) =>
      _invoke<String>('pickDirectory', {'initial': initial ?? ''});

  @override
  Future<bool> openDirectory(String path) async =>
      await _invoke<bool>('openFolder', {'path': path}) ?? false;

  @override
  Future<bool> hasAllFilesAccess() async =>
      await _invoke<bool>('hasAllFilesAccess') ?? false;

  @override
  Future<bool> requestAllFilesAccess() async =>
      await _invoke<bool>('requestAllFilesAccess') ?? false;

  @override
  Future<Map<String, String>?> pickPluginFile() async {
    final raw = await _invoke<Map<Object?, Object?>>('pickPluginFile');
    if (raw == null) return null;
    final name = (raw['name'] ?? 'plugin.js').toString();
    final content = (raw['content'] ?? '').toString();
    if (content.isEmpty) return null;
    return {'name': name, 'content': content};
  }

  @override
  Future<bool> openExternalUrl(String url) async =>
      await _invoke<bool>('openUrl', {'url': url}) ?? false;

  @override
  Future<bool> openMvVideo({
    required String url,
    required String title,
    Map<String, String> headers = const {},
  }) async =>
      await _invoke<bool>('openMv', {
        'url': url,
        'title': title,
        'headers': headers,
      }) ??
      false;

  @override
  Future<String?> installApk(String path) =>
      _invoke<String>('installApk', {'path': path});

  @override
  bool get hasSystemIdle => false;

  @override
  bool get hasSleepSound => true;

  @override
  Future<bool> startSleepSound() async {
    _sleepLevel = null;
    return await _invoke<bool>('sleepMicStart') ?? false;
  }

  @override
  Future<void> stopSleepSound() async {
    _sleepLevel = null;
    await _invoke<Object?>('sleepMicStop');
  }

  @override
  double? takeSleepSoundLevel() => _sleepLevel;

  // ---------------------------------------------------------------- 进程与窗口

  @override
  bool singleInstance() => true;

  @override
  void start({bool closeToTray = true}) {}

  @override
  void setCloseToTray(bool v) {}

  @override
  bool trayAlive() => false;

  @override
  bool mainVisible() => true;

  @override
  void showMain() {}

  @override
  void setTip(String text) {}

  @override
  String? takeOpenPath() => null;

  @override
  Future<List<String>> takeOpenPaths() async {
    await _drainIncoming();
    if (_pendingOpenPaths.isEmpty) return const <String>[];
    final out = List<String>.from(_pendingOpenPaths);
    _pendingOpenPaths.clear();
    return out;
  }

  @override
  List<String> takeOpenErrors() {
    if (_pendingOpenErrors.isEmpty) return const <String>[];
    final out = List<String>.from(_pendingOpenErrors);
    _pendingOpenErrors.clear();
    return out;
  }

  // ---------------------------------------------------------------- 系统均衡器

  @override
  bool get hasSystemEqualizer => true;

  @override
  Future<SystemEqualizerResult> applySystemEqualizer({
    required int sessionId,
    required bool enabled,
    required List<int> gains,
    required List<int> frequencies,
  }) async {
    try {
      final raw = await _channel.invokeMethod<Object?>('setEqualizer', {
        'sessionId': sessionId,
        'enabled': enabled,
        'gains': gains,
        'frequencies': frequencies,
      });
      if (raw is Map) {
        final levels = <int>[];
        final rawLevels = raw['bandLevels'];
        if (rawLevels is List) {
          for (final v in rawLevels) {
            if (v is num) levels.add(v.toInt());
          }
        }
        final error = raw['error'];
        return SystemEqualizerResult(
          ok: raw['ok'] == true,
          error: error is String && error.trim().isNotEmpty ? error : null,
          sessionId: (raw['sessionId'] as num?)?.toInt(),
          nativeBandCount: (raw['nativeBandCount'] as num?)?.toInt(),
          minMb: (raw['minMb'] as num?)?.toInt(),
          maxMb: (raw['maxMb'] as num?)?.toInt(),
          bandLevels: levels,
          detail: raw['detail']?.toString(),
        );
      }
      return SystemEqualizerResult.failed('当前设备不支持系统均衡器', detail: '返回结果格式无效');
    } on PlatformException catch (e) {
      return SystemEqualizerResult.failed(
        (e.message?.trim().isNotEmpty ?? false)
            ? e.message!.trim()
            : '当前设备不支持系统均衡器',
        detail: e.code,
      );
    } catch (e) {
      return SystemEqualizerResult.failed('当前设备不支持系统均衡器', detail: e.toString());
    }
  }

  @override
  Future<void> releaseSystemEqualizer() async {
    try {
      await _channel.invokeMethod<Object?>('releaseEqualizer');
    } catch (_) {}
  }

  // ---------------------------------------------------------------- 媒体会话

  @override
  bool mediaInit() {
    _fire('mediaInit');
    return true;
  }

  @override
  void mediaUpdate(String title, String artist, String album, int durationMs,
      [String coverUrl = '']) {
    _fire('mediaUpdate', {
      'title': title,
      'artist': artist,
      'album': album,
      'durationMs': durationMs,
      'coverUrl': coverUrl,
    });
  }

  @override
  void mediaStatus(bool playing) {
    _fire('mediaStatus', {'playing': playing});
  }

  @override
  void mediaPosition(int posMs, int durationMs) {
    _fire('mediaPosition', {'posMs': posMs, 'durationMs': durationMs});
  }

  @override
  void mediaThumb(Uint8List bytes) {
    _fire('mediaThumb', bytes);
  }

  @override
  int takeMediaAction() => _actions.isEmpty ? 0 : _actions.removeFirst();

  @override
  int takeMediaSeekMs() {
    final v = _seekMs;
    _seekMs = 0;
    return v;
  }

  @override
  void mediaShutdown() {
    _fire('mediaShutdown');
  }

  // ---------------------------------------------------------------- 悬浮歌词

  @override
  Future<bool> floatEnsurePermission() async {
    final ok = await _invoke<bool>('ensureOverlayPermission');
    return ok ?? false;
  }

  @override
  bool floatStart({int x = -1, int y = -1, int w = 860, int h = 120}) {
    if (_floatAlive) return true;
    _floatAlive = true;
    unawaited(_invoke<bool>('floatStart', {
      'x': x,
      'y': y,
      'w': w,
      'h': h,
    }).then((ok) {
      if (ok == false) _floatAlive = false;
    }));
    return true;
  }

  @override
  void floatUpdate(String main, String sub) => floatUpdateEx(main, sub, 0);

  @override
  void floatUpdateEx(String main, String sub, double progress,
      {bool wordTiming = true}) {
    if (!_floatAlive) return;
    _pendingMain = main;
    _pendingSub = sub;
    _pendingWordTiming = wordTiming;
    _pendingProgress = wordTiming ? progress.clamp(0.0, 1.0) : 1.0;
    final now = DateTime.now().millisecondsSinceEpoch;
    const minInterval = 32; // ~30Hz：配合悬浮窗 Choreographer 插值，肉眼连续不跳段
    final wait = minInterval - (now - _lastFloatSendMs);
    if (wait <= 0) {
      _flushFloat();
    } else {
      _floatThrottle ??= Timer(Duration(milliseconds: wait), () {
        _floatThrottle = null;
        _flushFloat();
      });
    }
  }

  void _flushFloat() {
    if (!_floatAlive) return;
    _lastFloatSendMs = DateTime.now().millisecondsSinceEpoch;
    _fire('floatUpdate', {
      'main': _pendingMain,
      'sub': _pendingSub,
      'progress': _pendingProgress,
      'wordTiming': _pendingWordTiming,
    });
  }

  @override
  void floatSetPos(int x, int y) {
    _fire('floatSetPos', {'x': x, 'y': y});
  }

  @override
  void floatStop() {
    _floatAlive = false;
    _floatThrottle?.cancel();
    _floatThrottle = null;
    _fire('floatStop');
  }

  @override
  bool floatAlive() => _floatAlive;

  @override
  void floatSetConfig({
    int fontSize = 22,
    int opacity = 100,
    bool showSub = true,
    bool onTop = true,
    int style = 1,
    int weight = 2,
    bool locked = false,
  }) {
    _fire('floatConfig', {
      'fontSize': fontSize,
      'opacity': opacity,
      'showSub': showSub,
      'onTop': onTop,
      'style': style,
      'weight': weight,
      'locked': locked,
    });
  }

  @override
  Map<String, int>? floatGetConfig() => null;

  /// Flutter 侧颜色是 0xBBGGRR（R 在最低字节），Android 侧要 ARGB。
  int _toArgb(int rgb) {
    final r = rgb & 0xFF;
    final g = (rgb >> 8) & 0xFF;
    final b = (rgb >> 16) & 0xFF;
    return 0xFF000000 | (r << 16) | (g << 8) | b;
  }

  @override
  bool floatSetColors({required int base, required int hi, required int sub}) {
    _fire('floatColors', {
      'base': _toArgb(base),
      'hi': _toArgb(hi),
      'sub': _toArgb(sub),
    });
    return true;
  }

  // ---------------------------------------------------------------- 平台细节

  @override
  String? systemFontFace() => null;

  @override
  String? systemFontFile() => null;

  @override
  void quietA11y() {}
}
