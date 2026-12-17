import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../framework/platform/platform_facts.dart';

/// 唯一用户数据仓库（配置 + 登录态）。
///
/// ## 为什么不用 SharedPreferences
///
/// `shared_preferences_windows` 的落盘位置由 `path_provider` 推导成
/// `%APPDATA%\<CompanyName>\<ProductName>`，而这两个值**取自 exe 的版本资源**。
/// 只要改名 / 换公司名 / 重新写版本资源，路径就跟着变，旧 cookie 读不到，
/// 用户看到的就是「登录状态又丢了」。真实案例（2026-12-13）：
///
/// ```text
/// %APPDATA%\com.example\音乐\shared_preferences.json  1115 B  含 MUSIC_U
/// %APPDATA%\CloudPlayer\音乐\shared_preferences.json    83 B  只有 NMTID
/// ```
///
/// 所以本类把根目录**钉死**在 `%LOCALAPPDATA%\音乐`，与 exe 元信息、安装位置、
/// 安装包版本、产品名全部解耦：
///
/// ```text
/// %LOCALAPPDATA%\音乐\
///   music.json        唯一的配置与登录态文件
///   logs\             诊断日志（smtc.log 等，早已在此）
///   _migrated\        迁移时归档的旧 shared_preferences 副本（只读，可回滚）
/// ```
///
/// ## 迁移规则
///
/// 首次初始化时扫描历史 `shared_preferences.json`，逐个归并：
/// 其它键按文件 mtime 由旧到新覆盖；`ncm_cookies` 特判 —— 已存在且含 `MUSIC_U`
/// 时不被不含 `MUSIC_U` 的旧值覆盖（否则"匿名 cookie 覆盖登录 cookie"）。
/// 归并完把旧文件复制进 `_migrated\`，再删除旧文件与空目录，
/// 保证全机只剩一个数据文件夹。
class ProfileStore {
  ProfileStore._();
  static final ProfileStore instance = ProfileStore._();

  /// 数据文件夹名：与产品名一致，固定中文「音乐」，不参与任何路径推导。
  static const String folderName = '音乐';

  /// 唯一配置文件名（英文名 music）。
  static const String fileName = 'music.json';

  static const String schemaKey = '_schema';
  static const int schemaVersion = 1;

  static const String _cookieKey = 'ncm_cookies';

  final Map<String, Object?> _data = <String, Object?>{};

  Directory? _root;
  File? _file;
  Timer? _saveTimer;
  bool _initialized = false;

  /// 迁移过程记录（设置页诊断可用）。
  final List<String> migrationLog = <String>[];

  String get rootPath => _root?.path ?? '';
  String get filePath => _file?.path ?? '';

  /// 必须在读取任何设置前调用一次（main 里最早处）。
  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;

    _root = Directory(await _resolveRoot());
    try {
      if (!_root!.existsSync()) _root!.createSync(recursive: true);
    } catch (_) {}
    _file = File(_pathJoin(_root!.path, fileName));

    _loadFromDisk();

