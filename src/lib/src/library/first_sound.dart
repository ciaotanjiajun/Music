/// 「命令发出」到「真的出声」的偏差测量适配层：状态机由 Rust 高频标量 C ABI 实现。
library;

import '../services/rust_scalar.dart';

class FirstSoundProbe {
  FirstSoundProbe() {
    RustScalar.firstSoundReset();
  }

  bool get awaiting => RustScalar.firstSoundAwaiting();

  void markIssued(DateTime at) {
    RustScalar.firstSoundMarkIssued(at.millisecondsSinceEpoch);
  }

  Duration? onPlaying(bool playing, DateTime now) {
    final delta = RustScalar.firstSoundOnPlaying(
      playing,
      now.millisecondsSinceEpoch,
    );
    return delta >= 0 ? Duration(milliseconds: delta) : null;
  }

  void reset() => RustScalar.firstSoundReset();
}
