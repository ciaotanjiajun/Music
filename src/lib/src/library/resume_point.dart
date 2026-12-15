/// 断点续播（S1.10）：上次听到哪儿。
///
/// 为什么单独存一份、而不是塞进 `play_stats.json`：统计是「累计账本」，
/// 只关心次数与最后时间；续播点关心「精确位置 + 是否值得续」，生命周期也不同
/// （续播一次就该作废，统计不该）。混在一起会让两个功能互相牵制。
///
/// 判据都在纯函数里，`tool/verify_resume.dart` 守着：
/// - 听到过（≥ [kResumeMinPosMs]）才算数，划过去半秒的歌不值得下次弹卡片；
/// - 快听完了（距结尾不足尾巴）不续播——用户想听会自己点，弹出来只会烦人；
/// - 短文件按 10% 算尾巴：样例 6 秒的歌，尾巴 0.6 秒，否则「听到 4 秒」会被当成听完。
library;

import 'play_stats.dart' show relativePlayedAt;

/// 文件外层版本。3 = 多条候选（`points` 列表）；读接受 1 / 2（老文件只有一条）。
const int kResumeSchema = 3;

/// 单条记录自己的版本（1 = 无队列，2 = 带队列）。列表里每条都还用 2，
/// 这样老的 `resumeFromJson` 单条解析依旧能吃——格式演进只动外层。
const int kResumePointSchema = 2;

/// 最多记几条候选项。
///
/// 为什么不是无限：卡片只显示最上面那一条，剩下的只在「换一个」里露脸。
/// 记太多等于把用户几个月前听一半就关掉的东西翻出来，那不叫续播，叫翻旧账。
const int kMaxResumeCandidates = 5;

/// 至少听了这么久才算「听到过」（毫秒）。
const int kResumeMinPosMs = 2000;

/// 距结尾这么近就算听完（毫秒）。短文件另按 10% 折算，见 [worthResuming]。
const int kResumeTailMs = 3000;

/// 一条续播记录。字段全部可空容错在 [resumeFromJson] 里处理。
class ResumePoint {
  const ResumePoint({
    required this.path,
    required this.posMs,
    this.durMs = 0,
    this.title = '',
    this.artist = '',
    this.savedAtMs = 0,
    this.queuePaths = const <String>[],
    this.queueIndex = 0,
  });

  /// 绝对路径（原样保存，不做小写归一——要拿去打开文件）。
  final String path;
  final int posMs;
  final int durMs;
  final String title;
  final String artist;
  final int savedAtMs;

  /// 上次的播放队列（本地路径，按队列顺序）。空 = 只记单曲。
  ///
  /// 只存**全是本地文件**的队列：混着在线曲目的队列没法在下次启动时原样还原
  /// （在线曲目要靠插件和登录态），存了也只会错位。
  final List<String> queuePaths;

  /// 队列里当前这首的下标；[queuePaths] 为空时无意义。
  final int queueIndex;

  /// 队列长度（空队列按 1 算，即「就这一首」）。
  int get queueLength => queuePaths.isEmpty ? 1 : queuePaths.length;

  /// 卡片上那句「第 3/8 首」；只有一首时返回空串。
  String get queueText =>
      queuePaths.length <= 1 ? '' : ' · 第 ${queueIndex + 1}/${queuePaths.length} 首';

  /// 展示用（`03:12 / 04:05`）；时长未知时只显示位置。
  String get clock {
    final pos = _mmss(posMs);
    if (durMs <= 0) return pos;
    return '$pos / ${_mmss(durMs)}';
  }

  /// 列表里的一行文字：`歌名 · 歌手`，缺歌手时只给歌名。
  String get label {
    final t = title.trim();
    final a = artist.trim();
    if (t.isEmpty) return path.split(RegExp(r'[\\/]')).last;
    return a.isEmpty ? t : '$t · $a';
  }

  static String _mmss(int ms) {
    final total = (ms < 0 ? 0 : ms) ~/ 1000;
    final m = total ~/ 60;
    final s = total % 60;
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }
}

/// 位置夹紧：负数归零，超过总时长就贴到结尾。
int clampPos(int posMs, int durMs) {
  if (posMs < 0) return 0;
  if (durMs > 0 && posMs > durMs) return durMs;
  return posMs;
}

/// 这条记录值不值得下次弹「继续上次播放」。
bool worthResuming(
  ResumePoint p, {
  int minPosMs = kResumeMinPosMs,
  int tailMs = kResumeTailMs,
}) {
  if (p.path.trim().isEmpty) return false;
  if (p.posMs < minPosMs) return false;
  if (p.durMs <= 0) return true; // 时长未知：交给播放器自己夹紧
  final tenth = p.durMs ~/ 10;
  final tail = tenth < tailMs ? tenth : tailMs;
  return p.posMs < p.durMs - tail;
}

