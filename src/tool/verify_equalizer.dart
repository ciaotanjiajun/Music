/// 均衡器纯规则自检（`dart run tool/verify_equalizer.dart`）。
library;

import 'dart:io';

import 'package:music/src/library/equalizer.dart';

int _pass = 0;
int _fail = 0;

void check(String name, bool ok, [String extra = '']) {
  if (ok) {
    _pass++;
    stdout.writeln('PASS  $name${extra.isEmpty ? '' : '  ($extra)'}');
  } else {
    _fail++;
    stdout.writeln('FAIL  $name${extra.isEmpty ? '' : '  ($extra)'}');
  }
}

void main() {
  // ---------------------------------------------- 常量与标签
  check('bands.count', kEqFrequencies.length == kEqBandCount && kEqBandCount == 10);
  check('bands.ascending', () {
    for (var i = 1; i < kEqFrequencies.length; i++) {
      if (kEqFrequencies[i] <= kEqFrequencies[i - 1]) return false;
    }
    return true;
  }());
  check('bands.label.low', eqBandLabel(31) == '31' && eqBandLabel(250) == '250');
  check('bands.label.k', eqBandLabel(1000) == '1k' &&
      eqBandLabel(2000) == '2k' &&
      eqBandLabel(16000) == '16k');
  check('gain.range', kEqMinGain == -12 && kEqMaxGain == 12 && kEqDivisions == 24);

  // ---------------------------------------------- 单段夹取 / 文案
  check('clamp.null', clampEqGain(null) == 0);
  check('clamp.nan', clampEqGain(double.nan) == 0);
  check('clamp.inf', clampEqGain(double.infinity) == 0);
  check('clamp.low', clampEqGain(-99) == -12);
  check('clamp.high', clampEqGain(99) == 12);
  check('clamp.round', clampEqGain(3.6) == 4 && clampEqGain(-3.6) == -4);
  check('clamp.string', clampEqGain('5') == 0);
  check('signed.pos', eqSignedGain(3) == '+3');
  check('signed.zero', eqSignedGain(0) == '0');
  check('signed.neg', eqSignedGain(-2) == '-2');
  check('signed.clamped', eqSignedGain(20) == '+12');

  // ---------------------------------------------- 归一化
  final n = normalizeEqGains(const [1, 20, -20, 'x', null]);
  check('norm.length', n.length == 10);
  check('norm.values', n[0] == 1 && n[1] == 12 && n[2] == -12 && n[3] == 0 && n[4] == 0);
  check('norm.padZero', n.sublist(5).every((v) => v == 0));
  check('norm.notList', normalizeEqGains('oops').every((v) => v == 0));
  check('norm.flat', isFlatEq(const [0, 0, 0]));
  check('norm.notFlat', !isFlatEq(const [0, 1]));

  // ---------------------------------------------- 预设
  check('presets.count', kEqPresets.length == 9);
  check('presets.idsUnique', kEqPresets.map((p) => p.id).toSet().length == kEqPresets.length);
  check('presets.eachTenInRange', kEqPresets.every((p) =>
      p.gains.length == 10 &&
      p.gains.every((g) => g >= kEqMinGain && g <= kEqMaxGain)));
  check('presets.defaultFlat', kEqPresets.first.id == 'default' && isFlatEq(kEqPresets.first.gains));
  check('presets.namesNonEmpty', kEqPresets.every((p) => p.name.trim().isNotEmpty));
  check('presets.byId', eqPresetById('rock').name == '摇滚');
  check('presets.byId.unknown', eqPresetById('nope').id == 'default');
  check('presets.match.rock', matchEqPresetId(kEqPresets[2].gains) == 'rock');
  check('presets.match.flat', matchEqPresetId(const [-0, 0, 0, 0, 0, 0, 0, 0, 0, 0]) == 'default');
  final custom = List<int>.from(kEqPresets[1].gains)..[0] = 12;
  check('presets.match.custom', matchEqPresetId(custom) == 'custom');

  // ---------------------------------------------- JSON 持久化
  final enc = encodeEqState(true, const [8, 7, 5, 3, 1, 0, 0, 0, 0, 0]);
  check('json.enc', enc.contains('"enabled":true') && enc.contains('"gains":[8,7,5,3,1,0,0,0,0,0]'));
  final dec = decodeEqState(enc);
  check('json.roundtrip', dec.enabled && dec.gains.join(',') == '8,7,5,3,1,0,0,0,0,0');
  check('json.empty', !decodeEqState('').enabled && isFlatEq(decodeEqState('').gains));
  check('json.bad', !decodeEqState('{oops').enabled);
  check('json.notMap', !decodeEqState('[1,2]').enabled);
  final partial = decodeEqState('{"enabled":true}');
  check('json.partial', partial.enabled && partial.gains.length == 10 && isFlatEq(partial.gains));
  final clamped = decodeEqState('{"enabled":true,"gains":[99,-99,3]}');
  check('json.clamped', clamped.enabled && clamped.gains[0] == 12 && clamped.gains[1] == -12 && clamped.gains[2] == 3 && clamped.gains[3] == 0);
  check('json.stringGainIgnored', decodeEqState('{"enabled":true,"gains":["5",2]}').gains[0] == 0);

  // ---------------------------------------------- mpv 滤镜串
  check('filter.disabled', mpvEqualizerFilter(false, kEqPresets[1].gains) == '');
  check('filter.flat', mpvEqualizerFilter(true, const [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]) == '');
  check('filter.emptyList', mpvEqualizerFilter(true, const []) == '');
  final f1 = mpvEqualizerFilter(true, const [3, 0, 0, 0, -2, 0, 0, 0, 0, 0]);
  check('filter.wrap', f1.startsWith('lavfi=[') && f1.endsWith(']'));
  check('filter.band1', f1.contains('equalizer=f=31:t=o:w=2:g=3'));
  check('filter.band2', f1.contains('equalizer=f=500:t=o:w=2:g=-2'));
  check('filter.skipZero', !f1.contains('f=62') && !f1.contains('f=16000'));
  check('filter.joined', f1 == 'lavfi=[equalizer=f=31:t=o:w=2:g=3,equalizer=f=500:t=o:w=2:g=-2]');
  final fPreset = mpvEqualizerFilter(true, kEqPresets[6].gains);
  check('filter.presetBass', fPreset.contains('f=31:t=o:w=2:g=8') && fPreset.contains('f=500:t=o:w=2:g=1') && !fPreset.contains('f=1000'));
  final fAll = mpvEqualizerFilter(true, const [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]);
  check('filter.allTen', 'equalizer='.allMatches(fAll).length == 10);
  check('filter.max', mpvEqualizerFilter(true, const [12, 0, 0, 0, 0, 0, 0, 0, 0, 0]).contains('g=12'));
  check('filter.min', mpvEqualizerFilter(true, const [-12, 0, 0, 0, 0, 0, 0, 0, 0, 0]).contains('g=-12'));

  // ---------------------------------------------- 摘要文案
  check('summary.off', eqSummary(false, kEqPresets[1].gains) == '已关闭');
  check('summary.flat', eqSummary(true, const [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]) == '默认');
  check('summary.preset', eqSummary(true, kEqPresets[6].gains) == '低音增强');
  final c2 = List<int>.from(kEqPresets.first.gains)..[7] = -4;
  check('summary.custom', eqSummary(true, c2) == '自定义 | 4k -4 dB');
  final c3 = List<int>.from(kEqPresets.first.gains)
    ..[2] = 2
    ..[8] = 2;
  check('summary.customTieFirst', eqSummary(true, c3) == '自定义 | 125 +2 dB');

  stdout.writeln(_fail == 0
      ? '\nALL DONE  PASS=$_pass'
      : '\n$_fail CHECK(S) FAILED');
  if (_fail != 0) exitCode = 1;
}