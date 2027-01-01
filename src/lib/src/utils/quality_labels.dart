/// 播放音质档位规则适配层：与 Rust `library.quality*` 同一套静态档位表；
/// 这些值在界面构建与播放页高频读取，改为纯内存常量与缓存，不触发 FFI。
library;

/// (码率上限, 显示名, 一句话说明)。
const List<(int, String, String)> kQualityTiers = [
  (128000, '标准 128K', '最省流量'),
  (192000, '较高 192K', '日常够用'),
  (320000, '极高 320K', '推荐之选'),
  (999000, '无损 FLAC', '需要会员账号'),
];

/// 默认档位（极高 320K），未知码率时兜底到它。
const int kDefaultQualityBr = 320000;

/// 无损 FLAC（最高档，需要会员账号）。
const int kLosslessQualityBr = 999000;

const List<int> _kTierBits = [128000, 192000, 320000, 999000];

List<int> qualityFallbackOrder(int preferredBr) {
  final out = <int>[
    for (final t in const [999000, 320000, 192000, 128000])
      if (t <= preferredBr) t,
  ];
  if (out.isEmpty) out.add(128000);
  return out;
}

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

String qualityLabel(int br) {
  var best = 128000;
  for (final v in _kTierBits) {
    if (v <= br && v > best) best = v;
  }
  return switch (best) {
    192000 => '较高 192K',
    320000 => '极高 320K',
    999000 => '无损 FLAC',
    _ => '标准 128K',
  };
}

String qualityShortLabel(int br) =>
    qualityLabel(br).split(' ').first;
