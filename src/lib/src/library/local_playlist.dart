/// 本地自建歌单的**纯数据层**（纯 Dart，无 Flutter 依赖）。
///
/// 为什么单独一层：歌单是「主体」的功能，必须断网可用、与插件无关；同时它的
/// 增删改序是唯一容易写错的部分（去重、越界、并发落盘），抽成纯 Dart 才能用
/// `dart run tool/verify_playlists.dart` 直接跑断言，不用起 Flutter 引擎。
///
/// 落盘：`<数据根>\library\playlists.json`，与曲库索引同目录、同原子写入法
/// （先写 `.tmp` 再改名）。**以路径为准**——曲目字段的事实来源永远是
/// index.json / 磁盘标签；续50 起额外存一份「加入时快照」（大小/时长/标题），
/// 只用于重新定位时核对是不是同一首，**不供界面展示**，避免标签改了显示过期值。
library;

import 'dart:convert';
import 'dart:io';

/// 歌单文件结构版本：不兼容时丢弃重建（歌单丢了比读崩溃好，但版本内必须稳）。
///
/// - **1**：`tracks` 只有路径；
/// - **2**（续50）：多一份 `snapshots`（路径 → 加入时的文件大小/时长/标题）。
///   只为「重新定位」提供**内容参照**，**不作为界面元数据来源**——标签改了不会回写，
///   展示永远走 index.json / 磁盘标签。读取时 1 和 2 都认，写入统一写 2。
/// - **3**（续81）：多一份可选的 `cover`（自定义封面路径；空 / 缺省 = 沿用
///   首曲封面）。图片由服务复制到 `<数据根>\library\playlist_covers\`，
///   原图之后移动或删除也不影响显示。读取 1 / 2 / 3，写入统一写 3。
const kPlaylistSchema = 3;

/// 加入歌单那一刻的文件快照（只用于核对「换位置后还是不是这首」）。
///
/// 不是元数据副本：标题/时长会过期，界面不读它；重新定位时拿它和新文件比对，
/// 差得太多就提醒用户确认，避免同名不同歌被批量配错。
class TrackSnapshot {
  const TrackSnapshot({
    this.sizeBytes = 0,
    this.durationMs = 0,
    this.title = '',
  });

  final int sizeBytes;
  final int durationMs;
  final String title;

  bool get isEmpty => sizeBytes == 0 && durationMs == 0 && title.isEmpty;

  Map<String, Object?> toJson() => {
        if (sizeBytes != 0) 'sizeBytes': sizeBytes,
        if (durationMs != 0) 'durationMs': durationMs,
        if (title.isNotEmpty) 'title': title,
      };

  static TrackSnapshot? fromJson(Object? raw) {
    if (raw is! Map) return null;
    int intOf(Object? v) => v is num ? v.toInt() : 0;
    final s = TrackSnapshot(
      sizeBytes: intOf(raw['sizeBytes']),
      durationMs: intOf(raw['durationMs']),
      title: raw['title']?.toString() ?? '',
    );
    return s.isEmpty ? null : s;
  }
}

/// 一个本地歌单。
///
/// `tracks` 存的是**原始路径**（不是小写 key）：小写只用于比较，落盘保留原样，
/// 否则「在文件夹中显示」之类的后续操作拿到的路径大小写就不对了。
class LocalPlaylist {
  LocalPlaylist({
    required this.id,
    required this.name,
    List<String>? tracks,
    Map<String, TrackSnapshot>? snapshots,
    required this.createdAtMs,
    required this.updatedAtMs,
    String coverPath = '',
  })  : tracks = tracks ?? <String>[],
        snapshots = snapshots ?? <String, TrackSnapshot>{},
        coverPath = coverPath.trim();

  final String id;
  String name;
  final List<String> tracks;

  /// 自定义封面路径（续81）。空串 = 没有自定义封面，界面回退到首曲封面。
  String coverPath;

  /// 路径（小写）→ 加入时的快照。只在重新定位时当参照，不供界面展示。
  final Map<String, TrackSnapshot> snapshots;

  final int createdAtMs;
  int updatedAtMs;

  int get count => tracks.length;

  /// 是否已含该路径（大小写不敏感，与索引主键口径一致）。
  bool contains(String path) {
    final k = path.toLowerCase();
    for (final t in tracks) {
      if (t.toLowerCase() == k) return true;
    }
    return false;
  }

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'createdAtMs': createdAtMs,
        'updatedAtMs': updatedAtMs,
        if (coverPath.isNotEmpty) 'cover': coverPath,
        'tracks': tracks,
        if (snapshots.isNotEmpty)
          'snapshots': {
            for (final e in snapshots.entries) e.key: e.value.toJson(),
          },
      };

  static LocalPlaylist? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id']?.toString() ?? '';
    if (id.isEmpty) return null;
    final list = <String>[];
    final t = raw['tracks'];
    if (t is List) {
      for (final e in t) {
        final s = e?.toString() ?? '';
        if (s.isNotEmpty) list.add(s);
      }
    }
    final snaps = <String, TrackSnapshot>{};
    final rawSnaps = raw['snapshots'];
    if (rawSnaps is Map) {
      rawSnaps.forEach((key, value) {
        final k = key.toString().toLowerCase();
        final s = TrackSnapshot.fromJson(value);
        if (k.isNotEmpty && s != null) snaps[k] = s;
      });
    }
    int intOf(Object? v) => v is num ? v.toInt() : 0;
    return LocalPlaylist(
      id: id,
      name: (raw['name']?.toString() ?? '').isEmpty
          ? '未命名歌单'
          : raw['name'].toString(),
      tracks: list,
      snapshots: snaps,
      coverPath: raw['cover']?.toString().trim() ?? '',
      createdAtMs: intOf(raw['createdAtMs']),
      updatedAtMs: intOf(raw['updatedAtMs']),
    );
  }
}

