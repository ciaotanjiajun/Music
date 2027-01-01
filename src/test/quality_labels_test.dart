import 'package:flutter_test/flutter_test.dart';

import 'package:music/src/services/rust_core.dart';
import 'package:music/src/utils/quality_labels.dart';

void main() {
  setUpAll(RustCore.ensureCoreAvailable);

  test('取流顺序从用户选定档位逐级向下，不再按会员字段预判降级', () {
    expect(qualityFallbackOrder(999000), [999000, 320000, 192000, 128000]);
    expect(qualityFallbackOrder(320000), [320000, 192000, 128000]);
    expect(qualityFallbackOrder(192000), [192000, 128000]);
    expect(qualityFallbackOrder(128000), [128000]);
  });

  test('选定档位被拒绝或无地址时静默尝试下一档直到可播放', () async {
    final tried = <int>[];
    final errors = <int>[];
    final got = await firstPlayableQuality<String>(
      preferredBr: 999000,
      attempt: (br) async {
        tried.add(br);
        if (br == 999000) throw StateError('需要会员');
        if (br == 320000) return null;
        return 'stream-$br';
      },
      onError: (br, _) => errors.add(br),
    );
    expect(got, 'stream-192000');
    expect(tried, [999000, 320000, 192000]);
    expect(errors, [999000]);
  });

  test('所有档位都不可播放时返回 null', () async {
    final tried = <int>[];
    final got = await firstPlayableQuality<String>(
      preferredBr: 999000,
      attempt: (br) async {
        tried.add(br);
        if (br == 128000) return null;
        throw StateError('不可用');
      },
    );
    expect(got, isNull);
    expect(tried, [999000, 320000, 192000, 128000]);
  });

  test('切歌取消后不再继续尝试更低的音质档位', () async {
    final tried = <int>[];
    var cancelled = false;
    final got = await firstPlayableQuality<String>(
      preferredBr: 999000,
      isCancelled: () => cancelled,
      attempt: (br) async {
        tried.add(br);
        cancelled = true;
        return null;
      },
    );
    expect(got, isNull);
    expect(tried, [999000]);
  });
}