/// 构造一条记录；路径为空返回 null（宁可不记，也不要在界面上弹个空卡片）。
///
/// 队列口径：空串路径会被剔掉；如果当前曲目不在队列里，队列整体作废（只留单曲）；
/// 下标夹进合法范围。这样读出来的一定是「能直接 playQueue 的」形状。
ResumePoint? makeResumePoint({
  required String path,
  required int posMs,
  int durMs = 0,
  String title = '',
  String artist = '',
  int savedAtMs = 0,
  List<String> queuePaths = const <String>[],
  int queueIndex = 0,
}) {
  final p = path.trim();
  if (p.isEmpty) return null;
  final queue = <String>[];
  for (final q in queuePaths) {
    final t = q.trim();
    if (t.isNotEmpty) queue.add(t);
  }
  var qIndex = queueIndex;
  var useQueue = queue.length > 1;
  if (useQueue) {
    final want = p.toLowerCase();
    var at = -1;
    for (var i = 0; i < queue.length; i++) {
      if (queue[i].toLowerCase() == want) {
        at = i;
        break;
      }
    }
    if (at < 0) {
      useQueue = false; // 当前曲目不在队列里：队列不可信，别拿它续播
    } else {
      qIndex = at;
    }
  } else {
    qIndex = 0;
  }
  if (!useQueue) qIndex = 0;
  return ResumePoint(
    path: p,
    posMs: clampPos(posMs, durMs),
    durMs: durMs < 0 ? 0 : durMs,
    title: title.trim(),
    artist: artist.trim(),
    savedAtMs: savedAtMs,
    queuePaths: useQueue ? List<String>.unmodifiable(queue) : const <String>[],
    queueIndex: qIndex,
  );
}

/// 续播时该用的队列：返回 `(路径列表, 起始下标)`；队列里有文件已不在就返回 null。
///
/// 判据用注入的 [exists]（生产传 `File(...).existsSync`，自检传假函数）——
/// 这样「队列还原」这条规则能脱开文件系统测。
({List<String> paths, int index})? resumableQueue(
  ResumePoint p, {
  required bool Function(String path) exists,
}) {
  final queue = p.queuePaths.isEmpty ? <String>[p.path] : p.queuePaths;
  for (final q in queue) {
    if (!exists(q)) return null;
  }
  final index = p.queuePaths.isEmpty
      ? 0
      : p.queueIndex.clamp(0, p.queuePaths.length - 1);
  return (paths: List<String>.unmodifiable(queue), index: index);
}

Map<String, Object?> resumeToJson(ResumePoint p) => {
      'schema': kResumePointSchema,
      'path': p.path,
      'pos': p.posMs,
      'dur': p.durMs,
      'title': p.title,
      'artist': p.artist,
      'at': p.savedAtMs,
      if (p.queuePaths.isNotEmpty)
        'queue': {'paths': p.queuePaths, 'i': p.queueIndex},
    };

/// 解析 `last_session.json`。任何一处不像样都返回 null（整份丢弃，不猜）。
///
/// 接受 schema 1（没有队列，老文件）与 2（带队列）；3 是列表外层，不该出现在单条里，
/// 但也认（避免手改文件后整份作废）。其它版本不硬读。
ResumePoint? resumeFromJson(Object? raw) {
  if (raw is! Map) return null;
  final schema = _asInt(raw['schema']);
  if (schema != null && schema != 1 && schema != 2 && schema != 3) return null;
  final path = raw['path'];
  if (path is! String || path.trim().isEmpty) return null;
  final pos = _asInt(raw['pos']) ?? 0;
  final dur = _asInt(raw['dur']) ?? 0;
  var queuePaths = const <String>[];
  var queueIndex = 0;
  final q = raw['queue'];
  if (q is Map) {
    final paths = q['paths'];
    if (paths is List) {
      final out = <String>[];
      for (final e in paths) {
        if (e is String && e.trim().isNotEmpty) out.add(e.trim());
      }
      queuePaths = out;
      queueIndex = _asInt(q['i']) ?? 0;
    }
  }
  return makeResumePoint(
    path: path,
    posMs: pos,
    durMs: dur < 0 ? 0 : dur,
    title: raw['title'] is String ? raw['title'] as String : '',
    artist: raw['artist'] is String ? raw['artist'] as String : '',
    savedAtMs: _asInt(raw['at']) ?? 0,
    queuePaths: queuePaths,
    queueIndex: queueIndex,
  );
}

/// 一条候选的身份：同一场「听的会话」只该有一条记录。
///
/// 有队列就按**队列签名**（整串路径）算——同一张专辑里从第 2 首听到第 5 首，
/// 还是在同一个键上更新位置，不会攒出五条「专辑甲 第 2/3 首」。
/// 没有队列就按当前文件路径（大小写不敏感，Windows 那边同一文件不会算出两个键）。
String candidateKey(ResumePoint p) {
  if (p.queuePaths.length > 1) {
    return 'q:${p.queuePaths.join('\u0000').toLowerCase()}';
  }
  return 'p:${p.path.toLowerCase()}';
}

