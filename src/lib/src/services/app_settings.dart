import 'package:flutter/foundation.dart';

import '../app_version.dart';
import '../library/local_search_history.dart' as search_history;
import '../library/lyric_font_size.dart';
import 'profile_store.dart';

/// 应用偏好设置（唯一持久化入口）。
///
/// 从在线源客户端里抽出来的：音质、智能过渡、歌词译文、悬浮歌词、
/// 莫奈取色、封面样式、关闭到托盘 —— 这些是**界面偏好**，与"从哪个源取歌"
/// 没有关系，放在网络客户端里会让换源时连带重写一遍设置页。
///
/// 键名保持 `app_*` 前缀不变，避免升级后用户设置全部丢失。
class AppSettings extends ChangeNotifier {
  AppSettings._();
  static final AppSettings instance = AppSettings._();

  static const _kQuality = 'app_quality_br';
  static const _kSmartFade = 'app_smart_fade';
  static const _kFadeInOut = 'app_fade_in_out';
  static const _kFadeDuration = 'app_fade_duration';
  static const _kShowTranslation = 'app_show_translation';
  static const _kShowRomaji = 'app_show_romaji';
  static const _kLyricFontSize = 'app_lyric_font_size';
  static const _kFloatLyric = 'app_float_lyric';
  static const _kFloatStyle = 'app_float_style';
  static const _kFloatFontSize = 'app_float_font_size';
  static const _kFloatShowSub = 'app_float_show_sub';
  static const _kFloatOpacity = 'app_float_opacity';
  static const _kFloatOnTop = 'app_float_on_top';
  static const _kFloatWeight = 'app_float_weight';
  static const _kFloatLocked = 'app_float_locked';
  static const _kFloatX = 'app_float_x';
  static const _kFloatY = 'app_float_y';
  static const _kMonet = 'app_monet';
  static const _kCoverStyle = 'app_cover_style';
  static const _kCoverSpin = 'app_cover_spin';
  static const _kCloseToTray = 'app_close_to_tray';
  static const _kLocalSearchHistory = 'app_local_search_history';
  static const _kMixAudio = 'app_mix_audio';
  static const _kUpdateChannel = 'app_update_channel';
  static const _kUpdateNotifications = 'app_update_notifications';
  static const _kAudioCacheEnabled = 'app_audio_cache_enabled';
  static const _kAudioCacheLimitMb = 'app_audio_cache_limit_mb';
  static const _kNetworkUpdateMode = 'app_network_update_mode';
  static const _kNetworkCustomProxy = 'app_network_custom_proxy';
  static const _kNetworkDomesticMode = 'app_network_domestic_mode';
  static const _kNetworkOverseasMode = 'app_network_overseas_mode';

  /// 更新 / 插件下载代理模式。
  static const String networkUpdateAuto = 'auto';
  static const String networkUpdateSystem = 'system';
  static const String networkUpdateCustom = 'custom';
  static const String networkUpdateDirect = 'direct';

  /// 国内音源代理模式：默认强制直连，只有显式选择跟随系统代理才走代理。
  static const String networkDomesticDirect = 'direct';
  static const String networkDomesticFollowSystem = 'system';

  /// 海外音源代理模式。
  static const String networkOverseasAuto = 'auto';
  static const String networkOverseasProxy = 'proxy';
  static const String networkOverseasDirect = 'direct';

  /// 更新渠道取值：稳定版只认正式 Release；测试版同时接收 Pre-release。
  static const String updateChannelStable = 'stable';
  static const String updateChannelBeta = 'beta';

  int _qualityBr = 320000;
  bool _smartFade = false;
  bool _fadeInOut = false;
  int _fadeDurationSeconds = 6;
  bool _showTranslation = false;
  bool _showRomaji = false;
  double _lyricFontSize = kLyricFontSizeDefault;
  bool _floatLyric = false;
  int _floatStyle = 1;
  double _floatFontSize = 22;
  bool _floatShowSub = false;
  double _floatOpacity = 1.0;
  bool _floatOnTop = false;
  int _floatWeight = 2;
  bool _floatLocked = false;
  int? _floatPosX;
  int? _floatPosY;
  bool _monet = false;
  String _coverStyle = 'square';
  bool _coverSpin = false;
  bool _closeToTray = false;
  List<String> _localSearchHistory = const <String>[];
  bool _mixAudio = false;
  String _updateChannel =
      AppVersion.isDebug ? updateChannelBeta : updateChannelStable;
  bool _updateNotifications = true;
  bool _audioCacheEnabled = false;
  int _audioCacheLimitMb = 2048;
  String _networkUpdateMode = networkUpdateAuto;
  String _networkCustomProxy = '';
  String _networkDomesticMode = networkDomesticDirect;
  String _networkOverseasMode = networkOverseasAuto;

