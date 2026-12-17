/// Android 运行时权限入口（仅移动端生效）。
///
/// Android 13（API 33）起读取本地音频需要 `READ_MEDIA_AUDIO`，Android 12 及以下
/// 需要 `READ_EXTERNAL_STORAGE`。两者都是运行时权限，必须在扫描曲库前向用户申请；
/// 原生侧由 `MainActivity` 的 `music/platform` 方法通道统一处理并同步返回结果。
library;

import 'dart:io';

import 'package:flutter/services.dart';

const MethodChannel _channel = MethodChannel('music/platform');

/// 申请本地音频读取权限。非 Android 直接返回 true；用户拒绝或通道异常返回 false，
/// 调用方不得因此阻塞启动（只是扫描不到公共音乐目录）。
Future<bool> requestAndroidAudioPermission() async {
  if (!Platform.isAndroid) return true;
  try {
    final granted = await _channel.invokeMethod<bool>('requestAudioPermission');
    return granted ?? false;
  } catch (_) {
    return false;
  }
}