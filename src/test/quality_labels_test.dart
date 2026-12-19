import 'package:flutter_test/flutter_test.dart';

import 'package:music/src/utils/quality_labels.dart';

void main() {
  test('非会员无损自动降一档到极高 320K，会员保持无损', () {
    expect(effectiveQualityBr(999000, isVip: false), 320000);
    expect(effectiveQualityBr(999000, isVip: true), 999000);
    expect(effectiveQualityBr(320000, isVip: false), 320000);
    expect(effectiveQualityBr(192000, isVip: false), 192000);
  });

  test('取流失败按档位逐级向下退，不再直接掉到 128K', () {
    expect(qualityFallbackOrder(999000, isVip: true),
        [999000, 320000, 192000, 128000]);
    expect(
        qualityFallbackOrder(999000, isVip: false), [320000, 192000, 128000]);
    expect(
        qualityFallbackOrder(320000, isVip: false), [320000, 192000, 128000]);
    expect(qualityFallbackOrder(192000, isVip: false), [192000, 128000]);
    expect(qualityFallbackOrder(128000, isVip: false), [128000]);
  });
}
