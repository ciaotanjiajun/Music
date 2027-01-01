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
class MonetController extends ChangeNotifier {
  MonetController(this._player) {
    _player.addListener(_onSongChanged);
    _onSongChanged();
  }

  static const fallback = kBrandSeed;

  final PlayerController _player;
  Color? _accent;
  String _lastUrl = '';
  int _token = 0;

  /// 当前动态强调色；关闭取色或未取到时为 null（主题侧回退品牌紫）。
  Color? get accent => AppSettings.instance.monet ? _accent : null;

  /// 设置里开关「莫奈取色」后调用，立即按新设置重算。
  void reevaluate() {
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
    if (url.isEmpty) {
      if (_accent != null) {
        _accent = null;
        notifyListeners();
      }
      return;
    }
    extractAccentFromCover(url).then((c) {
      if (token != _token) return; // 已切到别的封面，丢弃过期结果
      if (c != null && c != _accent) {
        _accent = c;
        notifyListeners();
      }
    });
  }

  @override
  void dispose() {
    _player.removeListener(_onSongChanged);
    super.dispose();
  }
}
