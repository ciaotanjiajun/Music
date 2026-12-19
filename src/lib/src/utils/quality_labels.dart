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

/// 非会员选择最高档（无损）时，自动降一个挡位到极高 320K。
int effectiveQualityBr(int br, {required bool isVip}) {
  if (isVip) return br;
  final tiers = kQualityTiers.map((e) => e.$1).toList(); // 升序
  final idx = tiers.indexOf(br);
  if (idx > 0 && br == kLosslessQualityBr) return tiers[idx - 1];
  return br;
}

/// 在线取流优先级：从「当前有效档位」开始逐级向下退（无损→极高→较高→标准），
/// 而不是拿不到地址就直接掉到标准 128K。非会员从极高 320K 开始。
List<int> qualityFallbackOrder(int preferredBr, {required bool isVip}) {
  final effective = effectiveQualityBr(preferredBr, isVip: isVip);
  final tiers = kQualityTiers.map((e) => e.$1).toList()
    ..sort((a, b) => b.compareTo(a)); // 降序
  final out = <int>[];
  for (final t in tiers) {
    if (t <= effective) out.add(t);
  }
  if (out.isEmpty) out.add(tiers.last);
  return out;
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
