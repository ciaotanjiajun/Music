/// 播放倍速：常量与 Rust `playback` 规则适配层。
/// 归一化、展示文案与原速判定由 Rust 唯一实现。
library;

import '../services/business_core.dart';

const double kPlaybackSpeedMin = 0.5;
const double kPlaybackSpeedMax = 2.0;
const double kPlaybackSpeedDefault = 1.0;
const List<double> kPlaybackSpeedPresets = <double>[
  0.5, 0.75, 1.0, 1.25, 1.5, 2.0,
];

Map<String, dynamic> _call(String action, Map<String, dynamic> payload) {
  final env = BusinessCore.instance.command('playback', action, payload);
  if (env['ok'] != true) {
    throw StateError('playback.$action 失败：${env['error']}');
  }
  return Map<String, dynamic>.from(env['result'] as Map);
}

double normalizePlaybackSpeed(double? raw) {
  final v = raw == null || !raw.isFinite ? null : raw;
  return (_call('normalizeSpeed', {'speed': v})['speed'] as num).toDouble();
}

String playbackSpeedLabel(double speed) =>
    _call('speedLabel', {'speed': speed.isFinite ? speed : null})['label']
        as String;

bool isDefaultPlaybackSpeed(double speed) =>
    _call('isDefaultSpeed', {'speed': speed.isFinite ? speed : null})['isDefault']
        == true;
