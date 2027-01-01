import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';

import '../../services/float_lyric_service.dart';
import '../../services/mv_header_relay.dart';
import 'noop_shell.dart';

/// Linux 是否启用本壳层（仅桌面 Linux；其它平台继续走 NoopShell / WindowsShell / AndroidShell）。
bool get linuxShellSupported => Platform.isLinux;

/// Linux 桌面壳层。
///
/// 系统托盘 / 关闭到托盘 / 托盘菜单（打开、播放暂停、上一首、下一首、退出）
/// 由原生 runner（GTK + StatusNotifierItem，缺库时退 GtkStatusIcon）通过
/// `music/linux_shell` 通道提供；
/// 打开外部链接、在文件管理器里打开目录、交给系统默认播放器播放 MV 走
/// `xdg-open`（带 headers 时先用本机回环转发 [MvHeaderRelay] 补请求头）。
/// 悬浮歌词由原生独立透明置顶 GTK 窗（Cairo/Pango 逐字卡拉 OK）实现，
/// 与 Windows 版对齐：拖动吸附、锁定鼠标穿透、右键菜单、样式配置回传。
class LinuxShell extends NoopShell {
  LinuxShell({
    Future<void> Function(String executable, List<String> arguments)?
        startDetached,
  }) : _startDetached = startDetached ?? _defaultStartDetached {
    _mediaActions = StreamController<int>.broadcast(
      sync: true,
      onListen: () => scheduleMicrotask(_flushMediaActions),
    );
    _channel.setMethodCallHandler(_onNativeCall);
  }

  void _flushMediaActions() {
    while (_actions.isNotEmpty && _mediaActions.hasListener) {
      _mediaActions.add(_actions.removeAt(0));
    }
  }

  final Future<void> Function(String executable, List<String> arguments)
      _startDetached;

  static Future<void> _defaultStartDetached(
    String executable,
    List<String> arguments,
  ) =>
      Process.start(
        executable,
        arguments,
        mode: ProcessStartMode.detached,
      );

  static const MethodChannel _channel = MethodChannel('music/linux_shell');

  final List<int> _actions = <int>[];
  late final StreamController<int> _mediaActions;
  bool _trayReady = false;
  bool _mainVisible = true;
  int _seekMs = 0;

  // ------------------------------------------------------------ 悬浮歌词状态
  bool _floatAlive = false;
  String _floatMain = '';
  String _floatSub = '';
  double _floatProgress = 0;
  bool _floatWordTiming = true;
  Timer? _floatThrottle;
  int _lastFloatSendMs = 0;
  int _floatX = 0;
  int _floatY = 0;
  final Map<String, int> _floatCfg = <String, int>{
    'fontSize': 22,
    'opacity': 100,
    'showSub': 0,
    'onTop': 0,
    'style': 1,
    'weight': 2,
    'locked': 0,
  };

  Future<dynamic> _onNativeCall(MethodCall call) async {
    switch (call.method) {
      case 'trayAction':
        final code = call.arguments;
        if (code is int && code != 0) {
          if (_mediaActions.hasListener) {
            _mediaActions.add(code);
          } else {
            _actions.add(code);
          }
        }
        break;
      case 'visibility':
        _mainVisible = call.arguments == true;
        break;
      case 'floatMoved':
        if (call.arguments is Map) {
          final m = call.arguments as Map;
          final x = m['x'];
          final y = m['y'];
          if (x is int && y is int) {
            _floatX = x;
            _floatY = y;
          }
        }
        break;
      case 'mediaSeek':
        if (call.arguments is int) _seekMs = call.arguments as int;
        break;
      case 'floatLockChanged':
        if (call.arguments is bool) {
          _floatCfg['locked'] = (call.arguments as bool) ? 1 : 0;
        }
        break;
      case 'floatClosed':
        if (_floatAlive) {
          _floatAlive = false;
          _floatThrottle?.cancel();
          _floatThrottle = null;
          FloatLyricService.instance.handleNativeClosed();
        }
        break;
    }
    return null;
  }

  Future<T?> _invoke<T>(String method, [dynamic args]) async {
    try {
      return await _channel.invokeMethod<T>(method, args);
    } catch (_) {
      return null;
    }
  }

  @override
  String get id => 'linux';

  @override
  bool get hasTray => _trayReady;

  @override
  void start({bool closeToTray = true}) {
    unawaited(_invoke<bool>('start', <String, dynamic>{
      'closeToTray': closeToTray,
    }).then((ok) => _trayReady = ok == true));
  }

  @override
  void setCloseToTray(bool v) {
    unawaited(_invoke<void>('setCloseToTray', v));
  }

  @override
  bool trayAlive() => _trayReady;

  @override
  bool mainVisible() => _mainVisible;

  @override
  void showMain() {
    _mainVisible = true;
    unawaited(_invoke<void>('showMain'));
  }

  @override
  void setTip(String text) {
    unawaited(_invoke<void>('setTip', text));
  }

  @override
  Stream<int> get mediaActions => _mediaActions.stream;

  @override
  int takeMediaAction() => _actions.isEmpty ? 0 : _actions.removeAt(0);

  @override
  int takeMediaSeekMs() {
    final v = _seekMs;
    _seekMs = 0;
    return v;
  }

  // ---------------------------------------------------------------- 媒体会话

  @override
  bool get hasMediaSession => true;

  @override
  bool mediaInit() {
    unawaited(_invoke<bool>('mediaInit'));
    return true;
  }