    // 早期版本把配置放在 %APPDATA%\音乐 的老位置，只在 Windows 上有这份历史包袱。
    if (PlatformFacts.current().isWindows) {
      _migrateLegacyWindows();
    }
    _data[schemaKey] = schemaVersion;
    await flush();
  }

  // ---------------------------------------------------------------- 读

  String? getString(String key) {
    final v = _data[key];
    return v is String ? v : null;
  }

  bool? getBool(String key) {
    final v = _data[key];
    if (v is bool) return v;
    if (v is String) return v == 'true';
    return null;
  }

  int? getInt(String key) {
    final v = _data[key];
    if (v is int) return v;
    if (v is double) return v.round();
    if (v is String) return int.tryParse(v);
    return null;
  }

  double? getDouble(String key) {
    final v = _data[key];
    if (v is double) return v;
    if (v is int) return v.toDouble();
    if (v is String) return double.tryParse(v);
    return null;
  }

  Map<String, Object?> get snapshot => Map<String, Object?>.unmodifiable(_data);

  // ---------------------------------------------------------------- 写

  Future<void> setString(String key, String value) {
    _data[key] = value;
    // 登录态不能等节流：立刻落盘，避免"刚登录就退出"丢 cookie。
    if (key == _cookieKey) return _writeNow();
    _scheduleSave();
    return Future<void>.value();
  }

  Future<void> setBool(String key, bool value) {
    _data[key] = value;
    _scheduleSave();
    return Future<void>.value();
  }

  Future<void> setInt(String key, int value) {
    _data[key] = value;
    _scheduleSave();
    return Future<void>.value();
  }

  Future<void> setDouble(String key, double value) {
    _data[key] = value;
    _scheduleSave();
    return Future<void>.value();
  }

  Future<void> remove(String key) {
    _data.remove(key);
    if (key == _cookieKey) return _writeNow();
    _scheduleSave();
    return Future<void>.value();
  }

  /// 立即落盘（退出前 / 关键写入后）。
  Future<void> flush() => _writeNow();

  // ---------------------------------------------------------------- 内部

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 400), () {
      _writeNow();
    });
  }

  Future<void> _writeNow() async {
    _saveTimer?.cancel();
    final f = _file;
    if (f == null) return;
    try {
      final json = jsonEncode(_data);
      // 先写临时文件再替换，避免写一半断电留下半个 JSON。
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(json, flush: true);
      if (f.existsSync()) f.deleteSync();
      await tmp.rename(f.path);
    } catch (_) {}
  }

  void _loadFromDisk() {
    final f = _file;
    if (f == null || !f.existsSync()) return;
    try {
      final raw = f.readAsStringSync();
      if (raw.trim().isEmpty) return;
      final m = jsonDecode(raw);
      if (m is Map) {
        m.forEach((k, v) {
          if (k is String) _data[k] = v;
        });
      }
    } catch (_) {}
  }

  Future<String> _resolveRoot() async {
    // 规则在 PlatformFacts.dataRoot（S2.3）：Windows 是 %LOCALAPPDATA%\音乐，
    // macOS 是 ~/Library/Application Support/音乐，Linux 是 XDG_DATA_HOME 或
    // ~/.local/share/音乐。移动端没有可写的固定路径，必须走 path_provider 的
    // 应用私有目录（Android 为 /data/user/0/<applicationId>/files，iOS 为
    // Application Support）；应用沙箱不可写时再退回当前工作目录。
    final facts = PlatformFacts.current();
    if (facts.isMobile) {
      try {
        final base = await getApplicationSupportDirectory();
        if (base.path.isNotEmpty) return _pathJoin(base.path, folderName);
      } catch (_) {}
    }
    final root = facts.dataRoot(folderName);
    if (root.isNotEmpty) return root;
    return _pathJoin(Directory.current.path, folderName);
  }

  String _pathJoin(String a, [String? b, String? c, String? d]) {
    final sep = Platform.pathSeparator;
    final parts = <String>[
      a,
      if (b != null) b,
      if (c != null) c,
      if (d != null) d,
    ];
    return parts
        .map((p) => p.endsWith(sep) ? p.substring(0, p.length - 1) : p)
        .join(sep);
  }

  /// 历史 `shared_preferences.json` 的候选位置。
  /// 公司名/产品名的组合全部来自真实发过的版本，新增品牌名时在此追加。
  List<File> _legacyCandidates() {
    final facts = PlatformFacts.current();
    final bases = <String?>[
      facts.envValue('APPDATA'),
      facts.envValue('LOCALAPPDATA'),
    ];
    const companies = <String>[
      'com.example', // Flutter 模板默认（最早版本）
      'CloudPlayer', // 2026-12-13 起写入的公司名
      'cloud_player', // exe 原名作为公司名
      '', // 公司名为空时 path_provider 会直接用产品名一级
    ];
    const products = <String>['音乐', 'cloud_player'];

    final out = <File>[];
    final seen = <String>{};
    for (final base in bases) {
      if (base == null || base.isEmpty) continue;
      for (final company in companies) {
        for (final product in products) {
          final dir = company.isEmpty
              ? _pathJoin(base, product)
              : _pathJoin(base, company, product);
          final p = _pathJoin(dir, 'shared_preferences.json');
          if (seen.add(p) && File(p).existsSync()) out.add(File(p));
        }
      }
    }
    return out;
  }

  void _migrateLegacyWindows() {
    final files = _legacyCandidates();
    if (files.isEmpty) {
      migrationLog.add('无历史配置文件，跳过迁移');
      return;
    }

    // 按 mtime 升序：先并入旧的，新的覆盖它。cookie 另有特判。
    files.sort((a, b) {
      try {
        return a.lastModifiedSync().compareTo(b.lastModifiedSync());
      } catch (_) {
        return 0;
      }
    });

    for (final f in files) {
      Map<String, Object?> legacy;
      try {
        final raw = f.readAsStringSync();
        final m = jsonDecode(raw);
        if (m is! Map) continue;
        legacy = <String, Object?>{};
        m.forEach((k, v) {
          if (k is! String) return;
          // shared_preferences 的键带 `flutter.` 前缀
          final key = k.startsWith('flutter.') ? k.substring(8) : k;
          legacy[key] = v;
        });
      } catch (e) {
        migrationLog.add('读取失败 ${f.path}: $e');
        continue;
      }

      var applied = 0;
      var cookieKept = false;
      legacy.forEach((key, value) {
        if (key == _cookieKey) {
          final cur = _data[_cookieKey];
          if (_cookieHasUser(cur) && !_cookieHasUser(value)) {
            cookieKept = true;
            return;
          }
        }
        _data[key] = value;
        applied++;
      });

      _archive(f);
      migrationLog.add(
          '并入 ${f.path} → $applied 项${cookieKept ? '（登录 cookie 保留更优版本）' : ''}');
      _deleteLegacy(f);
    }
  }

  bool _cookieHasUser(Object? v) {
    if (v is! String || v.isEmpty) return false;
    try {
      final m = jsonDecode(v);
      return m is Map && m.containsKey('MUSIC_U');
    } catch (_) {
      return v.contains('MUSIC_U');
    }
  }

  /// 旧文件先复制进 `_migrated\`（可回滚），再删原文件。
  void _archive(File f) {
    try {
      final dir = Directory(_pathJoin(_root!.path, '_migrated'));
      if (!dir.existsSync()) dir.createSync(recursive: true);
      // 用路径尾部两段做扁平文件名，保持可追溯
      final parts = f.path.split(Platform.pathSeparator);
      final tail = parts.length >= 3
          ? parts.sublist(parts.length - 3, parts.length - 1).join('_')
          : parts.length >= 2
              ? parts[parts.length - 2]
              : 'legacy';
      final ts = DateTime.now().millisecondsSinceEpoch;
      final dst = File(_pathJoin(dir.path, '${tail}_$ts.json'));
      f.copySync(dst.path);
    } catch (_) {}
  }

  void _deleteLegacy(File f) {
    try {
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}
    // 清掉随之变空的 产品名 / 公司名 目录，保证 %APPDATA% 下没有残留
    var dir = f.parent;
    for (var i = 0; i < 2; i++) {
      try {
        if (!dir.existsSync()) break;
        if (dir.listSync().isNotEmpty) break;
        dir.deleteSync();
        dir = dir.parent;
      } catch (_) {
        break;
      }
    }
  }
}
