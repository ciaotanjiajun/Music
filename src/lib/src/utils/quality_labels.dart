/// 播放音质档位的唯一事实来源。
///
/// 设置页的档位列表、播放页音质胶囊、下载页的码率选择都从这里取名字：
/// 以前设置页写「无损 FLAC」、播放页胶囊写「Lossless」，同一个档位两个名字，
/// 用户选了「极高 320K」再看胶囊还以为没生效。这里统一成一套文案。
library;

/// (码率上限, 显示名, 一句话说明)
const List<(int, String, String)> kQualityTiers = <(int, String, String)>[
  (128000, '标准 128K', '最省流量'),
  (192000, '较高 192K', '日常够用'),
  (320000, '极高 320K', '推荐之选'),
  (999000, '无损 FLAC', '需要会员账号'),
];

/// 默认档位（极高 320K），未知码率时兜底到它。
const int kDefaultQualityBr = 320000;

/// 无损 FLAC（最高档，需要会员账号）。
const int kLosslessQualityBr = 999000;

/// 在线取流优先级：从用户选定的档位开始逐级向下退
/// （无损→极高→较高→标准），直到找到能播放的档位。
///
/// 不在选档时按账号会员字段预判降级：同一个账号在不同音源、不同歌曲上的
/// 可播放档位并不相同，应该以实际取流和装载结果为准。
List<int> qualityFallbackOrder(int preferredBr) {
  final tiers = kQualityTiers.map((e) => e.$1).toList()
    ..sort((a, b) => b.compareTo(a)); // 降序
  final out = <int>[
    for (final t in tiers)
      if (t <= preferredBr) t,
  ];
  if (out.isEmpty) out.add(tiers.last);
  return out;
}

/// 按 [qualityFallbackOrder] 从选定档位逐档尝试，直到 [attempt] 返回非空。
///
/// 某一档返回 null（没有地址/不可用）或抛异常（插件拒绝、需要会员、地址装载
/// 失败等）都视为这一档不可播放，静默切到下一档继续尝试；[onError] 只供调用方
/// 记日志，不应向用户弹提示。全部档位都失败时返回 null。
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

/// 码率上限 → 显示名。未知值按最接近的档位取，绝不返回空串。
String qualityLabel(int br) {
  for (final (value, label, _) in kQualityTiers) {
    if (value == br) return label;
  }
  // 未知码率：取不超过它的最高档，仍未知则用默认档。
  var best = kQualityTiers.first.$1;
  for (final (value, _, _) in kQualityTiers) {
    if (value <= br && value > best) best = value;
  }
  for (final (value, label, _) in kQualityTiers) {
    if (value == best) return label;
  }
  return '极高 320K';
}

/// 工具行用两字短标签（标准 / 较高 / 极高 / 无损），与随机/倍速/定时等宽。
String qualityShortLabel(int br) {
  final full = qualityLabel(br);
  final gap = full.indexOf(' ');
  return gap > 0 ? full.substring(0, gap) : full;
}