/// 歌单文件的读写（纯 IO，不含业务规则）。
class LocalPlaylistFile {
  LocalPlaylistFile(this.dir);

  final String dir;

  File get file => File(_join(dir, 'playlists.json'));

  Future<List<LocalPlaylist>> load() async {
    try {
      if (!await file.exists()) return <LocalPlaylist>[];
      final raw = jsonDecode(await file.readAsString());
      if (raw is! Map) return <LocalPlaylist>[];
      // schema 1（只有 tracks）/ 2（快照）继续可读：升级不能把用户已有歌单读没。
      final schema = (raw['schema'] as num?)?.toInt() ?? 0;
      if (schema != 1 && schema != 2 && schema != kPlaylistSchema) {
        return <LocalPlaylist>[];
      }
      final out = <LocalPlaylist>[];
      final list = raw['playlists'];
      if (list is List) {
        for (final e in list) {
          final p = LocalPlaylist.fromJson(e);
          if (p != null) out.add(p);
        }
      }
      return out;
    } catch (_) {
      // 文件坏了不是灾难：歌单是轻数据，重新建比弹错误框体面。
      return <LocalPlaylist>[];
    }
  }

  Future<void> save(List<LocalPlaylist> playlists) async {
    final d = Directory(dir);
    if (!await d.exists()) await d.create(recursive: true);
    final tmp = File(_join(dir, 'playlists.json.tmp'));
    await tmp.writeAsString(
      jsonEncode({
        'schema': kPlaylistSchema,
        'playlists': [for (final p in playlists) p.toJson()],
      }),
      flush: true,
    );
    if (await file.exists()) {
      try {
        await file.delete();
      } catch (_) {}
    }
    await tmp.rename(file.path);
  }
}

/// 纯函数：往歌单里加一批路径，返回**实际新增的路径**（按加入顺序、`trim` 后的写法）（续64）。
///
/// 规则与 [addTracksTo] 完全一致：跳过已存在（大小写不敏感）、跳过空串、保留
/// 传入顺序。带回「真的加进去了哪几条」是为了**撤销添加**——把这几条按路径
/// 移出就回到加之前的样子，原本已在歌单里的那些不会被误删。
List<String> addTracksDetailed(
  LocalPlaylist p,
  Iterable<String> paths, {
  int nowMs = 0,
}) {
  final added = <String>[];
  for (final raw in paths) {
    final path = raw.trim();
    if (path.isEmpty) continue;
    if (p.contains(path)) continue;
    p.tracks.add(path);
    added.add(path);
  }
  if (added.isNotEmpty && nowMs > 0) p.updatedAtMs = nowMs;
  return added;
}

/// 纯函数：往歌单里加一批路径，返回实际新增条数。
///
/// 规则：跳过已存在（大小写不敏感）、跳过空串、保留传入顺序。
int addTracksTo(LocalPlaylist p, Iterable<String> paths, {int nowMs = 0}) =>
    addTracksDetailed(p, paths, nowMs: nowMs).length;

/// 纯函数：按索引移除，返回是否真的移除了（越界一律 false，不抛）。
bool removeTrackAt(LocalPlaylist p, int index, {int nowMs = 0}) =>
    removeTrackAtDetailed(p, index, nowMs: nowMs) != null;

/// 纯函数：与 [removeTrackAt] 同一套规则，但**带回被移走的那一条**（续60）。
///
/// 返回的 [RemovedTrack] 带着移除前下标、原路径与快照——歌单页的单条「从歌单
/// 移除」要靠它走 [restoreRemoved] 放回原位（与批量移除的撤销同一套）。越界
/// 返回 null，歌单与 `updatedAtMs` 一个字节都不动。
RemovedTrack? removeTrackAtDetailed(
  LocalPlaylist p,
  int index, {
  int nowMs = 0,
}) {
  if (index < 0 || index >= p.tracks.length) return null;
  final gone = p.tracks.removeAt(index);
  final snap = p.snapshots.remove(gone.toLowerCase());
  if (nowMs > 0) p.updatedAtMs = nowMs;
  return RemovedTrack(index: index, path: gone, snapshot: snap);
}

/// 纯函数：把第 [from] 条移到第 [to] 条，返回是否发生了移动。
///
/// 越界一律 false。`to` 按「移动后」的下标理解（与拖拽语义一致）。
bool moveTrack(LocalPlaylist p, int from, int to, {int nowMs = 0}) {
  final n = p.tracks.length;
  if (from < 0 || from >= n || to < 0 || to >= n || from == to) return false;
  final item = p.tracks.removeAt(from);
  p.tracks.insert(to, item);
  if (nowMs > 0) p.updatedAtMs = nowMs;
  return true;
}

/// 一条被移除的条目：移除前的下标 + 原路径 + 原快照（续59 批量 / 续60 单条）。
///
/// 失效清单的「清理 → 撤销」与歌单页的「移除 → 撤销」都要按**原位置**把条目
/// 放回去、连快照一起还原；只带回条数做不到（`removePaths` / `removeTrackAt`
/// 仍只返条数 / bool）。
class RemovedTrack {
  const RemovedTrack({required this.index, required this.path, this.snapshot});

  /// 移除前在 `tracks` 里的下标（回填以它为准）。
  final int index;

  /// 原路径（保留落盘时的大小写写法）。
  final String path;

  /// 移除前的「加入时快照」；本来就没有则为 null。
  final TrackSnapshot? snapshot;
}

/// 纯函数：按路径批量移除（大小写不敏感），返回实际移除条数。
///
/// 多选删除走这里：界面上选中的是一批可见曲目，逐条 `removeTrackAt` 会因为下标
/// 在移除过程中整体前移而删错歌，所以必须一次性按路径匹配。
int removePaths(LocalPlaylist p, Iterable<String> paths, {int nowMs = 0}) =>
    removePathsDetailed(p, paths, nowMs: nowMs).length;

