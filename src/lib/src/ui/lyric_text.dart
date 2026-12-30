import 'package:flutter/material.dart';

import '../library/lyric_font_size.dart';
import 'theme.dart';

/// 单行歌词：未唱暗、已唱亮；只有当前行带逐词/逐字时间时用 `ShaderMask`
/// 做卡拉OK进度填充，没有逐词时间时整句直接高亮，不做从左到右的匀速扫过。
///
/// `progress` 由调用方按当前播放位置查询：有 YRC 逐字/逐词时间戳时按词推进；
/// 无逐字数据时 `LrcParser.lineProgress` 返回 1.0，且调用方应传
/// `hasWordTiming: false` 跳过渐变。
///
/// 公开是为了让 widget test 直接渲染生产实现（续44）。历史上这块用「底色行 +
/// 裁剪填充行」双层 Stack，缩放时会错位重影；现在是单层 + 硬停渐变，
/// 改样式时务必跑 `test\lyric_text_golden_test.dart`。
class LyricText extends StatelessWidget {
  const LyricText({
    required this.text,
    required this.active,
    required this.progress,
    required this.hasWordTiming,
    this.activeSize,
    this.baseSize = kLyricFontSizeDefault,
    this.brightColor,
    this.dimColor,
    this.activeWeight = FontWeight.w600,
    this.baseWeight = FontWeight.w400,
  });

  final String text;
  final bool active;
  final double progress;

  /// 当前行是否有逐词/逐字时间；为 false 时即使 [progress] 小于 1 也整句高亮，
  /// 不进入局部渐变填充模式。
  final bool hasWordTiming;

  final double? activeSize;

  /// 可选的亮/暗歌词色。完整歌词页叠在压暗模糊封面上时固定传白色系，
  /// 避免浅色主题下 scheme.onSurface 变深色后与暗背景混在一起。
  final Color? brightColor;
  final Color? dimColor;

  /// 可选字重：播放页单行歌词条用 w500 更克制，完整歌词页保持 w600/w400。
  final FontWeight activeWeight;
  final FontWeight baseWeight;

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
      fontWeight: active ? activeWeight : baseWeight,
    );
    final scheme = Theme.of(context).colorScheme;
    final dim = dimColor ?? scheme.onSurfaceVariant;
    // SPlayer 式简洁纯色：已唱亮、未唱暗，无描边。
    final bright = brightColor ?? scheme.onSurface;
    // 颜色放进被 AnimatedDefaultTextStyle 驱动的样式里，激活/失活时随同一
    // 320ms decelerate 进度过渡；内层 Text 不再写死颜色造成瞬切。
    final animatedBase = base.copyWith(color: active ? bright : dim);
    // 单层歌词：用 ShaderMask 渐变做「逐词/逐字填充」，取代旧的「底色行 + 裁剪填充行」
    // 双层 Stack——双层文字在某些缩放下会错位重影，导致歌词乱码错位。
    // 没有逐词时间时只使用 animatedBase 的亮色整句高亮，不创建 ShaderMask。
    Widget line = Text(
      text,
      textAlign: TextAlign.center,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    if (active && hasWordTiming) {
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
      duration: AppMotion.lyrics,
      curve: AppCurve.decelerate,
      style: animatedBase,
      child: line,
    );
  }
}
