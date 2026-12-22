import 'dart:io';

import '../../services/mv_header_relay.dart';
import 'noop_shell.dart';

/// Linux 是否启用本壳层（仅桌面 Linux；其它平台继续走 NoopShell / WindowsShell / AndroidShell）。
bool get linuxShellSupported => Platform.isLinux;

/// Linux 桌面壳层。
///
/// 媒体会话（MPRIS）、托盘、悬浮歌词等仍沿用 [NoopShell] 的安全降级；
/// 这里只补上能通过 freedesktop 约定（`xdg-open`）完成的部分：
/// 打开外部链接、在文件管理器里打开目录、交给系统默认播放器播放 MV
/// （带 headers 时先用本机回环转发 [MvHeaderRelay] 补请求头）。
class LinuxShell extends NoopShell {
  @override
  String get id => 'linux';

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