/// 纯函数：与 [removePaths] 同一套匹配规则，但**带回原下标与快照**（续59）。
///
/// 返回按「移除前下标升序」排列；一条都没匹配到返回空表、不做任何改动
/// （`updatedAtMs` 也不动）。快照随条目一起移出——撤销时由 [restoreRemoved]
/// 原样还原。
List<RemovedTrack> removePathsDetailed(
  LocalPlaylist p,
  Iterable<String> paths, {
  int nowMs = 0,
}) {
  final keys = <String>{};
  for (final raw in paths) {
    final k = raw.trim().toLowerCase();
    if (k.isNotEmpty) keys.add(k);
  }
  if (keys.isEmpty) return const <RemovedTrack>[];
  final removed = <RemovedTrack>[];
  final keep = <String>[];
  for (var i = 0; i < p.tracks.length; i++) {
    final t = p.tracks[i];
    final k = t.toLowerCase();
    if (keys.contains(k)) {
      removed.add(RemovedTrack(index: i, path: t, snapshot: p.snapshots[k]));
    } else {
      keep.add(t);
    }
  }
  if (removed.isEmpty) return const <RemovedTrack>[];
  p.tracks
    ..clear()
    ..addAll(keep);
  for (final r in removed) {
    p.snapshots.remove(r.path.toLowerCase());
  }
  if (nowMs > 0) p.updatedAtMs = nowMs;
  return removed;
}

/// 纯函数：把 [removePathsDetailed] 带回的一批条目按**原下标**插回去（续59）。
///
/// 规则（撤销清理不能把歌单改坏）：
/// - 按 `index` 升序插入——先插回前面的槽位，后面条目的原始下标才仍然对得上；
/// - 已在歌单里的路径（大小写不敏感）跳过：重复恢复不该造出两条一样的；
/// - `index` 越界（或为负）夹到 `[0, 当前长度]`；快照有就一并还原；
/// - 返回**真的恢复回去的路径**（按插入顺序）；空输入 / 一条都没恢复时
///   `updatedAtMs` 不动。
List<String> restoreRemoved(
  LocalPlaylist p,
  List<RemovedTrack> removed, {
  int nowMs = 0,
}) {
  if (removed.isEmpty) return const <String>[];
  final ordered = List<RemovedTrack>.from(removed)
    ..sort((a, b) => a.index.compareTo(b.index));
  final restored = <String>[];
  for (final r in ordered) {
    final path = r.path.trim();
    if (path.isEmpty) continue;
    if (p.contains(path)) continue;
    final at = r.index.clamp(0, p.tracks.length);
    p.tracks.insert(at, path);
    final snap = r.snapshot;
    if (snap != null && !snap.isEmpty) {
      p.snapshots[path.toLowerCase()] = snap;
    }
    restored.add(path);
  }
  if (restored.isNotEmpty && nowMs > 0) p.updatedAtMs = nowMs;
  return restored;
}

/// 纯函数：按「界面上看得见的顺序」重排歌单。
///
/// 为什么需要它：歌单里可能存着暂时找不到文件的条目（外置盘没插、文件被移走）。
/// 这些条目界面上不显示、也拖不动，**它们的槽位必须冻结**——否则用户拖一次歌，
/// 那首「丢了的歌」就跑到别的位置去了，插回磁盘后顺序全乱。
///
/// 做法：把 [ordered] 依次填回「原本属于可解析曲目」的槽位，其余槽位原样不动。
///
/// [ordered] 必须与当前可解析子集一一对应（数量相同、集合相同、无重复，大小写不敏感），
/// 否则视为界面传了脏数据：返回 false 且**一个字节都不改**。调用方能给出可解析集合时
/// 一并传 [resolvable]，这样「少传了一首」也能被发现（只靠 ordered 自己看不出来）。
bool applyVisibleOrder(
  LocalPlaylist p,
  List<String> ordered, {
  Set<String>? resolvable,
  int nowMs = 0,
}) {
  final order = <String>[];
  for (final raw in ordered) {
    final k = raw.trim().toLowerCase();
    if (k.isEmpty) return false;
    order.add(k);
  }
  if (order.length != order.toSet().length) return false;

  final wanted = order.toSet();
  if (resolvable != null) {
    final res = <String>{};
    for (final raw in resolvable) {
      final k = raw.trim().toLowerCase();
      if (k.isNotEmpty) res.add(k);
    }
    if (res.length != wanted.length || !res.containsAll(wanted)) return false;
  }

  // 原条目里「大小写原样」的映射：界面的路径来自曲库索引，大小写未必与歌单一致，
  // 落盘要保留歌单里的写法（否则「在文件夹中显示」拿到的路径就变了）。
  final original = <String, String>{};
  for (final t in p.tracks) {
    original.putIfAbsent(t.toLowerCase(), () => t);
  }
  final next = <String>[];
  for (final k in order) {
    final o = original[k];
    if (o == null) return false;
    next.add(o);
  }

  final slots = <int>[];
  for (var i = 0; i < p.tracks.length; i++) {
    if (wanted.contains(p.tracks[i].toLowerCase())) slots.add(i);
  }
  // 槽位数必须与传入条数相同：少了说明歌单里没有这首歌，多了说明有重复条目。
  if (slots.length != next.length) return false;

  var changed = false;
  for (var j = 0; j < slots.length; j++) {
    final i = slots[j];
    if (p.tracks[i] != next[j]) changed = true;
    p.tracks[i] = next[j];
  }
  if (changed && nowMs > 0) p.updatedAtMs = nowMs;
  return true;
}

