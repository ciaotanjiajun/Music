/// 均衡器规则适配层：所有计算由 Rust `equalizer` 模块唯一实现。
/// Dart 仅保留展示用常量与 `EqPreset`/`EqState` 数据载体。
library;

import '../services/business_core.dart';

const List<int> kEqFrequencies = <int>[
  31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000,
];
const int kEqBandCount = 10;
const int kEqMinGain = -12;
const int kEqMaxGain = 12;
const int kEqDivisions = 24;

Map<String, dynamic> _call(String action, Map<String, dynamic> payload) {
  final env = BusinessCore.instance.command('equalizer', action, payload);
  if (env['ok'] != true) {
    throw StateError('equalizer.$action 失败：${env['error']}');
  }
  return Map<String, dynamic>.from(env['result'] as Map);
}

List<int> _gains(dynamic raw) => (_call('normalize', {'gains': raw})['gains']
        as List)
    .map((e) => (e as num).toInt())
    .toList(growable: false);

String eqBandLabel(int frequency) =>
    _call('label', {'frequency': frequency})['label'] as String;

int clampEqGain(Object? raw) {
  final v = raw is num && raw.isFinite ? raw : null;
  return (_call('clamp', {'gain': v})['gain'] as num).toInt();
}

String eqSignedGain(int gain) =>
    _call('signed', {'gain': gain})['text'] as String;

List<int> normalizeEqGains(Object? raw) => _gains(raw);

bool isFlatEq(Object? raw) => _gains(raw).every((g) => g == 0);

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
  final r = _call('presetById', {'id': id});
  return EqPreset(
    r['id'] as String,
    r['name'] as String,
    (r['gains'] as List).map((e) => (e as num).toInt()).toList(),
  );
}

String matchEqPresetId(Object? gains) =>
    _call('matchPreset', {'gains': gains})['id'] as String;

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
  final r = _call('decodeRaw', {'raw': raw});
  return EqState(
    enabled: r['enabled'] == true,
    gains: (r['gains'] as List).map((e) => (e as num).toInt()).toList(),
  );
}

String encodeEqState(bool enabled, Object? gains) =>
    _call('encodeState', {'enabled': enabled, 'gains': gains})['encoded']
        as String;

String mpvEqualizerFilter(bool enabled, Object? gains) =>
    _call('filter', {'enabled': enabled, 'gains': gains})['filter'] as String;

String eqSummary(bool enabled, Object? gains) =>
    _call('summary', {'enabled': enabled, 'gains': gains})['text'] as String;
