// 听歌打卡数据层自检（续69 · Flutter test，不点界面）。
//
// 为什么单独测服务：纯函数（bumpDay / addDayListened / daysFromJson…）已由
// tool\verify_play_stats.dart 覆盖，但「markPlayed / noteListened 有没有真的往
// days 里记」「flush 有没有把 days 写进 play_stats.json」「换目录再读回来还在不在」
// 「clear 有没有一并清掉」「旧版文件没有 days 段能不能读」只有服务层能验。
//
// 跑法：cd src && flutter test --no-pub test\play_stats_service_checkin_test.dart

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music/src/library/play_stats.dart';
import 'package:music/src/library/play_stats_service.dart';
import 'package:music/src/services/rust_core.dart';

File _statsFile(Directory dir) =>
    File('${dir.path}${Platform.pathSeparator}play_stats.json');

Directory _tempDir(String tag) {
  final d = Directory.systemTemp.createTempSync('music_checkin_${tag}_');
  addTearDown(() {
    try {
      d.deleteSync(recursive: true);
    } catch (_) {}
  });
  return d;
}

void main() {
  setUpAll(RustCore.ensureCoreAvailable);
  test('打卡：markPlayed / noteListened 记入 days，flush 落盘，换目录重读还在',
      () async {
    final dir = _tempDir('save');
    final svc = PlayStatsService.instance;
    svc.bindDir(dir.path);
    await svc.ensureLoaded();

    final now = DateTime(2026, 12, 16, 21, 30).millisecondsSinceEpoch;
    final key = dayKeyOf(now);
    expect(key, '2026-12-16');

    svc.markPlayed(r'C:\Music\a.mp3', nowMs: now);
    svc.markPlayed(r'C:\Music\a.mp3', nowMs: now + 60000);
    expect(svc.days[key]?.plays, 2);
    expect(svc.days[key]?.listenedMs, 0);

    // noteListened 走 DateTime.now() 记账（生产口径），所以时长记在「今天」的键上。
    final today = dayKeyOf(DateTime.now().millisecondsSinceEpoch);
    svc.noteListened(r'C:\Music\a.mp3', 1500);
    svc.noteListened(r'C:\Music\a.mp3', 60000); // 超守卫，只认 kListenDeltaGuardMs
    final listenedToday = svc.days[today]?.listenedMs ?? 0;
    expect(listenedToday, greaterThanOrEqualTo(1500));
    expect(listenedToday, lessThanOrEqualTo(1500 + kListenDeltaGuardMs));

    await svc.flush();
    final raw =
        jsonDecode(_statsFile(dir).readAsStringSync()) as Map<String, dynamic>;
    expect(raw.containsKey('days'), isTrue);
    final daysJson = raw['days'] as Map<String, dynamic>;
    expect(daysJson[key] is Map, isTrue);
    expect((daysJson[key] as Map)['p'], 2);
    expect((daysJson[today] as Map)['m'], listenedToday);

    // 换到另一个目录触发内存重置，再绑回原目录：数据从磁盘读回来。
    final other = _tempDir('other');
    svc.bindDir(other.path);
    expect(svc.days, isEmpty);
    svc.bindDir(dir.path);
    await svc.ensureLoaded();
    expect(svc.days[key]?.plays, 2);
    expect(svc.days[today]?.listenedMs, listenedToday);
    // 重读后「今天已听」的打卡文案不空
    expect(checkInLine(svc.days), isNotEmpty);
  });

  test('打卡：clear 一并清掉 days，落盘不再写 days 键', () async {
    final dir = _tempDir('clear');
    final svc = PlayStatsService.instance;
    svc.bindDir(dir.path);
    await svc.ensureLoaded();
    svc.markPlayed('b.mp3', nowMs: DateTime(2026, 12, 16, 10).millisecondsSinceEpoch);
    await svc.flush();
    expect(svc.days.isNotEmpty, isTrue);

    await svc.clear();
    expect(svc.days, isEmpty);
    expect(svc.stats, isEmpty);
    final raw =
        jsonDecode(_statsFile(dir).readAsStringSync()) as Map<String, dynamic>;
    expect(raw.containsKey('days'), isFalse);
  });

  test('打卡：旧版 play_stats.json（无 days 段）兼容读取', () async {
    final dir = _tempDir('legacy');
    _statsFile(dir).writeAsStringSync(
        '{"schema":2,"stats":{"a.mp3":{"c":3,"t":123,"m":456}}}');
    final svc = PlayStatsService.instance;
    svc.bindDir(dir.path);
    await svc.ensureLoaded();
    expect(svc.countOf('a.mp3'), 3);
    expect(svc.stats.length, 1);
    expect(svc.days, isEmpty);
    expect(checkInLine(svc.days), isEmpty);
  });

  test('打卡：连续记账（每秒一次）最迟 6 秒也会落盘，不会被防抖饿死', () async {
    final dir = _tempDir('periodic');
    final svc = PlayStatsService.instance;
    svc.bindDir(dir.path);
    await svc.ensureLoaded();
    svc.markPlayed('c.mp3',
        nowMs: DateTime(2026, 12, 16, 9).millisecondsSinceEpoch);
    final f = _statsFile(dir);
    // 模拟连续播放：每 800ms 一次 noteListened，一直重置 1.2s 防抖计时器。
    for (var i = 0; i < 12 && !f.existsSync(); i++) {
      svc.noteListened('c.mp3', 500);
      await Future<void>.delayed(const Duration(milliseconds: 800));
    }
    // 到期强制 flush 是异步写盘，最多再等 1.5 秒。
    for (var i = 0; i < 15 && !f.existsSync(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(f.existsSync(), isTrue);
    final raw = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
    expect(raw.containsKey('days'), isTrue);
    expect((raw['stats'] as Map).containsKey('c.mp3'), isTrue);
  });

  test('打卡：剪枝上限 400 天（超出直接丢弃，不落盘）', () {
    final keep = pruneDays({
      '2026-12-16': const PlayDay(plays: 1),
      '2025-01-01': const PlayDay(plays: 1),
    }, today: '2026-12-16');
    expect(keep.containsKey('2026-12-16'), isTrue);
    expect(keep.containsKey('2025-01-01'), isFalse);
  });
}