/// 纯函数：把歌单的条目顺序恢复成 [previousOrder]（撤销排序，续61）。
///
/// 排序的撤销与移除不同：没有「一条」可插回原位，能回到原样的唯一办法是记住
/// **改动前整张表的顺序**。但整表覆盖有风险——如果排序之后用户又加/删过歌，
/// 盲目套用旧顺序会把新加的歌抹掉、把已删的歌塞回来。所以先核对「此刻的歌单
/// 与那段顺序是不是同一批条目」（忽略顺序与大小写，条数必须相同）：
/// - 对不上（条数不同 / 有任一条不在当前歌单里 / 旧顺序自身有重复）→ 返回
///   false、歌单一个字节都不改——宁可不撤，也不把歌单改成一份错的；
/// - 对得上 → 按 [previousOrder] 重排，但每条保留**当前**的写法（只改大小写的
///   重新定位不会被撤销倒回去），快照与其它字段不动；真的改了顺序才推
///   `updatedAtMs`；
/// - 顺序本来就一致 → 返回 true、不推 `updatedAtMs`（「已恢复原顺序」仍成立）。
bool restoreTracksOrder(
  LocalPlaylist p,
  List<String> previousOrder, {
  int nowMs = 0,
}) {
  if (previousOrder.length != p.tracks.length) return false;
  final current = <String, String>{};
  for (final t in p.tracks) {
    if (current.containsKey(t.toLowerCase())) return false; // 理论上有重复：保守拒绝
    current[t.toLowerCase()] = t;
  }
  final keys = <String>[];
  for (final raw in previousOrder) {
    final k = raw.trim().toLowerCase();
    if (k.isEmpty || !current.containsKey(k)) return false;
    keys.add(k);
  }
  if (keys.toSet().length != keys.length) return false;

  final next = <String>[for (final k in keys) current[k]!];
  var changed = false;
  for (var i = 0; i < next.length; i++) {
    if (next[i] != p.tracks[i]) {
      changed = true;
      break;
    }
  }
  if (changed) {
    p.tracks
      ..clear()
      ..addAll(next);
    if (nowMs > 0) p.updatedAtMs = nowMs;
  }
  return true;
}

/// 被删除歌单的「存根」：删掉前在列表里的下标 + 整张歌单对象（续62）。
///
/// 删除歌单只是把它从歌单列表里摘掉——曲目只是路径、磁盘上的音频文件从来没
/// 动过；要能「撤销删除」，就必须把摘掉的那一刻原样留住（原位置 + 原 id +
/// 原来的曲目 / 快照 / 时间戳），放回去还是同一张歌单。
class DeletedPlaylist {
  const DeletedPlaylist({required this.index, required this.playlist});

  /// 被摘掉前在列表里的下标（放回时按它回原位）。
  final int index;

  /// 被摘掉的那张歌单本身（同一对象，字段一个不少）。
  final LocalPlaylist playlist;
}

/// 纯函数：从歌单列表里按 id 摘掉一张，返回存根（原下标 + 整张歌单）（续62）。
///
/// 没有这张歌单 → 返回 null、列表不动。命中时只摘这一张，其余顺序不变。
DeletedPlaylist? detachPlaylist(List<LocalPlaylist> items, String id) {
  final i = items.indexWhere((p) => p.id == id);
  if (i < 0) return null;
  final p = items.removeAt(i);
  return DeletedPlaylist(index: i, playlist: p);
}

/// 纯函数：把 [detachPlaylist] 摘掉的歌单按原下标放回列表（续62）。
///
/// - 列表里已经有一张同 id 的歌单（比如已经撤回过一次）→ 返回 false、不动列表，
///   不造重复；
/// - 原下标夹到 `[0, 当前长度]`：删掉中间那张之后列表又变短了，就放到末尾，
///   至少不会因为越界抛错或悄悄丢歌单；
/// - 成功插入返回 true。
bool attachPlaylist(List<LocalPlaylist> items, DeletedPlaylist deleted) {
  if (items.any((p) => p.id == deleted.playlist.id)) return false;
  final at = deleted.index < 0
      ? 0
      : (deleted.index > items.length ? items.length : deleted.index);
  items.insert(at, deleted.playlist);
  return true;
}

/// 歌单名的清洗口径（续63）：trim 后为空回落「新建歌单」。
///
/// 与 `create` 用同一口径——空名不静默保留成空白标题，也不会因为改名把
/// 标题删成空串。纯函数，可 `dart run` 直接测。
String cleanPlaylistName(String raw) {
  final n = raw.trim();
  return n.isEmpty ? '新建歌单' : n;
}

/// 一次改名的「存根」：改名前后的名字 + 歌单 id（续63）。
///
/// 改名本身不丢任何数据，但「撤销改名」得知道改**回**什么、以及要撤的
/// 是不是「把名字改成现在这个」的那一次——两者都在这里。
class RenamedPlaylist {
  const RenamedPlaylist({
    required this.playlistId,
    required this.oldName,
    required this.newName,
  });

  /// 被改名的歌单 id（撤销时按它找回歌单）。
  final String playlistId;

  /// 改名前的名字（撤销时改回它）。
  final String oldName;

  /// 改成的名字（撤销时核对此刻名字是否仍是它——又改过就拒绝覆盖）。
  final String newName;
}

/// 纯函数：给歌单改名，成功返回存根；清洗后与原名相同 → null 一字节不改（续63）。
///
/// 名字先过 [cleanPlaylistName]（trim + 空名回落），所以「首尾多几个空格」
/// 不算改名：不会推 `updatedAtMs`，也不会给撤销提示。
RenamedPlaylist? renamePlaylist(LocalPlaylist p, String name, {int nowMs = 0}) {
  final n = cleanPlaylistName(name);
  if (n == p.name) return null;
  final old = p.name;
  p.name = n;
  if (nowMs > 0) p.updatedAtMs = nowMs;
  return RenamedPlaylist(playlistId: p.id, oldName: old, newName: n);
}

/// 纯函数：撤销改名——只有名字仍是 [rename] 改成的那个才改回原名（续63）。
///
/// - `p.name != rename.newName`（之后又改过名，或已经被别的入口改掉）→ false、
///   名字与 `updatedAtMs` 一个字节都不动；
/// - 对得上 → 改回 `rename.oldName`，`nowMs > 0` 时推 `updatedAtMs`，返回 true。
bool restorePlaylistName(LocalPlaylist p, RenamedPlaylist rename,
    {int nowMs = 0}) {
  if (p.name != rename.newName) return false;
  p.name = rename.oldName;
  if (nowMs > 0) p.updatedAtMs = nowMs;
  return true;
}

