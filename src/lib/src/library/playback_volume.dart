/// 播放音量规则适配层：归一化、档位、徽标与默认静音判定由 Rust `playback` 唯一实现。
library;

import '../services/business_core.dart';

const double kVolumeMin = 0.0;
const double kVolumeMax = 1.0;
const double kVolumeDefault = 1.0;
const double kVolumeStep = 0.05;
const int kVolumeDivisions = 20;

Map<String, dynamic> _call(String action, Map<String, dynamic> payload) {
  final env = BusinessCore.instance.command('playback', action, payload);
  if (env['ok'] != true) {
    throw StateError('playback.$action 失败：${env['error']}');
  }
  return Map<String, dynamic>.from(env['result'] as Map);
}

double _safe(double? raw) => raw != null && raw.isFinite ? raw : 1.0;

double normalizeVolume(double? raw) =>
    (_call('normalizeVolume', {'volume': raw != null && raw.isFinite ? raw : null})['volume']
            as num)
        .toDouble();

int volumePercent(double raw) => (normalizeVolume(raw) * 100).round();

enum VolumeLevel { muted, low, medium, high }

VolumeLevel volumeLevelFor(double raw, {bool muted = false}) {
  final name = _call('volumeLevel', {'volume': _safe(raw), 'muted': muted})['level'];
  return VolumeLevel.values.firstWhere((e) => e.name == name);
}

String volumeLabel(double raw, {bool muted = false}) =>
    _call('volumeLabel', {'volume': _safe(raw), 'muted': muted})['text']
        as String;

bool isDefaultVolume(double raw, {bool muted = false}) =>
    _call('isDefaultVolume', {'volume': _safe(raw), 'muted': muted})['isDefault'] ==
    true;
