import 'dart:ui' show Color;

/// 主程序品牌种子色（靛紫）。
///
/// 仅作为关闭动态取色时的默认种子，以及封面取色失败时的回退；
/// 所有调色板统一由 `ColorScheme.fromSeed` 的 tonalSpot 变体生成。
const kBrandSeed = Color(0xFF8B5CF6);