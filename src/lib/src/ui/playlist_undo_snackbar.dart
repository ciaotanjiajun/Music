/// 歌单页的「撤销」SnackBar 构建器（续60，纯构建、可 widget test）。
///
/// 为什么单独抽出来：`local_playlist_page.dart` 拖着播放器与平台插件，widget
/// test 一碰就拖进在线侧（红线 65），所以页面上的 SnackBar 从来没法被自动验证。
/// 把「文案 + 撤销按钮 + 停留时长」这段纯构建抽成公开函数，就能在 `flutter test`
/// 里真的泵出来、真的点一下「撤销」——按钮画没画出来、点了回不回调，都有证据。
library;

import 'package:flutter/material.dart';

import '../library/relink_flow.dart';

/// 把一条 [RelinkNotice] 包成 SnackBar。
///
/// - `canUndo` 且给了 [onUndo] 才挂「撤销」动作：两者缺一都不挂一个点了没反应
///   的按钮（与清单里 `_NoticeBar` 的兜底口径一致）；
/// - 停留时长走 [snackSecondsFor]：可撤销 8 秒、被动提示按 `notice.seconds`
///   （缺省 4 秒）——SnackBar 不能像清单内提示条那样常驻。
SnackBar playlistUndoSnackBar(RelinkNotice notice, {VoidCallback? onUndo}) {
  return SnackBar(
    content: Text(notice.message),
    behavior: SnackBarBehavior.floating,
    duration: Duration(seconds: snackSecondsFor(notice)),
    action: notice.canUndo && onUndo != null
        ? SnackBarAction(label: '撤销', onPressed: onUndo)
        : null,
  );
}