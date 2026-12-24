/// 本地歌单服务：把 [LocalPlaylistFile] 的纯数据能力接到 Flutter 状态层。
///
/// 口径（S1.4）：
/// - 歌单属于**主体**，不 import 任何在线源；插件缺席、断网时照常增删改。
/// - 只存路径，曲目元数据每次从 [LibraryService] 现取；文件暂时不在（外置盘没插）
///   时**保留条目不清除**，只是这一首不进播放队列，重新插上盘就自动回来。
/// - 所有写操作立刻落盘（原子改名），不做「退出时统一保存」——崩溃丢一个歌单
///   比少一条记录更让人恼火。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'library_service.dart';
import 'local_playlist.dart' as model;
import 'local_track.dart';
import 'm3u.dart';

/// 导入结果：给界面一句能说清楚的话用。
class M3uImportResult {
  const M3uImportResult({
    required this.playlist,
    required this.total,
    required this.skipped,
  });

  /// 新建出来的歌单；一条都没导入时为 null。
  final model.LocalPlaylist? playlist;
  final int total;
  final int skipped;
}

class LocalPlaylistService extends ChangeNotifier {
  LocalPlaylistService._();

  static final LocalPlaylistService instance = LocalPlaylistService._();

  final List<model.LocalPlaylist> _items = <model.LocalPlaylist>[];
  bool _loaded = false;
  int _seq = 0;

  bool get loaded => _loaded;
  int _loadSeq = 0;

  /// 下拉刷新：重新读取磁盘上的歌单数据；成功才整体替换，失败保留旧数据。
  Future<void> reload() async {
    final seq = ++_loadSeq;
    final data = await _file.load();
    if (seq != _loadSeq) return;
    _items
      ..clear()
      ..addAll(data);
    _loaded = true;
    if (LibraryService.instance.loaded) {
      await backfillSnapshots();
    }
    notifyListeners();
  }