/// 一张刚新建歌单的「存根」（续65）：建好那一刻的 id / 名字 / 条数 / `updatedAtMs`。
///
/// 「撤销新建」= 把刚建好的整张歌单删掉。但只有歌单**还是刚建好时的样子**才能删：
/// 用户若已经给它改过名、加过歌、移除过、排过序、重新定位过（这些都会推
/// `updatedAtMs`，条数或名字也对不上），撤销就不该替用户把它连同后续改动一起删掉。
class CreatedPlaylist {
  const CreatedPlaylist({
    required this.playlistId,
    required this.name,
    required this.count,
    required this.updatedAtMs,
  });

  /// 新建歌单的 id（撤销时按它找回歌单）。
  final String playlistId;

  /// 建好时的名字（撤销时核对此刻名字是否仍是它）。
  final String name;

  /// 建好时的曲目条数（含新建时一起加进去的；撤销时核对条数是否仍是它）。
  final int count;

  /// 建好时的 `updatedAtMs`（任何改名 / 加歌 / 移除 / 排序 / 重新定位都会推它）。
  final int updatedAtMs;
}

/// 纯函数：给刚建好的歌单拍一张存根（续65），供「撤销新建」核对用。
CreatedPlaylist createdPlaylistOf(LocalPlaylist p) => CreatedPlaylist(
      playlistId: p.id,
      name: p.name,
      count: p.tracks.length,
      updatedAtMs: p.updatedAtMs,
    );

/// 「撤销新建」的结局（续65）。
///
/// [undone] 真删掉了；[changed] 歌单还在但已被改过（名字 / 条数 / `updatedAtMs`
/// 对不上）；[missing] 歌单已经不在了。后两种都不动歌单，由提示层明说没撤成。
enum CreateUndoOutcome { undone, changed, missing }

/// 纯函数：撤销新建歌单（续65）——只有歌单仍是 [created] 那一刻的样子才整张摘掉。
///
/// - 同 id 的歌单不在列表里 → [CreateUndoOutcome.missing]，列表不动；
/// - 名字、条数或 `updatedAtMs` 任一项对不上（期间改过名 / 加减过歌 / 排过序 /
///   重新定位过）→ [CreateUndoOutcome.changed]，列表不动（不覆盖后续改动）；
/// - 全部对得上 → 从列表摘掉，返回 [CreateUndoOutcome.undone]。
CreateUndoOutcome undoCreatedPlaylist(
    List<LocalPlaylist> items, CreatedPlaylist created) {
  final i = items.indexWhere((p) => p.id == created.playlistId);
  if (i < 0) return CreateUndoOutcome.missing;
  final p = items[i];
  if (p.name != created.name ||
      p.tracks.length != created.count ||
      p.updatedAtMs != created.updatedAtMs) {
    return CreateUndoOutcome.changed;
  }
  items.removeAt(i);
  return CreateUndoOutcome.undone;
}

/// 「撤销新建」之后，交给详情页识别的 id（续66）。
///
/// 只有真撤回（[CreateUndoOutcome.undone]）才记下被摘掉的那张歌单；其它结局
/// 一律清空——上一次的残留不该让别的页面误以为是自己的歌单被撤掉了。
String? nextUndoneCreateId(CreateUndoOutcome outcome, String playlistId) =>
    outcome == CreateUndoOutcome.undone ? playlistId : null;

/// 详情页发现歌单不在时，是否应当自动退回上一页（续66）。
///
/// 曲库页「新建歌单」建完就把详情页推了上来；点「撤销」时这张歌单被摘掉，
/// 详情页不该停在「这个歌单已被删除」的占位页，应当自己退回曲库页。只在
/// 「刚被撤销新建摘掉的正是本页这张」时才退；别处删除、深链打开一个不存在的
/// id 仍显示占位页。`playlistId` 为空时一律不退（`null == null` 不能误判）。
bool shouldLeaveMissingPlaylist(String? undoneCreateId, String playlistId) =>
    playlistId.isNotEmpty && undoneCreateId == playlistId;

/// 纯函数：挑出「当前解析不到」的条目（按原顺序、保留落盘时的大小写）。
///
/// 为什么需要有这一条：歌单里可以长期存着找不到文件的条目（外置盘没插、文件被
/// 移走），界面以前只报个数，用户既看不见是哪几首，也没有任何办法清掉它们——
/// 一个坏歌单会永远带着这些「影子条目」。要清理就得先能精确列出它们。
///
/// [resolves] 由调用方给（服务层用曲库索引判定），纯 Dart 层不碰 IO 才能自检。
List<String> unresolvedTracks(
  Iterable<String> tracks,
  bool Function(String path) resolves,
) {
  final out = <String>[];
  for (final path in tracks) {
    if (!resolves(path)) out.add(path);
  }
  return out;
}

/// 纯函数：取文件名（最后一个分隔符之后）；无分隔符或结尾是分隔符时返回原串。
///
/// 用于「失效条目」列表：一屏只有路径时，用户认不出是哪首歌，得先给名字。
String playlistFileName(String path) {
  final s = path.trim();
  if (s.isEmpty) return '';
  final i = s.lastIndexOf(RegExp(r'[\\/]'));
  if (i < 0 || i == s.length - 1) return s;
  return s.substring(i + 1);
}

/// 纯函数：取父目录（最后一个分隔符之前）；无分隔符返回空串。
///
/// 失效条目要告诉用户「它在哪个盘/文件夹」，否则光看文件名分不清是哪一张专辑。
String playlistParentDir(String path) {
  final s = path.trim();
  final i = s.lastIndexOf(RegExp(r'[\\/]'));
  if (i < 0) return '';
  if (i == 0) return s.substring(0, 1);
  // `C:\a\b.mp3` → `C:\a`；`/mnt/x/b.mp3` → `/mnt/x`
  return s.substring(0, i);
}

