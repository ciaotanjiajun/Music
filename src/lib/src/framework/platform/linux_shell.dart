import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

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
/// 媒体会话（MPRIS）、悬浮歌词等仍沿用 [NoopShell] 的安全降级。
class LinuxShell extends NoopShell {
  LinuxShell() {
    _channel.setMethodCallHandler(_onNativeCall);
  }

  static const MethodChannel _channel = MethodChannel('music/linux_shell');

  final List<int> _actions = <int>[];
  bool _trayReady = false;
  bool _mainVisible = true;

  Future<dynamic> _onNativeCall(MethodCall call) async {
    switch (call.method) {
      case 'trayAction':
        final code = call.arguments;
        if (code is int) _actions.add(code);
        break;
      case 'visibility':
        _mainVisible = call.arguments == true;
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
  int takeMediaAction() => _actions.isEmpty ? 0 : _actions.removeAt(0);

  Future<bool> _xdgOpen(String target) async {
    final t = target.trim();
    if (t.isEmpty) return false;
    try {
      await Process.start(
        'xdg-open',
        [t],
        mode: ProcessStartMode.detached,
      );
      return true;
    } catch (_) {
      return false;
    }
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
