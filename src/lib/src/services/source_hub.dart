import 'package:flutter/foundation.dart';

import '../framework/source/music_source.dart';

/// 当前音乐源的登记处。
///
/// 界面只从这里取源，不 import 任何具体实现。启动时由 `main` 装配一次。
///
/// **在线能力由插件提供，插件缺席即能力不存在**：
/// - [hasOnlineSource] 是界面判断在线分组是否成立的唯一依据；
/// - 插件缺席时在线源门面的在线方法直接抛错，主程序无内置实现；
/// - 变化通过 [onlineVersion] 广播，界面据此重算导航结构。
class SourceHub {
  SourceHub._();
  static final SourceHub instance = SourceHub._();

  MusicSource? _current;
  bool _online = false;

  MusicSource? get current => _current;

  bool get ready => _current != null;

  /// 是否存在可用的在线源（当前指已启动成功的在线源插件）。
  bool get hasOnlineSource => _online;

  /// 在线源可用性版本号：每次翻转自增，供界面 `addListener` 重建导航。
  final ValueNotifier<int> onlineVersion = ValueNotifier<int>(0);

  void install(MusicSource source) => _current = source;

  /// 由装配层在插件启停后调用；重复设置同一值不广播。
  void setOnline(bool value) {
    if (_online == value) return;
    _online = value;
    onlineVersion.value++;
  }

  /// 已装配的源；未装配时抛错（属于装配错误，不该静默降级）。
  MusicSource get require =>
      _current ?? (throw StateError('音乐源未装配：请检查 main 里的 SourceHub.install'));
}