/// 纯函数：把「用户一次选中的一批文件」按文件名配给失效条目（批量重新定位）。
///
/// 只做**无歧义**匹配，宁可少配也不猜：
/// - 同名文件在 [picked] 里出现多次（不同目录都有 `01.flac`）→ 这一名不配；
/// - 同名条目在 [missing] 里出现多次（同一张专辑被拆成两处）→ 这几条不配；
/// - 选中的文件已经在歌单里别的条目上（[existing]）→ 不配，避免制造重复项。
/// - **扩展名不同**（`.flac` vs `.mp3`）→ 不配：同名不同格式几乎必然是另一份文件，
///   真换了格式就逐条指定，别让批量功能替用户猜。
///
/// 返回 `旧路径 → 新路径`，顺序与 [missing] 一致；调用方再逐条走
/// [replaceTrackPath]，这样「四条拒绝规则」仍然只有一处实现。
Map<String, String> matchRelinkTargets(
  List<String> missing,
  List<String> picked, {
  List<String> existing = const [],
}) {
  String nameOf(String p) => playlistFileName(p).trim().toLowerCase();
  String extOf(String p) {
    final n = playlistFileName(p).trim();
    final dot = n.lastIndexOf('.');
    return dot <= 0 ? '' : n.substring(dot).toLowerCase();
  }

  final byName = <String, List<String>>{};
  for (final p in picked) {
    final key = nameOf(p);
    if (key.isEmpty) continue;
    byName.putIfAbsent(key, () => <String>[]).add(p.trim());
  }
  final missingCount = <String, int>{};
  for (final p in missing) {
    final key = nameOf(p);
    if (key.isEmpty) continue;
    missingCount[key] = (missingCount[key] ?? 0) + 1;
  }
  final taken = <String>{
    for (final p in existing) p.trim().toLowerCase(),
  };
  final out = <String, String>{};
  for (final oldPath in missing) {
    final key = nameOf(oldPath);
    if (key.isEmpty || (missingCount[key] ?? 0) != 1) continue;
    final candidates = byName[key];
    if (candidates == null || candidates.length != 1) continue;
    final next = candidates.single;
    if (extOf(oldPath) != extOf(next)) continue;
    if (taken.contains(next.toLowerCase())) continue;
    out[oldPath] = next;
    taken.add(next.toLowerCase());
  }
  return out;
}

/// 纯函数：把某条路径改指向新路径（文件被移动/改名后的「重新定位」）。
///
/// 规则（任何一条不满足都返回 false，且**一个字节都不改**）：
/// - [oldPath] 必须存在于歌单（大小写不敏感，匹配第一条）；
/// - [newPath] trim 后不能为空；
/// - 新路径不能已经指向歌单里的**另一条**（否则会出现两条同指一首歌，播放队列
///   里就是重复项）。如果新路径就是旧条目本身（仅大小写不同），允许通过并保留新写法。
///
/// 顺序不变：替换发生在原槽位，用户排好的顺序不会因为修一条路径而重排。
bool replaceTrackPath(
  LocalPlaylist p,
  String oldPath,
  String newPath, {
  int nowMs = 0,
}) {
  final oldKey = oldPath.trim().toLowerCase();
  final next = newPath.trim();
  if (oldKey.isEmpty || next.isEmpty) return false;
  final nextKey = next.toLowerCase();

  var index = -1;
  for (var i = 0; i < p.tracks.length; i++) {
    if (p.tracks[i].toLowerCase() == oldKey) {
      index = i;
      break;
    }
  }
  if (index < 0) return false;

  for (var i = 0; i < p.tracks.length; i++) {
    if (i == index) continue;
    if (p.tracks[i].toLowerCase() == nextKey) return false;
  }

  if (p.tracks[index] == next) return false;
  final moved = p.snapshots.remove(oldKey);
  p.tracks[index] = next;
  if (moved != null) p.snapshots[nextKey] = moved;
  if (nowMs > 0) p.updatedAtMs = nowMs;
  return true;
}

/// 纯函数：写入一条快照（路径按小写做键；空快照直接忽略）。
void putSnapshot(LocalPlaylist p, String path, TrackSnapshot snapshot) {
  final k = path.trim().toLowerCase();
  if (k.isEmpty || snapshot.isEmpty) return;
  p.snapshots[k] = snapshot;
}

/// 纯函数：取某条路径的快照；没有就返回 null。
TrackSnapshot? snapshotOf(LocalPlaylist p, String path) =>
    p.snapshots[path.trim().toLowerCase()];

/// 纯函数：新文件大小与记录相差的百分比；没有记录或记录为 0 时返回 null。
///
/// 只做「要不要提醒」的判断，不做自动拒绝：重编码会让大小变化，用户该有最终决定权。
int? snapshotSizeDeltaPercent(TrackSnapshot? snapshot, int newSizeBytes) {
  final old = snapshot?.sizeBytes ?? 0;
  if (old <= 0 || newSizeBytes <= 0) return null;
  final diff = (newSizeBytes - old).abs();
  return (diff * 100 / old).round();
}

/// 纯函数：把一批**已经应用过**的重新定位撤回（新路径 → 旧路径）。
///
/// 参数形状与「配对」一致（旧 → 新），内部逐条反过来调 [replaceTrackPath]：
/// 因此撤回也遵守同样的四条拒绝规则（目标已被别的条目占用、旧路径不在了等）。
/// 逐条尽力，返回真的撤回的条数——批量操作里有一条撤不回来，不该拖累其余。
///
/// 用途：用户点了「应用 N 条」之后发现配错专辑，能一键回到操作前。
int revertRelink(
  LocalPlaylist p,
  Map<String, String> appliedOldToNew, {
  int nowMs = 0,
}) =>
    revertRelinkDetailed(p, appliedOldToNew, nowMs: nowMs).length;

