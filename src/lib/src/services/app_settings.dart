import 'package:flutter/foundation.dart';

import '../app_version.dart';
import '../library/lyric_font_size.dart';
import 'business_core.dart';
import 'profile_store.dart';

/// 应用偏好设置唯一入口：业务规则、夹取、互斥与持久化全部在 Rust `storage`。
/// Dart 仅缓存 Rust 返回的有效值快照供界面读取并转发用户修改。
class AppSettings extends ChangeNotifier {
  AppSettings._();
  static final AppSettings instance = AppSettings._();

  static const String updateChannelStable = 'stable';
  static const String updateChannelBeta = 'beta';

  Map<String, dynamic> _s = const <String, dynamic>{};

  Map<String, dynamic> _call(String action, Map<String, dynamic> payload) {
    final env = BusinessCore.instance.command('storage', action, payload);
    if (env['ok'] != true) {
      throw StateError('storage.$action 失败：${env['error']}');
    }
    return Map<String, dynamic>.from(env['result'] as Map);
  }

  void _adopt(Map<String, dynamic> result) {
    final s = result['settings'];
    if (s is Map) {
      _s = Map<String, dynamic>.from(s);
      ProfileStore.instance.syncExternalSettings(_s);
    }
  }

  Future<void> _patch(Map<String, dynamic> patch, {bool notify = true}) async {
    final r = _call('appSettingsPatch', {
      'patch': patch,
      'debug': AppVersion.isDebug,
    });
    _adopt(r);
    if (notify) notifyListeners();
  }

  int get qualityBr => (_s['qualityBr'] as num?)?.toInt() ?? 320000;
  bool get smartFade => _s['smartFade'] == true;
  bool get fadeInOut => _s['fadeInOut'] == true;
  int get fadeDurationSeconds => (_s['fadeDurationSeconds'] as num?)?.toInt() ?? 6;
  bool get showTranslation => _s['showTranslation'] == true;
  bool get showRomaji => _s['showRomaji'] == true;
  double get lyricFontSize => (_s['lyricFontSize'] as num?)?.toDouble() ?? kLyricFontSizeDefault;
  bool get floatLyric => _s['floatLyric'] == true;
  int get floatStyle => (_s['floatStyle'] as num?)?.toInt() ?? 1;
  double get floatFontSize => (_s['floatFontSize'] as num?)?.toDouble() ?? 22;
  bool get floatShowSub => _s['floatShowSub'] == true;
  double get floatOpacity => (_s['floatOpacity'] as num?)?.toDouble() ?? 1.0;
  bool get floatOnTop => _s['floatOnTop'] == true;
  int get floatWeight => (_s['floatWeight'] as num?)?.toInt() ?? 2;
  bool get floatLocked => _s['floatLocked'] == true;
  int? get floatPosX => (_s['floatPosX'] as num?)?.toInt();
  int? get floatPosY => (_s['floatPosY'] as num?)?.toInt();
  bool get monet => _s['monet'] == true;
  String get coverStyle => _s['coverStyle'] as String? ?? 'square';
  bool get coverSpin => _s['coverSpin'] == true;
  bool get closeToTray => _s['closeToTray'] == true;
  List<String> get localSearchHistory => List<String>.unmodifiable(
      (_s['localSearchHistory'] as List? ?? const []).cast<String>());
  bool get simultaneousPlayback => _s['simultaneousPlayback'] == true;
  String get updateChannel =>
      _s['updateChannel'] == updateChannelBeta ? updateChannelBeta : updateChannelStable;
  bool get isBetaUpdateChannel => updateChannel == updateChannelBeta;
  bool get updateNotifications => _s['updateNotifications'] != false;
  bool get audioCacheEnabled => _s['audioCacheEnabled'] == true;
  int get audioCacheLimitMb => (_s['audioCacheLimitMb'] as num?)?.toInt() ?? 2048;
  bool get autoSourceEnabled => _s['autoSourceEnabled'] != false;
  bool get replayGainEnabled => _s['replayGainEnabled'] == true;

  Future<void> load() async {
    final r = _call('appSettingsSnapshot', {'debug': AppVersion.isDebug});
    _adopt(r);
  }

  Future<void> setQualityBr(int v) => _patch({'qualityBr': v});
  Future<void> setSmartFade(bool v) => _patch({'smartFade': v});
  Future<void> setFadeInOut(bool v) => _patch({'fadeInOut': v});
  Future<void> setFadeDurationSeconds(int v) => _patch({'fadeDurationSeconds': v});
  Future<void> setShowTranslation(bool v) => _patch({'showTranslation': v});
  Future<void> setShowRomaji(bool v) => _patch({'showRomaji': v});
  Future<void> setLyricFontSize(double v) => _patch({'lyricFontSize': v});
  Future<void> setFloatLyric(bool v) => _patch({'floatLyric': v});
  Future<void> setFloatStyle(int v) => _patch({'floatStyle': v});
  Future<void> setFloatFontSize(double v) => _patch({'floatFontSize': v});
  Future<void> setFloatShowSub(bool v) => _patch({'floatShowSub': v});
  Future<void> setFloatOpacity(double v) => _patch({'floatOpacity': v});
  Future<void> setFloatWeight(int v) => _patch({'floatWeight': v});
  Future<void> setFloatLocked(bool v) => _patch({'floatLocked': v});
  Future<void> setFloatPos(int x, int y) =>
      _patch({'floatPos': {'x': x, 'y': y}}, notify: false);
  Future<void> setFloatOnTop(bool v) => _patch({'floatOnTop': v});
  Future<void> setMonet(bool v) => _patch({'monet': v});
  Future<void> setCoverStyle(String v) => _patch({'coverStyle': v});
  Future<void> setCoverSpin(bool v) => _patch({'coverSpin': v});
  Future<void> setCloseToTray(bool v) => _patch({'closeToTray': v});
  Future<void> setSimultaneousPlayback(bool v) => _patch({'simultaneousPlayback': v});
  Future<void> setAudioCacheEnabled(bool v) => _patch({'audioCacheEnabled': v});
  Future<void> setAudioCacheLimitMb(int v) => _patch({'audioCacheLimitMb': v});
  Future<void> setAutoSourceEnabled(bool v) => _patch({'autoSourceEnabled': v});
  Future<void> setReplayGainEnabled(bool v) => _patch({'replayGainEnabled': v});
  Future<void> setUpdateChannel(String v) => _patch({'updateChannel': v});
  Future<void> setUpdateNotifications(bool v) => _patch({'updateNotifications': v});

  Future<void> addLocalSearchHistory(String query) async {
    final before = localSearchHistory;
    await _patch({'addLocalSearch': query}, notify: false);
    if (listEquals(localSearchHistory, before)) return;
    notifyListeners();
  }

  Future<void> removeLocalSearchHistory(String query) async {
    final before = localSearchHistory;
    await _patch({'removeLocalSearch': query}, notify: false);
    if (listEquals(localSearchHistory, before)) return;
    notifyListeners();
  }

  Future<void> clearLocalSearchHistory() async {
    if (localSearchHistory.isEmpty) return;
    await _patch({'localSearchHistory': const <String>[]});
  }
}
