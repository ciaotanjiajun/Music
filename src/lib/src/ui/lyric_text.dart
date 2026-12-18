import 'package:flutter/material.dart';

import '../library/lyric_font_size.dart';
import 'theme.dart';

/// 单行歌词：未唱暗、已唱亮，当前行用 `ShaderMask` 做逐句进度填充。
///
/// 公开是为了让 widget test 直接渲染生产实现（续44）。历史上这块用「底色行 +
/// 裁剪填充行」双层 Stack，缩放时会错位重影；现在是单层 + 硬停渐变，
/// 改样式时务必跑 `test\lyric_text_golden_test.dart`。
class LyricText extends StatelessWidget {
  const LyricText({
    required this.text,
    required this.active,
    required this.progress,
    this.activeSize,
    this.baseSize = kLyricFontSizeDefault,
  });

  final String text;
  final bool active;
  final double progress;
  final double? activeSize;

  /// 未唱行字号（基准），默认 17 与历史观感一致；设置页可调 14–30。
  final double baseSize;

  @override
  Widget build(BuildContext context) {
    final base = TextStyle(
      // 跟随页面默认字体（主题里的系统字体族）。不显式继承的话，
      // AnimatedDefaultTextStyle 会把外层 family 整个替换掉，歌词会掉回
      // 引擎默认字体——中文在测试环境直接变方块，真机上则与全应用字体不一致。
      fontFamily: DefaultTextStyle.of(context).style.fontFamily,
      fontSize:
          active ? (activeSize ?? activeLyricFontSize(baseSize)) : baseSize,
      height: 1.2,
      // 对齐网易云/QQ音乐：当前行只比邻行略大并加半粗，不再用 25px 特大号
      // + w800 压出过重的视觉重心。
      fontWeight: active ? FontWeight.w600 : FontWeight.w400,
    );
    final scheme = Theme.of(context).colorScheme;
    final dim = scheme.onSurfaceVariant;
    // SPlayer 式简洁纯色：已唱亮、未唱暗，无描边。
    final bright = scheme.onSurface;
    // 单层歌词：用 ShaderMask 渐变做「逐句填充」，取代旧的「底色行 + 裁剪填充行」
    // 双层 Stack——双层文字在某些缩放下会错位重影，导致歌词乱码错位。
    Widget line = Text(
      text,
      textAlign: TextAlign.center,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(color: active ? Colors.white : dim),
    );
    if (active) {
      final p = progress.clamp(0.0, 1.0);
      line = ShaderMask(
        blendMode: BlendMode.srcIn,
        shaderCallback: (rect) => LinearGradient(
          colors: [bright, bright, dim, dim],
          stops: [0.0, p, p, 1.0],
        ).createShader(rect),
        child: line,
      );
    }
    return AnimatedDefaultTextStyle(
      duration: const Duration(milliseconds: 320),
      curve: AppCurve.decelerate,
      style: base,
      child: line,
    );
  }
}
