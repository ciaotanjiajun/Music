/// 播放音质档位规则适配层：档位表、降级顺序与显示名由 Rust `library` 唯一实现。
library;

import '../services/business_core.dart';

Map<String, dynamic> _call(String action, [Map<String, dynamic>? payload]) {
  final env = BusinessCore.instance.command('library', action, payload);
  if (env['ok'] != true) {
    throw StateError('library.$action 失败：${env['error']}');
  }
  return Map<String, dynamic>.from(env['result'] as Map);
}

/// (码率上限, 显示名, 一句话说明)，内容来自 Rust。
final List<(int, String, String)> kQualityTiers = [
  for (final e in (_call('qualityTiers')['tiers'] as List))
    (
      ((e as List)[0] as num).toInt(),
      e[1].toString(),
      e[2].toString(),
    ),
];

/// 默认档位（极高 320K），未知码率时兜底到它。
const int kDefaultQualityBr = 320000;

/// 无损 FLAC（最高档，需要会员账号）。
const int kLosslessQualityBr = 999000;

List<int> qualityFallbackOrder(int preferredBr) => [
      for (final e in _call('qualityFallbackOrder', {'br': preferredBr})['order'] as List)
        (e as num).toInt(),
    ];

Future<T?> firstPlayableQuality<T>({
  required int preferredBr,
  required Future<T?> Function(int br) attempt,
  void Function(int br, Object error)? onError,
  bool Function()? isCancelled,
}) async {
  for (final br in qualityFallbackOrder(preferredBr)) {
    if (isCancelled?.call() ?? false) return null;
    try {
      final value = await attempt(br);
      if (isCancelled?.call() ?? false) return null;
      if (value != null) return value;
    } catch (e) {
      if (isCancelled?.call() ?? false) return null;
      onError?.call(br, e);
    }
  }
  return null;
}

String qualityLabel(int br) =>
    _call('qualityLabel', {'br': br})['label'].toString();

String qualityShortLabel(int br) =>
    _call('qualityShortLabel', {'br': br})['label'].toString();