  /// 播放音质（码率上限，无损 = 999000）。
  int get qualityBr => _qualityBr;

  /// 智能过渡：曲末自动预载并交叠衔接下一首，让歌曲丝滑过渡。
  bool get smartFade => _smartFade;

  /// 淡入淡出：曲末渐弱、新歌渐强；与智能过渡互斥。
  bool get fadeInOut => _fadeInOut;

  /// 淡入淡出时长（1–12 秒，默认 6 秒），对应网易云「播放与下载」滑块。
  int get fadeDurationSeconds => _fadeDurationSeconds;

  /// 歌词译文显示。
  bool get showTranslation => _showTranslation;

  /// 歌词读音行显示（由插件 `lyric.get` 返回的读音行决定，不限语种）。
  bool get showRomaji => _showRomaji;

  /// 歌词基准字号（14–30 px，默认 17；播放页/竖屏歌词条/完整歌词页共用）。
  double get lyricFontSize => _lyricFontSize;

  /// 桌面悬浮歌词窗。
  bool get floatLyric => _floatLyric;

  /// 悬浮歌词样式：0 简约单行 / 1 双行 / 2 大字醒目。
  int get floatStyle => _floatStyle;

  /// 悬浮歌词字号。
  double get floatFontSize => _floatFontSize;

  /// 悬浮歌词是否显示副行（译文/歌手）。
  bool get floatShowSub => _floatShowSub;

  /// 悬浮歌词透明度 0~1。
  double get floatOpacity => _floatOpacity;

  /// 悬浮歌词是否置顶。
  bool get floatOnTop => _floatOnTop;

  /// 悬浮歌词字粗细（0 细 ~ 4 粗）。
  int get floatWeight => _floatWeight;

  /// 悬浮歌词锁定位置（Android）：锁定后窗口不拦截触摸，操作可穿透。
  bool get floatLocked => _floatLocked;

  /// 悬浮歌词窗口位置（歌词卡片左上角屏幕坐标；null = 未保存过，居中开）。
  int? get floatPosX => _floatPosX;
  int? get floatPosY => _floatPosY;

  /// 莫奈取色：主题色随封面动态变化。
  bool get monet => _monet;

  /// 专辑封面样式：'square' 方形静止 / 'round' 圆形唱片。
  String get coverStyle => _coverStyle;

  /// 圆形唱片是否旋转（仅 coverStyle='round' 时生效）。
  bool get coverSpin => _coverSpin;

  /// 关闭窗口时最小化到托盘（音乐继续播放）。
  bool get closeToTray => _closeToTray;

  /// 本地曲库最近搜索（最新在前，最多 `search_history.kLocalSearchHistoryMax` 条）。
  List<String> get localSearchHistory =>
      List<String>.unmodifiable(_localSearchHistory);

  /// 允许与其他应用同时播放（Android 音频焦点）。
  ///
  /// 开启后本机播放不再独占系统音频焦点：视频、游戏、短视频可以继续出声，
  /// 双方混在一起；关闭时按系统默认抢占焦点（对方暂停）。
  bool get simultaneousPlayback => _mixAudio;

  /// 更新渠道：`stable` 稳定版（只认正式 Release）/ `beta` 测试版（含 Pre-release）。
  String get updateChannel => _updateChannel == updateChannelBeta
      ? updateChannelBeta
      : updateChannelStable;

  bool get isBetaUpdateChannel => updateChannel == updateChannelBeta;

  /// 接收更新通知（默认开启）：启动时发现主程序新版本会弹窗提示；
  /// 关闭后启动检查照常进行但静默不打扰，设置里手动「检查更新」不受影响。
  bool get updateNotifications => _updateNotifications;

  /// 在线歌曲自动缓存：边播边在后台存一份到本地，下次播放秒开。
  bool get audioCacheEnabled => _audioCacheEnabled;

  /// 自动缓存容量上限（MB），默认 2048；超出按最近最少使用淘汰。
  int get audioCacheLimitMb => _audioCacheLimitMb;

  /// 更新与插件下载：auto / system / custom / direct。
  String get networkUpdateMode => switch (_networkUpdateMode) {
        networkUpdateSystem => networkUpdateSystem,
        networkUpdateCustom => networkUpdateCustom,
        networkUpdateDirect => networkUpdateDirect,
        _ => networkUpdateAuto,
      };

