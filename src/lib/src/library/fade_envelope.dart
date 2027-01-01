/// 播放淡入淡出包络适配层：进度、定时器间隔与各曲线增益由 Rust `playback` 唯一实现。
library;

import '../services/business_core.dart';

enum FadeCurve { equalPower, smooth, linear }

Map<String, dynamic> _playCall(String action, Map<String, dynamic> payload) {
  final env = BusinessCore.instance.command('playback', action, payload);
  if (env['ok'] != true) {
    throw StateError('playback.$action 失败：${env['error']}');
  }
  return Map<String, dynamic>.from(env['result'] as Map);
}

double fadeProgress(int elapsedMs, int durationMs) =>
    (_playCall('fadeProgress', {
      'elapsedMs': elapsedMs,
      'durationMs': durationMs,
    })['progress'] as num)
        .toDouble();

int fadeTickMs(int elapsedMs, int durationMs, {int frameMs = 16}) =>
    _playCall('fadeTickMs', {
      'elapsedMs': elapsedMs,
      'durationMs': durationMs,
      'frameMs': frameMs,
    })['tickMs'] as int;

double fadeGain({
  required double from,
  required double to,
  required double progress,
  FadeCurve curve = FadeCurve.equalPower,
}) =>
    (_playCall('fadeGain', {
      'from': from,
      'to': to,
      'progress': progress,
      'curve': curve.name,
    })['gain'] as num)
        .toDouble();

class CrossfadeGains {
  const CrossfadeGains(this.outgoing, this.incoming);
  final double outgoing;
  final double incoming;
  @override
  String toString() => 'CrossfadeGains(outgoing=$outgoing, incoming=$incoming)';
}

CrossfadeGains crossfadeGains(double progress) {
  final r = _playCall('crossfadeGains', {'progress': progress});
  return CrossfadeGains(
    (r['outgoing'] as num).toDouble(),
    (r['incoming'] as num).toDouble(),
  );
}