/// 纯函数：与 [revertRelink] 同一套规则，但**带回真的撤回的旧路径**（按入参顺序）。
///
/// 续57：失效清单撤销后要按原位置把行**逐条回填**——只知道「撤回了 3 条」
/// 没法知道该把哪 3 行放回去。
List<String> revertRelinkDetailed(
  LocalPlaylist p,
  Map<String, String> appliedOldToNew, {
  int nowMs = 0,
}) {
  final restored = <String>[];
  for (final e in appliedOldToNew.entries) {
    if (replaceTrackPath(p, e.value, e.key, nowMs: nowMs)) restored.add(e.key);
  }
  return restored;
}

/// 纯函数：给歌单里「能解析到、但还没有快照」的条目补记（续51）。
///
/// 为什么需要：续50 的快照只在「加入歌单那一刻」写。schema 1 时代存下来的歌单
/// （以及从 m3u 导入后又被重扫过的条目）没有基线，重新定位时就看不出新旧差多少。
/// 这里用当时的曲库记录补一份——虽然晚于加入时刻，但比没有强。
///
/// 规则：
/// - 已有快照的**不覆盖**（用户可能已经按自己的判断重定位过，基线该保留最早的）；
/// - [lookup] 返回 null（文件不在 / 曲库还没扫完）就跳过，留给下次调用，不写空快照；
/// - **不动 `updatedAtMs`**：这是元数据维护，不该让歌单在列表里跳到最前面；
/// - 幂等：没有可补的条目时返回 0，调用方据此决定要不要落盘。
int backfillSnapshots(
    LocalPlaylist p, TrackSnapshot? Function(String path) lookup) {
  var added = 0;
  for (final raw in p.tracks) {
    if (snapshotOf(p, raw) != null) continue;
    final s = lookup(raw);
    if (s == null || s.isEmpty) continue;
    putSnapshot(p, raw, s);
    added++;
  }
  return added;
}

/// 纯函数：生成一个不重复的 id。
///
/// 用「毫秒时间戳 + 自增序号」的 36 进制：同一毫秒内连建多个也不会撞，
/// 且不依赖随机数（便于自检复现）。
String newPlaylistId(int nowMs, int seq) =>
    'p${nowMs.toRadixString(36)}${seq.toRadixString(36)}';

// ---------------------------------------------------------------- 歌单封面（续81）

/// 歌单自定义封面所在子目录（相对 `library/`）。
const kPlaylistCoverDirName = 'playlist_covers';

/// 单张封面上限：20 MB（超过就拒绝，避免把数据目录吃满 / 解码卡顿）。
const kPlaylistCoverMaxBytes = 20 * 1024 * 1024;

/// 允许的封面扩展名（小写，无点）。Flutter 的 `Image.file` 对这三种最稳。
const kPlaylistCoverExtensions = <String>{'png', 'jpg', 'jpeg', 'webp'};

/// 设置 / 清除自定义封面的结果分类（纯数据层，不依赖 Flutter）。
enum PlaylistCoverIssue {
  none,
  emptyPath,
  unsupportedFormat,
  missingSource,
  emptyFile,
  tooLarge,
  copyFailed,
  playlistMissing,
}

/// 给界面看的一句话结果文案（testable，两个入口共用，避免文案跑偏）。
String playlistCoverIssueMessage(PlaylistCoverIssue issue) {
  switch (issue) {
    case PlaylistCoverIssue.none:
      return '已设置歌单封面';
    case PlaylistCoverIssue.emptyPath:
      return '没有选择图片';
    case PlaylistCoverIssue.unsupportedFormat:
      return '封面仅支持 PNG、JPG、WebP 图片';
    case PlaylistCoverIssue.missingSource:
      return '找不到这张图片';
    case PlaylistCoverIssue.emptyFile:
      return '这张图片是空文件，换一张试试';
    case PlaylistCoverIssue.tooLarge:
      return '图片超过 20 MB，换一张小一点的吧';
    case PlaylistCoverIssue.copyFailed:
      return '封面保存失败，请检查磁盘空间后重试';
    case PlaylistCoverIssue.playlistMissing:
      return '歌单已经不在了';
  }
}

/// 解析歌单实际展示的封面：有自定义封面用自定义，否则回退到首曲封面。
String resolvePlaylistCover(String customCover, String firstTrackCover) {
  final c = customCover.trim();
  if (c.isNotEmpty) return c;
  return firstTrackCover.trim();
}

/// 设置 / 清除自定义封面的纯规则。
///
/// 返回 true 表示真的改了（路径不同）；返回 false 表示无变化（不推
/// `updatedAtMs`、服务不落盘不通知）。空串即清除，回退到首曲封面。
bool setPlaylistCover(LocalPlaylist p, String path, {int nowMs = 0}) {
  final next = path.trim();
  if (p.coverPath == next) return false;
  p.coverPath = next;
  if (nowMs > 0) p.updatedAtMs = nowMs;
  return true;
}

/// 封面校验纯函数：扩展名 → 存在 → 空文件 → 体积上限。
PlaylistCoverIssue validatePlaylistCoverSource(
  String sourcePath, {
  required bool exists,
  required int sizeBytes,
}) {
  final path = sourcePath.trim();
  if (path.isEmpty) return PlaylistCoverIssue.emptyPath;
  final lower = path.toLowerCase();
  final dot = lower.lastIndexOf('.');
  final ext = dot < 0 ? '' : lower.substring(dot + 1);
  if (!kPlaylistCoverExtensions.contains(ext)) {
    return PlaylistCoverIssue.unsupportedFormat;
  }
  if (!exists) return PlaylistCoverIssue.missingSource;
  if (sizeBytes <= 0) return PlaylistCoverIssue.emptyFile;
  if (sizeBytes > kPlaylistCoverMaxBytes) return PlaylistCoverIssue.tooLarge;
  return PlaylistCoverIssue.none;
}

