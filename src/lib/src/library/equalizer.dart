/// 均衡器纯规则（续79）：10 段 ISO 频率、-12…+12 dB、1 dB 步进、预设与
/// mpv `af`（lavfi equalizer）滤镜串生成。
///
/// 这里不碰任何播放器对象；真正把滤镜写到 mpv 是 `services\audio_effects.dart`
/// 的职责，持久化走 `ProfileStore` 的 `ncm_equalizer`。
library;

import 'dart:convert';

/// 10 段标准均衡器频率（Hz）。
const List<int> kEqFrequencies = <int>[
  31,
  62,
  125,
  250,
  500,
  1000,
  2000,
  4000,
  8000,
  16000,
];

/// 频段数。
const int kEqBandCount = 10;

/// 增益下限 / 上限（dB）。
const int kEqMinGain = -12;
const int kEqMaxGain = 12;

/// 滑杆分档数（-12 到 +12，每档 1 dB = 24 段）。
const int kEqDivisions = 24;

/// 默认频段标签：「31」「125」「1k」「16k」。
String eqBandLabel(int frequency) {
  if (frequency >= 1000 && frequency % 1000 == 0) {
    return '${frequency ~/ 1000}k';
  }
  return '$frequency';
}

/// 单段增益夹取为整数 dB；null / NaN / 非数字 → 0。
int clampEqGain(Object? raw) {
  if (raw is! num || raw.isNaN || raw.isInfinite) return 0;
  final v = raw.round();
  if (v < kEqMinGain) return kEqMinGain;
  if (v > kEqMaxGain) return kEqMaxGain;
  return v;
}

/// 带符号的 dB 文案：`+3` / `0` / `-2`。
String eqSignedGain(int gain) {
  final g = clampEqGain(gain);
  return g > 0 ? '+$g' : '$g';
}

/// 归一化成固定 10 段、每段 -12…+12 的整数列表。
List<int> normalizeEqGains(Object? raw) {
  final out = List<int>.filled(kEqBandCount, 0);
  if (raw is List) {
    final n = raw.length < kEqBandCount ? raw.length : kEqBandCount;
    for (var i = 0; i < n; i++) {
      out[i] = clampEqGain(raw[i]);
    }
  }
  return out;
}

/// 是否全部为 0 dB。
bool isFlatEq(Object? raw) {
  final g = normalizeEqGains(raw);
  for (final v in g) {
    if (v != 0) return false;
  }
  return true;
}

/// 一条预设：稳定 id、中文名、10 段增益。
class EqPreset {
  final String id;
  final String name;
  final List<int> gains;

  const EqPreset(this.id, this.name, this.gains);
}

/// 内置预设。`default` 固定为全 0；其余都是 10 段整数 dB。
const List<EqPreset> kEqPresets = <EqPreset>[
  EqPreset('default', '默认', <int>[0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
  EqPreset('pop', '流行', <int>[-1, 0, 2, 4, 5, 4, 3, 1, 0, -1]),
  EqPreset('rock', '摇滚', <int>[5, 4, 2, 0, -1, -1, 0, 2, 4, 5]),
  EqPreset('jazz', '爵士', <int>[3, 2, 1, 2, 3, 4, 3, 2, 1, 2]),
  EqPreset('classical', '古典', <int>[4, 3, 2, 0, -1, -1, 0, 2, 3, 4]),
  EqPreset('vocal', '人声', <int>[-3, -2, -1, 1, 4, 5, 4, 3, 1, 0]),
  EqPreset('bass', '低音增强', <int>[8, 7, 5, 3, 1, 0, 0, 0, 0, 0]),
  EqPreset('treble', '高音增强', <int>[0, 0, 0, 0, 0, 1, 3, 5, 7, 8]),
  EqPreset('electronic', '电子', <int>[5, 4, 1, 0, -2, 2, 1, 3, 5, 6]),
];

/// 按 id 取预设；未知 id 回落到「默认」。
EqPreset eqPresetById(String id) {
  for (final p in kEqPresets) {
    if (p.id == id) return p;
  }
  return kEqPresets.first;
}

/// 当前增益对应的预设 id：命中预设返回其 id，否则 `custom`。
String matchEqPresetId(Object? gains) {
  final g = normalizeEqGains(gains);
  for (final p in kEqPresets) {
    var same = true;
    for (var i = 0; i < kEqBandCount; i++) {
      if (g[i] != p.gains[i]) {
        same = false;
        break;
      }
    }
    if (same) return p.id;
  }
  return 'custom';
}

/// 均衡器状态（开关 + 10 段增益）。
class EqState {
  final bool enabled;
  final List<int> gains;

  const EqState({required this.enabled, required this.gains});

  static const EqState off = EqState(
    enabled: false,
    gains: <int>[0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
  );
}

/// 解析持久化字符串（`ncm_equalizer`）：`{"enabled":true,"gains":[...]}`。
/// 非法 JSON / 非 Map 一律回落到关闭 + 全 0；部分缺段按 0 补齐。
EqState decodeEqState(Object? raw) {
  Object? data = raw;
  if (data is String) {
    if (data.trim().isEmpty) return EqState.off;
    try {
      data = jsonDecode(data);
    } catch (_) {
      return EqState.off;
    }
  }
  if (data is! Map) return EqState.off;
  final enabled = data['enabled'] == true;
  final gains = normalizeEqGains(data['gains']);
  return EqState(enabled: enabled, gains: gains);
}

/// 编码持久化字符串。
String encodeEqState(bool enabled, Object? gains) {
  final g = normalizeEqGains(gains);
  return jsonEncode(<String, Object>{'enabled': enabled, 'gains': g});
}

/// 生成 mpv `af` 属性值：关闭或全 0 → 空串（清空滤镜）；否则
/// `lavfi=[equalizer=f=31:t=o:w=2:g=-2,...]`（跳过 0 dB 频段）。
String mpvEqualizerFilter(bool enabled, Object? gains) {
  if (!enabled) return '';
  final g = normalizeEqGains(gains);
  final parts = <String>[];
  for (var i = 0; i < kEqBandCount; i++) {
    if (g[i] == 0) continue;
    parts.add(
      'equalizer=f=${kEqFrequencies[i]}:t=o:w=2:g=${g[i]}',
    );
  }
  if (parts.isEmpty) return '';
  return 'lavfi=[${parts.join(',')}]';
}

/// 设置卡片/面板用摘要：`已关闭` / `默认` / 预设名 / `自定义 · 1k +5 dB`。
String eqSummary(bool enabled, Object? gains) {
  if (!enabled) return '已关闭';
  final g = normalizeEqGains(gains);
  var flat = true;
  for (final v in g) {
    if (v != 0) {
      flat = false;
      break;
    }
  }
  if (flat) return '默认';
  final id = matchEqPresetId(g);
  if (id != 'custom') return eqPresetById(id).name;
  // 自定义：挑绝对增益最大的一段（并列取靠前频段）当代表。
  var best = 0;
  for (var i = 1; i < kEqBandCount; i++) {
    if (g[i].abs() > g[best].abs()) best = i;
  }
  return '自定义 · ${eqBandLabel(kEqFrequencies[best])} ${eqSignedGain(g[best])} dB';
}