  @override
  void mediaUpdate(String title, String artist, String album, int durationMs,
      [String coverUrl = '']) {
    unawaited(
      _invoke<void>('mediaUpdate', <String, dynamic>{
        'title': title,
        'artist': artist,
        'album': album,
        'durationMs': durationMs,
        'coverUrl': coverUrl,
      }),
    );
  }

  @override
  void mediaStatus(bool playing) {
    unawaited(_invoke<void>('mediaStatus', playing));
  }

  @override
  void mediaPosition(int posMs, int durationMs) {
    unawaited(
      _invoke<void>('mediaPosition', <String, dynamic>{
        'posMs': posMs,
        'durationMs': durationMs,
      }),
    );
  }

  @override
  void mediaThumb(Uint8List bytes) {
    if (bytes.isEmpty) return;
    unawaited(_invoke<void>('mediaThumb', bytes));
  }

  @override
  void mediaShutdown() {
    unawaited(_invoke<void>('mediaShutdown'));
  }

  /// 依次尝试 freedesktop 工具：xdg-open 优先，其次 gio open、kde-open5、
  /// exo-open。Process.start 成功只代表进程已启动，全部失败才返回 false。
  Future<bool> _xdgOpen(String target) async {
    final t = target.trim();
    if (t.isEmpty) return false;
    const candidates = <(String, List<String> Function(String))>[
      ('xdg-open', _singleTarget),
      ('gio', _gioOpenArgs),
      ('kde-open5', _singleTarget),
      ('exo-open', _singleTarget),
    ];
    for (final (exe, buildArgs) in candidates) {
      try {
        await _startDetached(exe, buildArgs(t));
        return true;
      } on ProcessException {
        continue;
      } catch (_) {
        continue;
      }
    }
    return false;
  }

  static List<String> _singleTarget(String target) => <String>[target];
  static List<String> _gioOpenArgs(String target) => <String>['open', target];

  // ---------------------------------------------------------------- 悬浮歌词

  @override
  bool get hasFloatLyric => true;

  @override
  bool floatStart({int x = -1, int y = -1, int w = 860, int h = 120}) {
    if (_floatAlive) return true;
    _floatAlive = true;
    _floatX = x;
    _floatY = y;
    _floatMain = '';
    _floatSub = '';
    _floatProgress = 0;
    unawaited(
      _invoke<bool>('floatStart', <String, dynamic>{
        'x': x,
        'y': y,
        'w': w,
        'h': h,
      }).then((ok) {
        if (ok != true) _floatAlive = false;
      }),
    );
    return true;
  }

  @override
  void floatUpdate(String main, String sub) => floatUpdateEx(main, sub, 0);

  @override
  void floatUpdateEx(String main, String sub, double progress,
      {bool wordTiming = true}) {
    if (!_floatAlive) return;
    _floatMain = main;
    _floatSub = sub;
    _floatWordTiming = wordTiming;
    _floatProgress = wordTiming ? progress.clamp(0.0, 1.0) : 1.0;
    final now = DateTime.now().millisecondsSinceEpoch;
    const minInterval = 32; // ~30Hz，避免 60fps 歌词 tick 刷爆平台通道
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
    unawaited(
      _invoke<void>('floatUpdate', <String, dynamic>{
        'main': _floatMain,
        'sub': _floatSub,
        'progress': _floatProgress,
        'wordTiming': _floatWordTiming,
      }),
    );
  }

  @override
  void floatSetPos(int x, int y) {
    _floatX = x;
    _floatY = y;
    if (!_floatAlive) return;
    unawaited(
      _invoke<void>('floatSetPos', <String, dynamic>{'x': x, 'y': y}),
    );
  }

  @override
  void floatStop() {
    _floatAlive = false;
    _floatThrottle?.cancel();
    _floatThrottle = null;
    unawaited(_invoke<void>('floatStop'));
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
    _floatCfg['fontSize'] = fontSize;
    _floatCfg['opacity'] = opacity;
    _floatCfg['showSub'] = showSub ? 1 : 0;
    _floatCfg['onTop'] = onTop ? 1 : 0;
    _floatCfg['style'] = style;
    _floatCfg['weight'] = weight;
    _floatCfg['locked'] = locked ? 1 : 0;
    unawaited(
      _invoke<void>('floatSetConfig', <String, dynamic>{
        'fontSize': fontSize,
        'opacity': opacity,
        'showSub': showSub,
        'onTop': onTop,
        'style': style,
        'weight': weight,
        'locked': locked,
      }),
    );
  }

  @override
  Map<String, int>? floatGetConfig() {
    if (!_floatAlive) return null;
    return <String, int>{
      ..._floatCfg,
      'x': _floatX,
      'y': _floatY,
    };
  }

  @override
  bool floatSetColors({required int base, required int hi, required int sub}) {
    unawaited(
      _invoke<void>('floatSetColors', <String, dynamic>{
        'base': base,
        'hi': hi,
        'sub': sub,
      }),
    );
    return true;
  }

  @override
  Future<bool> openExternalUrl(String url) => _xdgOpen(url);

  @override
  Future<bool> openDirectory(String path) => _xdgOpen(path);

  @override
  Future<bool> openMvVideo({
    required String url,
    required String title,
    Map<String, String> headers = const {},
  }) async {
    final target = url.trim();
    if (target.isEmpty) return false;
    var openUrl = target;
    if (headers.isNotEmpty) {
      final local = await MvHeaderRelay.instance.wrap(target, headers);
      if (local == null) return false;
      openUrl = local;
    }
    return _xdgOpen(openUrl);
  }
}