  /// 自定义代理 host:port（仅 networkUpdateMode == custom 时使用）。
  String get networkCustomProxy => _networkCustomProxy;

  /// 国内音源：direct（默认强制直连）/ system（跟随系统代理）。
  String get networkDomesticMode =>
      _networkDomesticMode == networkDomesticFollowSystem
          ? networkDomesticFollowSystem
          : networkDomesticDirect;

  /// 海外音源：auto / proxy / direct。
  String get networkOverseasMode => switch (_networkOverseasMode) {
        networkOverseasProxy => networkOverseasProxy,
        networkOverseasDirect => networkOverseasDirect,
        _ => networkOverseasAuto,
      };

  Future<void> load() async {
    final p = ProfileStore.instance;
    _qualityBr = p.getInt(_kQuality) ?? 320000;
    _smartFade = p.getBool(_kSmartFade) ?? false;
    _fadeInOut = p.getBool(_kFadeInOut) ?? false;
    // 旧版本允许两者同时打开；升级后统一按互斥处理，保留更完整的智能过渡。
    if (_smartFade && _fadeInOut) _fadeInOut = false;
    _fadeDurationSeconds = (p.getInt(_kFadeDuration) ?? 6).clamp(1, 12).toInt();
    // 官方行为：歌词译文与罗马音二选一，不同时显示。旧缓存若两者皆开，保留译文。
    _showTranslation = p.getBool(_kShowTranslation) ?? false;
    _showRomaji = p.getBool(_kShowRomaji) ?? false;
    if (_showTranslation && _showRomaji) _showRomaji = false;
    _lyricFontSize = normalizeLyricFontSize(p.getDouble(_kLyricFontSize));
    _floatLyric = p.getBool(_kFloatLyric) ?? false;
    _floatStyle = p.getInt(_kFloatStyle) ?? 1;
    _floatFontSize = p.getDouble(_kFloatFontSize) ?? 22;
    _floatShowSub = p.getBool(_kFloatShowSub) ?? false;
    _floatOpacity = p.getDouble(_kFloatOpacity) ?? 1.0;
    _floatOnTop = p.getBool(_kFloatOnTop) ?? false;
    _floatWeight = p.getInt(_kFloatWeight) ?? 2;
    _floatLocked = p.getBool(_kFloatLocked) ?? false;
    _floatPosX = p.getInt(_kFloatX);
    _floatPosY = p.getInt(_kFloatY);
    _monet = p.getBool(_kMonet) ?? false;
    _coverStyle = p.getString(_kCoverStyle) ?? 'square';
    _coverSpin = p.getBool(_kCoverSpin) ?? false;
    _closeToTray = p.getBool(_kCloseToTray) ?? false;
    _mixAudio = p.getBool(_kMixAudio) ?? false;
    final savedChannel = p.getString(_kUpdateChannel);
    _updateChannel = savedChannel == updateChannelBeta ||
            (savedChannel == null && AppVersion.isDebug)
        ? updateChannelBeta
        : updateChannelStable;
    _updateNotifications = p.getBool(_kUpdateNotifications) ?? true;
    _localSearchHistory = search_history
        .decodeLocalSearchHistory(p.getString(_kLocalSearchHistory));
    _audioCacheEnabled = p.getBool(_kAudioCacheEnabled) ?? false;
    _audioCacheLimitMb =
        (p.getInt(_kAudioCacheLimitMb) ?? 2048).clamp(128, 16384).toInt();
    final savedUpdateMode = p.getString(_kNetworkUpdateMode);
    _networkUpdateMode = switch (savedUpdateMode) {
      networkUpdateSystem => networkUpdateSystem,
      networkUpdateCustom => networkUpdateCustom,
      networkUpdateDirect => networkUpdateDirect,
      _ => networkUpdateAuto,
    };
    _networkCustomProxy = p.getString(_kNetworkCustomProxy) ?? '';
    _networkDomesticMode =
        p.getString(_kNetworkDomesticMode) == networkDomesticFollowSystem
            ? networkDomesticFollowSystem
            : networkDomesticDirect;
    final savedOverseas = p.getString(_kNetworkOverseasMode);
    _networkOverseasMode = switch (savedOverseas) {
      networkOverseasProxy => networkOverseasProxy,
      networkOverseasDirect => networkOverseasDirect,
      _ => networkOverseasAuto,
    };
  }

  Future<void> setQualityBr(int v) async {
    _qualityBr = v;
    await ProfileStore.instance.setInt(_kQuality, v);
    notifyListeners();
  }