  /// 全部歌单（最近更新的排前面：用户刚加完歌就想看到它）。
  List<model.LocalPlaylist> get playlists {
    final list = List<model.LocalPlaylist>.from(_items);
    list.sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));
    return list;
  }

  model.LocalPlaylistFile get _file =>
      model.LocalPlaylistFile(LibraryService.instance.dir);

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    final data = await _file.load();
    _items
      ..clear()
      ..addAll(data);
    // 续81：启动时清掉不再被任何歌单引用的封面文件（删除歌单后留下的孤儿）。
    try {
      await model.pruneOrphanPlaylistCovers(
        dataDir: LibraryService.instance.dir,
        referencedPaths: [for (final p in _items) p.coverPath],
      );
    } catch (_) {}
    notifyListeners();
    // 续51：先试一次补记。曲库常常还没加载完（歌单页可以单独打开），
    // 这时 trackOf 全是 null，函数会原样返回 0；曲库页 boot 完会再调一次。
    if (LibraryService.instance.loaded) {
      await backfillSnapshots();
    }
  }

  /// 撤回一批刚应用的重新定位（「撤销」按钮）。返回真的撤回的条数。
  ///
  /// `appliedOldToNew` 只应包含**真正改成功**的那些（`relinkTracks` 的返回值筛出来），
  /// 否则会把没动过的条目反向改坏。逐条走同一条 `replaceTrackPath`，只落盘一次。
  Future<int> undoRelink(
          String id, Map<String, String> appliedOldToNew) async =>
      (await undoRelinkDetailed(id, appliedOldToNew)).length;

  /// 与 [undoRelink] 同一套规则，但**带回真的撤回的旧路径**（续57）。
  ///
  /// 失效清单撤销后要按原位置逐条回填，只知道条数不够；其余调用方仍可用
  /// [undoRelink] 拿条数。空映射、歌单不在：直接返回空表，一次 IO 都不做。
  Future<List<String>> undoRelinkDetailed(
      String id, Map<String, String> appliedOldToNew) async {
    final p = byId(id);
    if (p == null || appliedOldToNew.isEmpty) return const <String>[];
    final restored = model.revertRelinkDetailed(p, appliedOldToNew,
        nowMs: DateTime.now().millisecondsSinceEpoch);
    if (restored.isNotEmpty) await _persist();
    return restored;
  }

  /// 给存量条目补记「加入时快照」（续51）。
  ///
  /// schema 1 升级上来的歌单没有 `snapshots`，重新定位时就没有可对照的基线。
  /// 曲库扫完之后调一次：能解析到的条目补上当前的大小/时长/标题，找不到文件的
  /// 保持空白（它们本来就要走「重新定位」，不能拿别的文件糊上去当基线）。
  ///
  /// 幂等，无需节流：没有可补的条目就直接返回 0、不落盘、不通知。
  Future<int> backfillSnapshots() async {
    final lib = LibraryService.instance;
    var added = 0;
    for (final p in _items) {
      added += model.backfillSnapshots(p, (path) {
        final t = lib.trackOf(path);
        if (t == null) return null;
        return model.TrackSnapshot(
          sizeBytes: t.sizeBytes,
          durationMs: t.durationMs,
          title: t.title,
        );
      });
    }
    if (added > 0) await _persist();
    return added;
  }

  model.LocalPlaylist? byId(String id) {
    for (final p in _items) {
      if (p.id == id) return p;
    }
    return null;
  }

  /// 某个歌单里**当前可播放**的曲目（按歌单顺序，跳过找不到文件的条目）。
  List<LocalTrack> tracksOf(model.LocalPlaylist p) {
    final lib = LibraryService.instance;
    final out = <LocalTrack>[];
    for (final path in p.tracks) {
      final t = lib.trackOf(path);
      if (t != null) out.add(t);
    }
    return out;
  }

  /// 找不到文件的条目数（外置盘未挂载 / 用户删了文件）。界面据实提示，不静默吞。
  ///
  /// 与 [missingPathsOf] 同一来源：个数与「逐条查看」的清单必须永远一致，
  /// 否则会出现「页面说 3 首、点进去只有 2 首」这种没法解释的偏差。
  int missingOf(model.LocalPlaylist p) => missingPathsOf(p).length;

  /// 具体是哪几条找不到文件（按歌单顺序、保留原写法）。
  ///
  /// 界面用它把「N 首暂不可用」变成可逐条查看、可一次清掉的清单；顺序与歌单一致，
  /// 清理时按路径匹配（[removeTracks]），不受下标在删除过程中前移的影响。
  List<String> missingPathsOf(model.LocalPlaylist p) {
    final lib = LibraryService.instance;
    return model.unresolvedTracks(
        p.tracks, (path) => lib.trackOf(path) != null);
  }

  Future<model.LocalPlaylist> create(String name,
      {Iterable<String> tracks = const []}) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final p = model.LocalPlaylist(
      id: model.newPlaylistId(now, _seq++),
      name: _cleanName(name),
      createdAtMs: now,
      updatedAtMs: now,
    );
    model.addTracksTo(p, tracks, nowMs: now);
    _captureSnapshots(p, tracks);
    _items.add(p);
    await _persist();
    return p;
  }

  /// 新建歌单，并带回「新建存根」（续65），供「撤销新建」核对后整张删掉。
  ///
  /// 与 [create] 走同一条创建路径（名字同样经 [model.cleanPlaylistName] 清洗、
  /// [tracks] 同样去重后加入并记快照）；返回的存根记下此刻的 id / 名字 / 条数
  /// （含一起加进去的）/ `updatedAtMs`。
  Future<model.CreatedPlaylist> createDetailed(String name,
      {Iterable<String> tracks = const []}) async {
    final p = await create(name, tracks: tracks);
    return model.createdPlaylistOf(p);
  }

  /// 撤销新建（续65）：歌单仍是刚建好时的样子才整张删掉。
  ///
  /// 只有 [model.CreateUndoOutcome.undone] 才落盘；`changed`（期间改过名 / 加过歌 /
  /// 移除过 / 排过序 / 重新定位过）或 `missing`（已经不在了）→ 不落盘不通知，
  /// 由提示层明说没撤成。磁盘上的音频文件从头到尾不归歌单管，不会动到。
  ///
  /// 续66：同时记下 [undoneCreateId]（真撤回才记，其它结局清空），供曲库页
  /// 「新建歌单」推上来的详情页认出自己是被撤销新建的那张、自动退回。
  Future<model.CreateUndoOutcome> undoCreated(
      model.CreatedPlaylist created) async {
    final out = model.undoCreatedPlaylist(_items, created);
    _undoneCreateId = model.nextUndoneCreateId(out, created.playlistId);
    if (out == model.CreateUndoOutcome.undone) await _persist();
    return out;
  }

  /// 刚被「撤销新建」摘掉的歌单 id（续66）；没有 / 已清空时为 null。
  String? _undoneCreateId;
  String? get undoneCreateId => _undoneCreateId;

  Future<void> rename(String id, String name) async {
    await renameDetailed(id, name);
  }

  /// 歌单改名，并带回「改名存根」（原名 → 新名），供「撤销改名」（续63）。
  ///
  /// 返回 null = 歌单不在 / 清洗后与原名相同（不落盘、不通知）；
  /// 成功时落盘并返回存根（撤销时按 newName 核对、改回 oldName）。
  Future<model.RenamedPlaylist?> renameDetailed(String id, String name) async {
    final p = byId(id);
    if (p == null) return null;
    final r = model.renamePlaylist(p, name,
        nowMs: DateTime.now().millisecondsSinceEpoch);
    if (r == null) return null;
    await _persist();
    return r;
  }

  /// 撤销改名（续63）：只有名字仍是当时改成的那个才改回原名。
  ///
  /// 歌单不在 / 名字之后又改过 → false、不落盘不通知；成功落盘并返回 true。
  Future<bool> restoreRenamed(model.RenamedPlaylist rename) async {
    final p = byId(rename.playlistId);
    if (p == null) return false;
    final ok = model.restorePlaylistName(p, rename,
        nowMs: DateTime.now().millisecondsSinceEpoch);
    if (!ok) return false;
    await _persist();
    return true;
  }

  /// 给歌单设置自定义封面（续81）：校验图片 → 复制进数据目录 → 落盘。
  ///
  /// 成功后替换旧封面（若旧封面也在封面目录内则删掉旧文件），原图不会被改动；
  /// 失败时歌单与旧封面保持原样。调用方用 `result.issue` 映射提示文案
  /// （[model.playlistCoverIssueMessage]）。
  Future<model.PlaylistCoverInstallResult> setCoverFromFile(
      String id, String sourcePath) async {
    final p = byId(id);
    if (p == null) {
      return const model.PlaylistCoverInstallResult(
          issue: model.PlaylistCoverIssue.playlistMissing, path: '');
    }
    final old = p.coverPath.trim();
    final dataDir = LibraryService.instance.dir;
    final r = await model.installPlaylistCover(
      playlistId: id,
      sourcePath: sourcePath,
      dataDir: dataDir,
    );
    if (!r.ok) return r;
    final now = DateTime.now().millisecondsSinceEpoch;
    model.setPlaylistCover(p, r.path, nowMs: now);
    // 同一路径重复设置（理论上不会，目标名带时间戳）也要刷新排序时间。
    p.updatedAtMs = now;
    await _persist();
    if (old.isNotEmpty && old != r.path) {
      await model.removePlaylistCoverFile(old, dataDir: dataDir);
    }
    return r;
  }

  /// 清除自定义封面（续81）：回退到首曲封面，并删除数据目录里的旧封面文件。
  ///
  /// 歌单不在 / 本来就没有自定义封面 → false，不落盘不通知。
  Future<bool> clearCover(String id) async {
    final p = byId(id);
    if (p == null) return false;
    final old = p.coverPath.trim();
    if (old.isEmpty) return false;
    model.setPlaylistCover(p, '', nowMs: DateTime.now().millisecondsSinceEpoch);
    await model.removePlaylistCoverFile(old,
        dataDir: LibraryService.instance.dir);
    await _persist();
    return true;
  }

  Future<void> delete(String id) async {
    await deleteDetailed(id);
  }

  /// 删除歌单，并带回「存根」（删除前下标 + 整张歌单），供「撤销删除」放回（续62）。
  ///
  /// 返回 null = 没有这张歌单（不落盘、不通知）。歌单里存的只是路径，磁盘上的
  /// 音频文件从头到尾都没动过——撤销放回后原样可用。
  Future<model.DeletedPlaylist?> deleteDetailed(String id) async {
    final d = model.detachPlaylist(_items, id);
    if (d == null) return null;
    await _persist();
    return d;
  }

  /// 撤销删除：把 [deleteDetailed] 带回的存根按**原位置**放回（续62）。
  ///
  /// 返回是否真的恢复了：列表里已有同 id 的歌单（比如已经撤回过一次）→ false、
  /// 不落盘不通知；成功 → 插回原下标（越界夹到末尾）、落盘并返回 true。
  Future<bool> restoreDeleted(model.DeletedPlaylist deleted) async {
    final ok = model.attachPlaylist(_items, deleted);
    if (!ok) return false;
    await _persist();
    return true;
  }

  /// 加歌，返回实际新增的路径（按加入顺序、`trim` 后的写法），供「撤销添加」（续64）。
  ///
  /// 歌单不在或一条都没新增 → 返回空表、不落盘不通知；有新增才为**新增的那几条**
  /// 记「加入时快照」（续50：已有快照不覆盖——记录的是最初加入那一刻，不该被后来
  /// 重扫改掉）并落盘。
  Future<List<String>> addTracksDetailed(
      String id, Iterable<String> paths) async {
    final p = byId(id);
    if (p == null) return const [];
    final added = model.addTracksDetailed(p, paths,
        nowMs: DateTime.now().millisecondsSinceEpoch);
    if (added.isNotEmpty) {
      _captureSnapshots(p, added);
      await _persist();
    }
    return added;
  }

  /// 加歌，返回实际新增数（已存在的自动跳过）。
  Future<int> addTracks(String id, Iterable<String> paths) async =>
      (await addTracksDetailed(id, paths)).length;

  /// 给还没有快照的条目补记（已有则不覆盖）。只记大小/时长/标题，够判别同一首。
  void _captureSnapshots(model.LocalPlaylist p, Iterable<String> paths) {
    final lib = LibraryService.instance;
    for (final raw in paths) {
      final path = raw.trim();
      if (path.isEmpty) continue;
      if (model.snapshotOf(p, path) != null) continue;
      final t = lib.trackOf(path);
      if (t == null) continue;
      model.putSnapshot(
        p,
        path,
        model.TrackSnapshot(
          sizeBytes: t.sizeBytes,
          durationMs: t.durationMs,
          title: t.title,
        ),
      );
    }
  }

  Future<bool> removeTrackAt(String id, int index) async =>
      (await removeTrackAtDetailed(id, index)) != null;

  /// 与 [removeTrackAt] 同一次实现，但**带回被移走的那一条**（续60）。
  ///
  /// 歌单页的单条「从歌单移除 → 撤销」靠它拿回原下标 + 快照，再交
  /// [restoreRemovedTracks] 按原位置放回；歌单不在 / 越界返回 null、不落盘。
  Future<model.RemovedTrack?> removeTrackAtDetailed(
      String id, int index) async {
    final p = byId(id);
    if (p == null) return null;
    final removed = model.removeTrackAtDetailed(p, index,
        nowMs: DateTime.now().millisecondsSinceEpoch);
    if (removed != null) await _persist();
    return removed;
  }

  Future<bool> moveTrack(String id, int from, int to) async {
    final p = byId(id);
    if (p == null) return false;
    final ok = model.moveTrack(p, from, to,
        nowMs: DateTime.now().millisecondsSinceEpoch);
    if (ok) await _persist();
    return ok;
  }

  /// 批量移除（多选后用）。返回实际移除条数。
  Future<int> removeTracks(String id, Iterable<String> paths) async =>
      (await removeTracksDetailed(id, paths)).length;

  /// 与 [removeTracks] 同一次实现，但**带回撤销清理需要的原下标 + 快照**（续59）。
  ///
  /// 失效清单「清理 → 撤销」靠它把条目按原位置放回去；空表 = 歌单不在 / 一条都
  /// 没匹配到（不落盘）。其余调用方仍可用 [removeTracks] 只拿条数。
  Future<List<model.RemovedTrack>> removeTracksDetailed(
      String id, Iterable<String> paths) async {
    final p = byId(id);
    if (p == null) return const <model.RemovedTrack>[];
    final removed = model.removePathsDetailed(p, paths,
        nowMs: DateTime.now().millisecondsSinceEpoch);
    if (removed.isNotEmpty) await _persist();
    return removed;
  }

  /// 撤销清理：把刚被 [removeTracksDetailed] 移走的一批条目按**原位置**放回（续59）。
  ///
  /// 返回真的恢复回去的路径（按插入顺序）；空表 = 一条都没恢复（比如它们已经
  /// 回到歌单里了），不落盘、不通知。
  Future<List<String>> restoreRemovedTracks(
      String id, List<model.RemovedTrack> removed) async {
    final p = byId(id);
    if (p == null || removed.isEmpty) return const <String>[];
    final restored = model.restoreRemoved(p, removed,
        nowMs: DateTime.now().millisecondsSinceEpoch);
    if (restored.isNotEmpty) await _persist();
    return restored;
  }

  /// 把一条失效路径改指向新位置（「重新定位」）。返回是否真的改了。
  ///
  /// 只改歌单里的那一条，顺序与其它条目都不动；新路径已指向别的条目时拒绝，
  /// 避免歌单里出现两条同名同曲的重复项。
  Future<bool> relinkTrack(String id, String oldPath, String newPath) async {
    final p = byId(id);
    if (p == null) return false;
    final ok = model.replaceTrackPath(p, oldPath, newPath,
        nowMs: DateTime.now().millisecondsSinceEpoch);
    if (ok) await _persist();
    return ok;
  }

  /// 一次修多条（「批量重新定位」）。返回真正改掉的旧路径。
  ///
  /// 配对由纯函数 `matchRelinkTargets` 做（无歧义才配），这里只负责逐条套用
  /// `replaceTrackPath` 并**只落盘一次**——批量修 30 条不该写 30 次文件。
  Future<List<String>> relinkTracks(
      String id, Map<String, String> pairs) async {
    final p = byId(id);
    if (p == null || pairs.isEmpty) return const <String>[];
    final now = DateTime.now().millisecondsSinceEpoch;
    final fixed = <String>[];
    for (final e in pairs.entries) {
      if (model.replaceTrackPath(p, e.key, e.value, nowMs: now)) {
        fixed.add(e.key);
      }
    }
    if (fixed.isNotEmpty) await _persist();
    return fixed;
  }

  /// 按界面可见顺序重排（拖拽落点后调用）。找不到文件的条目位置保持不变。
  Future<bool> reorderVisible(String id, List<String> orderedPaths) async {
    final p = byId(id);
    if (p == null) return false;
    // 以「此刻真的能解析出来的曲目」为准做校验：界面上少传/多传一首都会被拒，
    // 不会把歌单顺序改坏。
    final resolvable = <String>{
      for (final t in tracksOf(p)) t.path.toLowerCase(),
    };
    final ok = model.applyVisibleOrder(p, orderedPaths,
        resolvable: resolvable, nowMs: DateTime.now().millisecondsSinceEpoch);
    if (ok) await _persist();
    return ok;
  }

  /// 撤销排序：把条目顺序恢复成 [previousOrder]（改动前记下的整表顺序，续61）。
  ///
  /// 返回是否恢复成功：歌单不在、或排序之后歌单里的歌又变了（不再是同一批条目）
  /// 返回 false 且不落盘；成功时只有顺序真的变了才落盘（本来就已经是那个顺序
  /// 也返回 true，不写文件）。
  Future<bool> restoreTracksOrder(String id, List<String> previousOrder) async {
    final p = byId(id);
    if (p == null) return false;
    final before = List<String>.from(p.tracks);
    final ok = model.restoreTracksOrder(p, previousOrder,
        nowMs: DateTime.now().millisecondsSinceEpoch);
    if (!ok) return false;
    var changed = before.length != p.tracks.length;
    if (!changed) {
      for (var i = 0; i < before.length; i++) {
        if (before[i] != p.tracks[i]) {
          changed = true;
          break;
        }
      }
    }
    if (changed) await _persist();
    return true;
  }

  String _cleanName(String raw) => model.cleanPlaylistName(raw);

  // ------------------------------------------------------------ M3U 互通（S1.4.2）

  /// 导出成 `.m3u8`（UTF-8）。**不可用的条目也照样写**——它们只是文件暂时不在，
  /// 导出时丢掉等于替用户删歌；写作时按路径补一条只含路径的行。
  ///
  /// 返回写入的条目数；歌单不存在或写盘失败抛异常给调用方处理。
  Future<int> exportM3u(String id, String filePath) async {
    final p = byId(id);
    if (p == null) return 0;
    final lib = LibraryService.instance;
    final list = <LocalTrack>[];
    for (final path in p.tracks) {
      final t = lib.trackOf(path);
      list.add(t ?? LocalTrack(path: path, title: _fileNameOf(path)));
    }
    await File(filePath).writeAsString(buildM3u(list), flush: true);
    return list.length;
  }

  /// 从 `.m3u/.m3u8` 新建一个歌单。
  ///
  /// **只收当前曲库里认得的文件**：歌单播放走 `trackOf`，收进来一批曲库外的路径
  /// 会全部显示「暂不可用」，比直接说「跳过」更让人困惑。跳过的数量回传给界面，
  /// 让用户知道该不该先把目录加进扫描根。
  Future<M3uImportResult> importM3u(String filePath) async {
    final f = File(filePath);
    final text = utf8.decode(await f.readAsBytes(), allowMalformed: true);
    final entries = parseM3u(text, baseDir: f.parent.path);
    final lib = LibraryService.instance;
    final keep = <String>[];
    var skipped = 0;
    for (final e in entries) {
      if (lib.trackOf(e.path) != null) {
        keep.add(e.path);
      } else {
        skipped++;
      }
    }
    if (keep.isEmpty) {
      return M3uImportResult(
          playlist: null, total: entries.length, skipped: skipped);
    }
    final base = _baseNameOf(filePath);
    final p = await create(_uniqueName(base), tracks: keep);
    return M3uImportResult(
        playlist: p, total: entries.length, skipped: skipped);
  }

  /// 同名歌单已存在时补「（2）」——导入两次不应该得到两个一模一样的名字。
  String _uniqueName(String base) {
    final names = _items.map((e) => e.name).toSet();
    if (!names.contains(base)) return base;
    for (var i = 2; i < 1000; i++) {
      final n = '$base | $i';
      if (!names.contains(n)) return n;
    }
    return '$base | ${DateTime.now().millisecondsSinceEpoch}';
  }

  String _baseNameOf(String path) {
    final i = path.lastIndexOf(RegExp(r'[\\/]'));
    final name = i < 0 ? path : path.substring(i + 1);
    final dot = name.lastIndexOf('.');
    return dot <= 0 ? name : name.substring(0, dot);
  }

  String _fileNameOf(String path) => _baseNameOf(path);

  /// 删除本地文件后，把路径从所有歌单里移除并落盘（不是暂时失联，而是用户
  /// 明确删除了文件，留着只会变成永远修不回来的失效条目）。
  Future<int> removeTracksEverywhere(Iterable<String> paths) async {
    await ensureLoaded();
    final keys = <String>{
      for (final p in paths)
        if (p.trim().isNotEmpty) p.trim().toLowerCase(),
    };
    if (keys.isEmpty) return 0;
    var removed = 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final p in _items) {
      final before = p.tracks.length;
      p.tracks.removeWhere((t) => keys.contains(t.trim().toLowerCase()));
      final n = before - p.tracks.length;
      if (n == 0) continue;
      removed += n;
      p.snapshots.removeWhere((k, _) => keys.contains(k));
      p.updatedAtMs = now;
    }
    if (removed > 0) await _persist();
    return removed;
  }

  Future<void> _persist() async {
    try {
      await _file.save(_items);
    } catch (e) {
      // 落盘失败不能吞成静默：内存里的歌单已经改了，用户至少要知道没存住。
      debugPrint('playlists: save failed: $e');
    }
    notifyListeners();
  }
}