/// 写入一条候选：同一个键替换旧条目并挪到最前；超出 [max] 从**尾部**丢。
///
/// 新列表一定按「最近在前」排列：调用方拿到的第一条就是卡片该显示的那条。
List<ResumePoint> upsertCandidate(
  List<ResumePoint> list,
  ResumePoint p, {
  int max = kMaxResumeCandidates,
}) {
  final key = candidateKey(p);
  final out = <ResumePoint>[p];
  for (final e in list) {
    if (candidateKey(e) == key) continue;
    out.add(e);
    if (max > 0 && out.length >= max) break;
  }
  return List<ResumePoint>.unmodifiable(out);
}

/// 从列表里去掉一条（续播过就该消失，但别把别的候选一起清掉）。
List<ResumePoint> removeCandidate(List<ResumePoint> list, ResumePoint p) {
  final key = candidateKey(p);
  return List<ResumePoint>.unmodifiable(
      list.where((e) => candidateKey(e) != key).toList());
}

/// 「上次是什么时候听到这儿的」—— `刚刚` / `3 分钟前` / `昨天 21:12` / `2026-12-01`。
///
/// 复用统计那边的时间分档（[relativePlayedAt]）而不是另写一套：同一份时间在
/// 「最近」页签和续播卡片上必须说同一句话，否则用户会以为是两件不同的事。
/// 没有时间戳（老文件、手改丢了 `at`）返回空串，调用方据此**不显示这半句**。
String resumeSavedLabel(int savedAtMs, {int nowMs = 0}) {
  if (savedAtMs <= 0) return '';
  return relativePlayedAt(savedAtMs, nowMs: nowMs);
}

/// 卡片 / 面板上真正能点的那些：值得续 + 文件还在。
///
/// 坏记录（文件被删、听不到 2 秒、快听完了）**在这里就被过滤掉**，
/// 不要等界面各自判一遍——判据分散了迟早有一处漏。
///
/// 顺序按 `savedAtMs` **倒序**（最近在前），时间相同的保持原序（稳定排序）：
/// 界面拿 `first` 当「上次那条」，这一步是唯一的保证——`upsertCandidate` 只在
/// 写入时置前，手改过的文件或老格式读出来的顺序不该被信任。
/// 没有时间戳（`savedAtMs <= 0`）的排在有时刻的后面，组内仍按原序。
List<ResumePoint> resumableCandidates(
  List<ResumePoint> list, {
  required bool Function(String path) exists,
  int minPosMs = kResumeMinPosMs,
  int tailMs = kResumeTailMs,
}) {
  final kept = <ResumePoint>[];
  for (final p in list) {
    if (!worthResuming(p, minPosMs: minPosMs, tailMs: tailMs)) continue;
    if (!exists(p.path)) continue;
    kept.add(p);
  }
  if (kept.length < 2) return List<ResumePoint>.unmodifiable(kept);
  final order = List<int>.generate(kept.length, (i) => i);
  order.sort((a, b) {
    final pa = kept[a];
    final pb = kept[b];
    final ta = pa.savedAtMs > 0;
    final tb = pb.savedAtMs > 0;
    if (ta != tb) return ta ? -1 : 1; // 有时间戳的在前
    if (ta && pa.savedAtMs != pb.savedAtMs) {
      return pb.savedAtMs.compareTo(pa.savedAtMs); // 新的在前
    }
    return a.compareTo(b); // 同刻 / 都没时间戳：原序（稳定）
  });
  return List<ResumePoint>.unmodifiable([for (final i in order) kept[i]]);
}

/// 整个文件的写法：外层 schema 3 + `points` 列表。
Map<String, Object?> resumeListToJson(List<ResumePoint> list) => {
      'schema': kResumeSchema,
      'points': [for (final p in list) resumeToJson(p)],
    };

/// 解析整个文件。三种输入都吃：
/// - schema 3 的列表（新格式）；
/// - schema 1 / 2 的单条（老格式，读成一条候选）；
/// - 坏数据（返回空列表，不抛）。
List<ResumePoint> resumeListFromJson(Object? raw) {
  if (raw is! Map) return const <ResumePoint>[];
  final schema = _asInt(raw['schema']);
  final points = raw['points'];
  if (schema == kResumeSchema && points is List) {
    final out = <ResumePoint>[];
    for (final e in points) {
      final p = resumeFromJson(e);
      if (p != null) out.add(p);
      if (out.length >= kMaxResumeCandidates) break;
    }
    return List<ResumePoint>.unmodifiable(out);
  }
  // 老格式：整份就是一个记录（schema 1 或 2）。
  final single = resumeFromJson(raw);
  return single == null
      ? const <ResumePoint>[]
      : List<ResumePoint>.unmodifiable([single]);
}

/// 数字写成字符串 / 浮点也认（手工改过文件的用户不该把功能改没了）。
int? _asInt(Object? v) {
  if (v is int) return v;
  if (v is double) return v.isFinite ? v.round() : null;
  if (v is String) return int.tryParse(v.trim()) ?? double.tryParse(v.trim())?.round();
  return null;
}
