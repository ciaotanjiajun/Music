/// 播放倍速：取值归一化、展示文案与预设档位（纯 Dart，可被自检脚本直接 import）。
///
/// 倍速是**全局播放偏好**：切换后对当前曲目立刻生效，切歌 / 无缝接续 / 预载
/// 换手后仍然保持，并记在 `music.json` 里跨启动保留。
library;

/// 允许的最小倍速。
const double kPlaybackSpeedMin = 0.5;

/// 允许的最大倍速。
const double kPlaybackSpeedMax = 2.0;

/// 原速（默认）。
const double kPlaybackSpeedDefault = 1.0;

/// 面板里提供的档位（由慢到快）。
const List<double> kPlaybackSpeedPresets = <double>[
  0.5,
  0.75,
  1.0,
  1.25,
  1.5,
  2.0,
];

/// 把任意输入（偏好里读出的旧值 / 异常值 / 越界值）归一成合法倍速。
///
/// - null / NaN / 无穷 / <= 0 → 原速 1.0
/// - 超出 [kPlaybackSpeedMin, kPlaybackSpeedMax] 夹回边界
/// - 保留两位小数，避免浮点尾巴让 UI 文案和持久化值互相对不上
double normalizePlaybackSpeed(double? raw) {
  if (raw == null || raw.isNaN || raw.isInfinite || raw <= 0) {
    return kPlaybackSpeedDefault;
  }
  final clamped = raw.clamp(kPlaybackSpeedMin, kPlaybackSpeedMax).toDouble();
  return (clamped * 100).roundToDouble() / 100;
}

/// 倍速徽标文案：`1.0x` / `0.75x` / `1.25x` / `1.5x` / `2.0x`
/// （至少保留一位小数，第二位为 0 时去掉，如 0.50 → 0.5x、2.00 → 2.0x）。
String playbackSpeedLabel(double speed) {
  final s = normalizePlaybackSpeed(speed);
  var text = s.toStringAsFixed(2);
  if (text.endsWith('0')) {
    text = text.substring(0, text.length - 1);
  }
  return '${text}x';
}

/// 是否为原速（用于徽标高亮与设置页副标题）。
bool isDefaultPlaybackSpeed(double speed) =>
    normalizePlaybackSpeed(speed) == kPlaybackSpeedDefault;