import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../services/app_settings.dart';
import '../theme/brand_color.dart';
import '../utils/cover_palette.dart';
import 'player_controller.dart';

/// 莫奈（Monet）动态取色：跟着当前播放歌曲的封面换主题色。
///
/// 提取出封面主色后交给 [ColorScheme.fromSeed] 生成整套调色板，
/// 全局强调色 / 播放页背景渐变随之变化。取色失败或无封面时回退到品牌紫。
/// 全局默认开启，可在设置里关闭（关闭后固定品牌紫）。
///
/// 封面切换时主题更新做了两层降噪：
/// 1. 主色量化到每通道 5 bit，并与当前主色比较色差，差异很小不重复换主题；
/// 2. 取色结果延迟 100ms 并等到下一帧结束再应用，避免和封面解码/动画挤同一帧。
class MonetController extends ChangeNotifier {
  MonetController(this._player) {
    _player.addListener(_onSongChanged);
    _onSongChanged();
  }

  static const fallback = kBrandSeed;
  static const Duration applyDelay = Duration(milliseconds: 100);
  static const double colorDistanceThreshold = 26.0;

  final PlayerController _player;
  Color? _accent;
  String _lastUrl = '';
  int _token = 0;
  Timer? _applyTimer;
  Color? _pendingAccent;
  bool _frameScheduled = false;

  /// 当前动态强调色；关闭取色或未取到时为 null（主题侧回退品牌紫）。
  Color? get accent => AppSettings.instance.monet ? _accent : null;

  /// 把任意主色量化为 5 bit/通道，保证同一色系命中同一份 ThemeData 缓存。
  static Color quantize(Color c) {
    final argb = c.toARGB32();
    final r = ((argb >> 16) & 0xFF) & 0xF8;
    final g = ((argb >> 8) & 0xFF) & 0xF8;
    final b = (argb & 0xFF) & 0xF8;
    return Color.fromARGB(255, r, g, b);
  }

  static double colorDistance(Color a, Color b) {
    final x = a.toARGB32();
    final y = b.toARGB32();
    final dr = ((x >> 16) & 0xFF) - ((y >> 16) & 0xFF);
    final dg = ((x >> 8) & 0xFF) - ((y >> 8) & 0xFF);
    final db = (x & 0xFF) - (y & 0xFF);
    return math.sqrt((dr * dr + dg * dg + db * db).toDouble());
  }

  /// 设置里开关「莫奈取色」后调用，立即按新设置重算。
  void reevaluate() {
    _applyTimer?.cancel();
    _pendingAccent = null;
    if (!AppSettings.instance.monet) {
      if (_accent != null) {
        _accent = null;
        notifyListeners();
      }
      return;
    }
    _lastUrl = ''; // 强制重新取色
    _onSongChanged();
  }

  void _onSongChanged() {
    if (!AppSettings.instance.monet) {
      _applyTimer?.cancel();
      _pendingAccent = null;
      if (_accent != null) {
        _accent = null;
        notifyListeners();
      }
      return;
    }
    final url = _player.current?.coverUrl ?? '';
    if (url == _lastUrl) return;
    _lastUrl = url;
    final token = ++_token;
    _applyTimer?.cancel();
    _pendingAccent = null;
    if (url.isEmpty) {
      if (_accent != null) {
        _accent = null;
        notifyListeners();
      }
      return;
    }
    extractAccentFromCover(url).then((c) {
      if (token != _token) return; // 已切到别的封面，丢弃过期结果
      if (c == null || !AppSettings.instance.monet) return;
      _scheduleApply(quantize(c), token);
    });
  }

  void _scheduleApply(Color next, int token) {
    final current = _accent;
    if (current != null &&
        colorDistance(next, quantize(current)) < colorDistanceThreshold) {
      return;
    }
    _pendingAccent = next;
    _applyTimer?.cancel();
    _applyTimer = Timer(applyDelay, () {
      if (token != _token || !AppSettings.instance.monet) return;
      final pending = _pendingAccent;
      if (pending == null) return;
      // 等当前封面加载与过渡动画这一帧画完再切主题，避免同帧重建整棵 MaterialApp。
      if (_frameScheduled) return;
      _frameScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _frameScheduled = false;
        if (token != _token || !AppSettings.instance.monet) return;
        final latest = _pendingAccent;
        if (latest == null) return;
        final old = _accent;
        if (old != null &&
            colorDistance(latest, quantize(old)) < colorDistanceThreshold) {
          return;
        }
        _accent = latest;
        notifyListeners();
      });
      WidgetsBinding.instance.scheduleFrame();
    });
  }

  @override
  void dispose() {
    _applyTimer?.cancel();
    _player.removeListener(_onSongChanged);
    super.dispose();
  }
}
