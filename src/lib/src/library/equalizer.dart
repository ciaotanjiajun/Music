/// 均衡器规则适配层：与 Rust `equalizer` 模块同一套静态规则；
/// 面板构建、滑杆拖动与设置页摘要读取全部走内存计算，不再在 UI isolate 同步 FFI。
library;

import 'dart:convert';

const List<int> kEqFrequencies = <int>[
  31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000,
];
const int kEqBandCount = 10;
const int kEqMinGain = -12;
const int kEqMaxGain = 12;
const int kEqDivisions = 24;

int clampEqGain(Object? raw) {
  if (raw is! num || !raw.isFinite) return 0;
  return raw.round().clamp(kEqMinGain, kEqMaxGain);
}

String eqBandLabel(int frequency) {
  if (frequency >= 1000 && frequency % 1000 == 0) {
    return '${frequency ~/ 1000}k';
  }
  return '$frequency';
}

String eqSignedGain(int gain) {
  final g = clampEqGain(gain);
  return g > 0 ? '+$g' : '$g';
}

List<int> normalizeEqGains(Object? raw) {
  final out = List<int>.filled(kEqBandCount, 0);
  if (raw is List) {
    for (var i = 0; i < raw.length && i < kEqBandCount; i++) {
      out[i] = clampEqGain(raw[i]);
    }
  }
  return out;
}

bool isFlatEq(Object? raw) => normalizeEqGains(raw).every((g) => g == 0);

class EqPreset {
  final String id;
  final String name;
  final List<int> gains;
  const EqPreset(this.id, this.name, this.gains);
}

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

EqPreset eqPresetById(String id) {
  for (final p in kEqPresets) {
    if (p.id == id) return p;
  }
  return kEqPresets.first;
}

String matchEqPresetId(Object? gains) {
  final g = normalizeEqGains(gains);
  for (final p in kEqPresets) {
    var same = true;
    for (var i = 0; i < kEqBandCount; i++) {
      if (p.gains[i] != g[i]) {
        same = false;
        break;
      }
    }
    if (same) return p.id;
  }
  return 'custom';
}

class EqState {
  final bool enabled;
  final List<int> gains;
  const EqState({required this.enabled, required this.gains});
  static const EqState off = EqState(
    enabled: false,
    gains: <int>[0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
  );
}

EqState decodeEqState(Object? raw) {
  Object? data = raw;
  if (raw is String) {
    if (raw.trim().isEmpty) return EqState.off;
    try {
      data = jsonDecode(raw);
    } catch (_) {
      return EqState.off;
    }
  }
  if (data is! Map) return EqState.off;
  return EqState(
    enabled: data['enabled'] == true,
    gains: normalizeEqGains(data['gains']),
  );
}

String encodeEqState(bool enabled, Object? gains) =>
    jsonEncode(<String, Object?>{
      'enabled': enabled,
      'gains': normalizeEqGains(gains),
    });

String mpvEqualizerFilter(bool enabled, Object? gains) {
  if (!enabled) return '';
  final g = normalizeEqGains(gains);
  final parts = <String>[];
  for (var i = 0; i < kEqBandCount; i++) {
    if (g[i] == 0) continue;
    parts.add('equalizer=f=${kEqFrequencies[i]}:t=o:w=2:g=${g[i]}');
  }
  return parts.isEmpty ? '' : 'lavfi=[${parts.join(',')}]';
}

String eqSummary(bool enabled, Object? gains) {
  if (!enabled) return '已关闭';
  final g = normalizeEqGains(gains);
  if (g.every((v) => v == 0)) return '默认';
  final id = matchEqPresetId(g);
  if (id != 'custom') return eqPresetById(id).name;
  var best = 0;
  for (var i = 1; i < kEqBandCount; i++) {
    if (g[i].abs() > g[best].abs()) best = i;
  }
  return '自定义 | ${eqBandLabel(kEqFrequencies[best])} ${eqSignedGain(g[best])} dB';
}
