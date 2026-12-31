/// 「命令发出」到「真的出声」的偏差测量适配层：状态机由 Rust `playback` 唯一实现。
library;

import '../services/business_core.dart';

class FirstSoundProbe {
  FirstSoundProbe() {
    _call('firstSoundReset', const {});
  }

  static Map<String, dynamic> _call(
      String action, Map<String, dynamic> payload) {
    final env = BusinessCore.instance.command('playback', action, payload);
    if (env['ok'] != true) {
      throw StateError('playback.$action 失败：${env['error']}');
    }
    return Map<String, dynamic>.from(env['result'] as Map);
  }

  bool get awaiting => _call('firstSoundStatus', const {})['awaiting'] == true;

  void markIssued(DateTime at) {
    _call('firstSoundMark', {'atMs': at.millisecondsSinceEpoch});
  }

  Duration? onPlaying(bool playing, DateTime now) {
    final r = _call('firstSoundOnPlaying', {
      'playing': playing,
      'nowMs': now.millisecondsSinceEpoch,
    });
    final d = r['deltaMs'];
    return d is num ? Duration(milliseconds: d.toInt()) : null;
  }

  void reset() {
    _call('firstSoundReset', const {});
  }
}
