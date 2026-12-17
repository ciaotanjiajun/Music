import 'dart:convert';
import 'dart:io';

/// 插件自己的极简 JSON 键值存储。
///
/// 只存 cookie 串这类小数据；不依赖 Flutter，也不触碰主程序的数据文件，
/// 保证插件被替换/回滚时宿主完全无感。
class JsonPrefs {
  JsonPrefs(this.path);

  final String path;
  Map<String, dynamic> _data = <String, dynamic>{};
  bool _loaded = false;

  void _ensure() {
    if (_loaded) return;
    _loaded = true;
    try {
      final f = File(path);
      if (!f.existsSync()) return;
      final raw = f.readAsStringSync();
      if (raw.trim().isEmpty) return;
      final m = jsonDecode(raw);
      if (m is Map) _data = Map<String, dynamic>.from(m);
    } catch (_) {}
  }

  String? getString(String key) {
    _ensure();
    final v = _data[key];
    return v is String ? v : null;
  }

  Future<void> setString(String key, String value) async {
    _ensure();
    _data[key] = value;
    await _flush();
  }

  Future<void> remove(String key) async {
    _ensure();
    _data.remove(key);
    await _flush();
  }

  Future<void> _flush() async {
    try {
      final f = File(path);
      if (!f.parent.existsSync()) f.parent.createSync(recursive: true);
      await f.writeAsString(jsonEncode(_data), flush: true);
    } catch (_) {}
  }
}