  Future<void> setSmartFade(bool v) async {
    _smartFade = v;
    if (v) _fadeInOut = false;
    await ProfileStore.instance.setBool(_kSmartFade, _smartFade);
    await ProfileStore.instance.setBool(_kFadeInOut, _fadeInOut);
    notifyListeners();
  }

  Future<void> setFadeInOut(bool v) async {
    _fadeInOut = v;
    if (v) _smartFade = false;
    await ProfileStore.instance.setBool(_kFadeInOut, _fadeInOut);
    await ProfileStore.instance.setBool(_kSmartFade, _smartFade);
    notifyListeners();
  }

  Future<void> setFadeDurationSeconds(int v) async {
    _fadeDurationSeconds = v.clamp(1, 12).toInt();
    await ProfileStore.instance.setInt(_kFadeDuration, _fadeDurationSeconds);
    notifyListeners();
  }

  /// 译文与罗马音互斥：打开译文会自动关闭罗马音。
  Future<void> setShowTranslation(bool v) async {
    _showTranslation = v;
    if (v && _showRomaji) _showRomaji = false;
    await ProfileStore.instance.setBool(_kShowTranslation, _showTranslation);
    await ProfileStore.instance.setBool(_kShowRomaji, _showRomaji);
    notifyListeners();
  }

  /// 译文与罗马音互斥：打开罗马音会自动关闭译文。
  Future<void> setShowRomaji(bool v) async {
    _showRomaji = v;
    if (v && _showTranslation) _showTranslation = false;
    await ProfileStore.instance.setBool(_kShowRomaji, _showRomaji);
    await ProfileStore.instance.setBool(_kShowTranslation, _showTranslation);
    notifyListeners();
  }

  Future<void> setLyricFontSize(double v) async {
    _lyricFontSize = normalizeLyricFontSize(v);
    await ProfileStore.instance.setDouble(_kLyricFontSize, _lyricFontSize);
    notifyListeners();
  }

  Future<void> setFloatLyric(bool v) async {
    _floatLyric = v;
    await ProfileStore.instance.setBool(_kFloatLyric, v);
    notifyListeners();
  }

  Future<void> setFloatStyle(int v) async {
    _floatStyle = v.clamp(0, 2);
    await ProfileStore.instance.setInt(_kFloatStyle, _floatStyle);
    notifyListeners();
  }

  Future<void> setFloatFontSize(double v) async {
    _floatFontSize = v.clamp(12, 72).toDouble();
    await ProfileStore.instance.setDouble(_kFloatFontSize, _floatFontSize);
    notifyListeners();
  }

  Future<void> setFloatShowSub(bool v) async {
    _floatShowSub = v;
    await ProfileStore.instance.setBool(_kFloatShowSub, v);
    notifyListeners();
  }

  Future<void> setFloatOpacity(double v) async {
    _floatOpacity = v.clamp(0.10, 1.0).toDouble();
    await ProfileStore.instance.setDouble(_kFloatOpacity, _floatOpacity);
    notifyListeners();
  }

  Future<void> setFloatWeight(int v) async {
    _floatWeight = v.clamp(0, 4);
    await ProfileStore.instance.setInt(_kFloatWeight, _floatWeight);
    notifyListeners();
  }

  /// 锁定悬浮歌词位置（Android）：锁定后窗口设为不可触摸，点击可穿透到下方界面。
  Future<void> setFloatLocked(bool v) async {
    if (_floatLocked == v) return;
    _floatLocked = v;
    notifyListeners();
    await ProfileStore.instance.setBool(_kFloatLocked, v);
  }

  /// 保存悬浮歌词窗口位置（拖动后回写，重启时恢复）。
  Future<void> setFloatPos(int x, int y) async {
    _floatPosX = x;
    _floatPosY = y;
    await ProfileStore.instance.setInt(_kFloatX, x);
    await ProfileStore.instance.setInt(_kFloatY, y);
  }

  Future<void> setFloatOnTop(bool v) async {
    _floatOnTop = v;
    await ProfileStore.instance.setBool(_kFloatOnTop, v);
    notifyListeners();
  }

  Future<void> setMonet(bool v) async {
    _monet = v;
    await ProfileStore.instance.setBool(_kMonet, v);
    notifyListeners();
  }

  Future<void> setCoverStyle(String v) async {
    final next = v == 'round' ? 'round' : 'square';
    if (_coverStyle == next) return;
    _coverStyle = next;
    // 先通知界面再落盘：设置页分段切换不等待异步保存，点下即选中。
    notifyListeners();
    await ProfileStore.instance.setString(_kCoverStyle, _coverStyle);
  }

  Future<void> setCoverSpin(bool v) async {
    if (_coverSpin == v) return;
    _coverSpin = v;
    notifyListeners();
    await ProfileStore.instance.setBool(_kCoverSpin, v);
  }

