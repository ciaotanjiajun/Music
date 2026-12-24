/// 外部链接 / 系统设置页的统一平台分发。
///
/// 只有 Windows 允许调用 `explorer.exe`（打开 `ms-settings:` 或外部链接）；
/// Android / Linux / macOS 一律交给 [PlatformShell.openExternalUrl]，由各平台
/// 壳层用 ACTION_VIEW / xdg-open / open 打开。Windows 失败时返回错误原因，
/// 由界面提示用户，不吞异常。
library;

import 'dart:io';

import 'package:flutter/foundation.dart';

import 'platform_shell.dart';

class PlatformLinkResult {
  const PlatformLinkResult.ok() : ok = true, error = null;
  const PlatformLinkResult.failed([this.error]) : ok = false;

  final bool ok;
  final String? error;
}

typedef ProcessStartCallback = Future<Process> Function(
  String executable,
  List<String> arguments,
);

/// 测试可注入；生产环境用 `Process.start`。
ProcessStartCallback platformLinkProcessStart = Process.start;

/// 当前平台是否应该走 Windows 的 explorer.exe。
/// 使用 [defaultTargetPlatform] 而不是 `dart:io`，便于在测试里覆盖平台。
bool get usesWindowsExplorer =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

/// 打开外部链接或系统设置 URI。
Future<PlatformLinkResult> openPlatformLink(
  String uri, {
  PlatformShell? shell,
  TargetPlatform? platform,
  ProcessStartCallback? processStart,
}) async {
  final target = uri.trim();
  if (target.isEmpty) return const PlatformLinkResult.failed();
  final effectivePlatform = platform ?? defaultTargetPlatform;
  if (effectivePlatform == TargetPlatform.windows) {
    try {
      await (processStart ?? platformLinkProcessStart)(
        'explorer.exe',
        <String>[target],
      );
      return const PlatformLinkResult.ok();
    } catch (e) {
      return PlatformLinkResult.failed(e.toString());
    }
  }
  final actualShell = shell ?? PlatformShell.instance;
  final ok = await actualShell.openExternalUrl(target);
  return ok
      ? const PlatformLinkResult.ok()
      : const PlatformLinkResult.failed();
}