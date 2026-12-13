import 'package:flutter/material.dart';

/// 品牌标识（Brand Mark）。
///
/// 口径（2026-12-13 用户定）：**禁止渐变**，统一 Material 3 tonal 语义。
/// - 底色 `colorScheme.primaryContainer`（随莫奈取色联动）
/// - 前景 `colorScheme.onPrimaryContainer`
/// - 形状取 MD3 Shape Token `extraLarge`（28dp / 96dp 基准等比缩放）
///
/// 任何页面需要展示「音乐」品牌块时都复用本组件，禁止另行实现第二套。
class BrandMark extends StatelessWidget {
  const BrandMark({super.key, this.size = 96});

  /// 容器边长（dp）。图标与圆角按 96dp 基准等比缩放。
  final double size;

  static const double _baseSize = 96;
  static const double _baseRadius = 28; // MD3 extraLarge
  static const double _baseIcon = 52;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final k = size / _baseSize;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: scheme.primaryContainer,
        borderRadius: BorderRadius.circular(_baseRadius * k),
      ),
      alignment: Alignment.center,
      child: Icon(
        Icons.music_note_rounded,
        size: _baseIcon * k,
        color: scheme.onPrimaryContainer,
      ),
    );
  }
}