  Future<void> setCloseToTray(bool v) async {
    _closeToTray = v;
    await ProfileStore.instance.setBool(_kCloseToTray, v);
    notifyListeners();
  }

  Future<void> setSimultaneousPlayback(bool v) async {
    if (_mixAudio == v) return;
    _mixAudio = v;
    await ProfileStore.instance.setBool(_kMixAudio, v);
    notifyListeners();
  }

  Future<void> setAudioCacheEnabled(bool v) async {
    if (_audioCacheEnabled == v) return;
    _audioCacheEnabled = v;
    await ProfileStore.instance.setBool(_kAudioCacheEnabled, v);
    notifyListeners();
  }

  Future<void> setAudioCacheLimitMb(int v) async {
    final next = v.clamp(128, 16384).toInt();
    if (_audioCacheLimitMb == next) return;
    _audioCacheLimitMb = next;
    await ProfileStore.instance.setInt(_kAudioCacheLimitMb, next);
    notifyListeners();
  }

  Future<void> setUpdateChannel(String v) async {
    final next =
        v == updateChannelBeta ? updateChannelBeta : updateChannelStable;
    if (_updateChannel == next) return;
    _updateChannel = next;
    await ProfileStore.instance.setString(_kUpdateChannel, next);
    notifyListeners();
  }

  /// 开关「接收更新通知」：先通知界面再落盘，点下即生效不等异步保存。
  Future<void> setUpdateNotifications(bool v) async {
    if (_updateNotifications == v) return;
    _updateNotifications = v;
    notifyListeners();
    await ProfileStore.instance.setBool(_kUpdateNotifications, v);
  }

  Future<void> setNetworkUpdateMode(String v) async {
    final next = switch (v) {
      networkUpdateSystem => networkUpdateSystem,
      networkUpdateCustom => networkUpdateCustom,
      networkUpdateDirect => networkUpdateDirect,
      _ => networkUpdateAuto,
    };
    if (_networkUpdateMode == next) return;
    _networkUpdateMode = next;
    await ProfileStore.instance.setString(_kNetworkUpdateMode, next);
    notifyListeners();
  }

  Future<void> setNetworkCustomProxy(String v) async {
    final next = v.trim();
    if (_networkCustomProxy == next) return;
    _networkCustomProxy = next;
    await ProfileStore.instance.setString(_kNetworkCustomProxy, next);
    notifyListeners();
  }

  Future<void> setNetworkDomesticMode(String v) async {
    final next = v == networkDomesticFollowSystem
        ? networkDomesticFollowSystem
        : networkDomesticDirect;
    if (_networkDomesticMode == next) return;
    _networkDomesticMode = next;
    await ProfileStore.instance.setString(_kNetworkDomesticMode, next);
    notifyListeners();
  }

  Future<void> setNetworkOverseasMode(String v) async {
    final next = switch (v) {
      networkOverseasProxy => networkOverseasProxy,
      networkOverseasDirect => networkOverseasDirect,
      _ => networkOverseasAuto,
    };
    if (_networkOverseasMode == next) return;
    _networkOverseasMode = next;
    await ProfileStore.instance.setString(_kNetworkOverseasMode, next);
    notifyListeners();
  }

  /// 记录一次本地搜索（空查询忽略；已存在则置前；不改变列表时不落盘不通知）。
  Future<void> addLocalSearchHistory(String query) async {
    final next =
        search_history.addLocalSearchHistory(_localSearchHistory, query);
    if (listEquals(next, _localSearchHistory)) return;
    _localSearchHistory = next;
    await ProfileStore.instance.setString(
        _kLocalSearchHistory, search_history.encodeLocalSearchHistory(next));
    notifyListeners();
  }

  /// 删除一条本地搜索历史（找不到时不落盘不通知）。
  Future<void> removeLocalSearchHistory(String query) async {
    final next =
        search_history.removeLocalSearchHistory(_localSearchHistory, query);
    if (listEquals(next, _localSearchHistory)) return;
    _localSearchHistory = next;
    await ProfileStore.instance.setString(
        _kLocalSearchHistory, search_history.encodeLocalSearchHistory(next));
    notifyListeners();
  }

  /// 清空本地搜索历史。
  Future<void> clearLocalSearchHistory() async {
    if (_localSearchHistory.isEmpty) return;
    _localSearchHistory = const <String>[];
    await ProfileStore.instance.setString(_kLocalSearchHistory,
        search_history.encodeLocalSearchHistory(const []));
    notifyListeners();
  }
}