/// 由歌单 id 生成安全的封面文件名前缀（只保留 `[A-Za-z0-9_-]`）。
///
/// id 来自本地生成（`p<36进制>`），但 JSON 可能被手改 / 迁移；把斜杠与点
/// 一律换成下划线并加固定前缀，避免 `../x` 这类 id 把文件写到封面目录外。
String playlistCoverFileBase(String playlistId) {
  final raw = playlistId.trim();
  if (raw.isEmpty) return 'pl_empty';
  final b = StringBuffer('pl_');
  for (final c in raw.codeUnits) {
    final safe = (c >= 48 && c <= 57) ||
        (c >= 65 && c <= 90) ||
        (c >= 97 && c <= 122) ||
        c == 45 ||
        c == 95;
    b.writeCharCode(safe ? c : 95);
  }
  return b.toString();
}

/// 封面目录路径：`<library 数据目录>/playlist_covers`。
String playlistCoverDirPath(String dataDir) => _join(dataDir, kPlaylistCoverDirName);

/// 生成一个带时间戳的封面目标路径（每次更换都是新文件名）。
///
/// 不用固定 `<id>.img`：`Image.file` 的缓存键只看路径，同名覆盖可能继续显示
/// 旧图；新文件名 + 删除旧文件更稳，也方便清理孤儿文件。
String playlistCoverTargetPath({
  required String dataDir,
  required String playlistId,
  required int stampMicros,
}) =>
    _join(playlistCoverDirPath(dataDir), '${playlistCoverFileBase(playlistId)}_$stampMicros.img');

/// 安装封面：校验 → 原子写入 `library/playlist_covers/`，返回新路径或失败原因。
///
/// 只复制一份到数据目录，原图之后移动 / 删除不影响歌单封面；失败时清理临时
/// 文件，不留下半截文件。
Future<PlaylistCoverInstallResult> installPlaylistCover({
  required String playlistId,
  required String sourcePath,
  required String dataDir,
  int? stampMicros,
}) async {
  final src = sourcePath.trim();
  var exists = false;
  var size = 0;
  if (src.isNotEmpty) {
    try {
      final f = File(src);
      exists = await f.exists();
      if (exists) size = await f.length();
    } catch (_) {}
  }
  final issue = validatePlaylistCoverSource(src, exists: exists, sizeBytes: size);
  if (issue != PlaylistCoverIssue.none) {
    return PlaylistCoverInstallResult(issue: issue, path: '');
  }
  final stamp = stampMicros ?? DateTime.now().microsecondsSinceEpoch;
  final dir = Directory(playlistCoverDirPath(dataDir));
  final targetPath = playlistCoverTargetPath(
    dataDir: dataDir,
    playlistId: playlistId,
    stampMicros: stamp,
  );
  final tmp = File('$targetPath.tmp');
  final target = File(targetPath);
  try {
    if (!await dir.exists()) await dir.create(recursive: true);
    final bytes = await File(src).readAsBytes();
    await tmp.writeAsBytes(bytes, flush: true);
    if (await target.exists()) await target.delete();
    await tmp.rename(target.path);
    return PlaylistCoverInstallResult(issue: PlaylistCoverIssue.none, path: target.path);
  } catch (_) {
    try {
      if (await tmp.exists()) await tmp.delete();
    } catch (_) {}
    return PlaylistCoverInstallResult(issue: PlaylistCoverIssue.copyFailed, path: '');
  }
}

/// 删除一张位于封面目录内的封面文件；目录外路径一律拒绝（不碰用户原图）。
Future<bool> removePlaylistCoverFile(String path, {required String dataDir}) async {
  final p = path.trim();
  if (p.isEmpty) return false;
  final dir = playlistCoverDirPath(dataDir);
  final parent = File(p).parent.path;
  if (parent.toLowerCase() != dir.toLowerCase()) return false;
  try {
    final f = File(p);
    if (!await f.exists()) return false;
    await f.delete();
    return true;
  } catch (_) {
    return false;
  }
}

/// 清理封面目录里不再被任何歌单引用的 `.img` 与遗留 `.tmp`（启动时调用）。
///
/// 只动 `playlist_covers` 目录里的文件；返回删掉的文件名（排序，便于测试）。
Future<List<String>> pruneOrphanPlaylistCovers({
  required String dataDir,
  required Iterable<String> referencedPaths,
}) async {
  final dir = Directory(playlistCoverDirPath(dataDir));
  if (!await dir.exists()) return const <String>[];
  final keep = <String>{};
  for (final raw in referencedPaths) {
    final p = raw.trim();
    if (p.isEmpty) continue;
    if (File(p).parent.path.toLowerCase() == dir.path.toLowerCase()) {
      keep.add(_baseName(p).toLowerCase());
    }
  }
  final deleted = <String>[];
  try {
    await for (final e in dir.list()) {
      if (e is! File) continue;
      final name = _baseName(e.path);
      final lower = name.toLowerCase();
      final isTmp = lower.endsWith('.tmp');
      final isImg = lower.endsWith('.img');
      if (!isTmp && !(isImg && !keep.contains(lower))) continue;
      try {
        await e.delete();
        deleted.add(name);
      } catch (_) {}
    }
  } catch (_) {}
  deleted.sort();
  return deleted;
}

String _baseName(String path) {
  final i = path.lastIndexOf(RegExp(r'[\\/]'));
  return i < 0 ? path : path.substring(i + 1);
}

/// 封面安装结果：`none` + 非空 `path` 才算成功。
class PlaylistCoverInstallResult {
  const PlaylistCoverInstallResult({required this.issue, required this.path});

  final PlaylistCoverIssue issue;
  final String path;

  bool get ok => issue == PlaylistCoverIssue.none && path.isNotEmpty;
}

String _join(String a, String b) {
  final sep = Platform.pathSeparator;
  if (a.endsWith(sep) || a.endsWith('/')) return '$a$b';
  return '$a$sep$b';
}
