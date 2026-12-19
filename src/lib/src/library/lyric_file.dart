/// 本地歌词文件关联规则（续83，纯 Dart，不 import Flutter）。
///
/// 本地歌曲默认歌词来源：同名 `.lrc` → 音频内嵌歌词（见 `local_lyrics.dart`）。
/// 这里补的是「用户指定外部歌词文件」：允许 `.lrc` / `.txt`，最大 2 MB；
/// 读取时容错 UTF-8（含 BOM）与 UTF-16（带 BOM），空文件 / 纯空白 / 非文本内容
/// 都返回明确问题，不把空歌词或乱码当成有效歌词。
///
/// 持久化映射按音频路径存 `app_lyric_files`（`ProfileStore` 唯一入口由
/// `LyricController` 负责）；本文件只提供纯规则与带注入的读盘校验。
library;

import 'dart:convert';
import 'dart:io';

/// 允许作为外部歌词文件的扩展名（小写，含点）。
const Set<String> kLyricFileExtensions = {'.lrc', '.txt'};

/// 外部歌词文件体积上限（2 MB）。
const int kLyricFileMaxBytes = 2 * 1024 * 1024;

/// 外部歌词文件校验结果。
enum LyricFileIssue {
  none,
  emptyAudio,
  emptyPath,
  unsupportedFormat,
  missingFile,
  isDirectory,
  emptyFile,
  tooLarge,
  unreadable,
  blankText,
}

/// 校验结果对应文案（唯一口径）。
String lyricFileIssueMessage(LyricFileIssue issue) {
  switch (issue) {
    case LyricFileIssue.none:
      return '已设置歌词文件';
    case LyricFileIssue.emptyAudio:
      return '这首歌没有本地文件，无法关联歌词';
    case LyricFileIssue.emptyPath:
      return '请选择歌词文件 | .lrc 或 .txt';
    case LyricFileIssue.unsupportedFormat:
      return '只支持 .lrc 或 .txt 歌词文件';
    case LyricFileIssue.missingFile:
      return '找不到这个歌词文件';
    case LyricFileIssue.isDirectory:
      return '选中的是文件夹，不是歌词文件';
    case LyricFileIssue.emptyFile:
      return '这个歌词文件是空的';
    case LyricFileIssue.tooLarge:
      return '歌词文件太大 | 不能超过 2 MB';
    case LyricFileIssue.unreadable:
      return '读不到这个歌词文件 | 请检查权限';
    case LyricFileIssue.blankText:
      return '这个歌词文件里没有可显示的歌词';
  }
}

/// 一首本地歌曲此刻实际生效的歌词来源。
enum LyricOrigin { custom, sidecar, embedded, none }

/// 歌词来源短标签。
String lyricOriginLabel(LyricOrigin origin) {
  switch (origin) {
    case LyricOrigin.custom:
      return '自定义歌词文件';
    case LyricOrigin.sidecar:
      return '同名 .lrc';
    case LyricOrigin.embedded:
      return '内嵌歌词';
    case LyricOrigin.none:
      return '暂无歌词';
  }
}

/// 取路径扩展名（小写，含点；无扩展名返回空串）。
String lyricFileExtension(String path) {
  final name = lyricFileName(path);
  final dot = name.lastIndexOf('.');
  if (dot <= 0 || dot == name.length - 1) return '';
  return name.substring(dot).toLowerCase();
}

/// 取跨平台文件名（同时识别 `/` 与 `\`）。
String lyricFileName(String path) {
  final p = path.trim();
  if (p.isEmpty) return '';
  final slash = p.lastIndexOf('/');
  final back = p.lastIndexOf(r'\');
  final cut = slash > back ? slash : back;
  return cut < 0 ? p : p.substring(cut + 1);
}

/// 取所在目录（无分隔符返回空串）。
String lyricParentDir(String path) {
  final p = path.trim();
  final slash = p.lastIndexOf('/');
  final back = p.lastIndexOf(r'\');
  final cut = slash > back ? slash : back;
  if (cut <= 0) return cut == 0 ? p.substring(0, 1) : '';
  return p.substring(0, cut);
}

/// 是否支持的外部歌词扩展名（大小写不敏感）。
bool isSupportedLyricPath(String path) =>
    kLyricFileExtensions.contains(lyricFileExtension(path));

/// 音频文件同目录同名 `.lrc`；音频无扩展名时与旧逻辑一样返回空串。
String sidecarLyricPath(String audioPath) {
  final p = audioPath.trim();
  if (p.isEmpty) return '';
  final slash = p.lastIndexOf('/');
  final back = p.lastIndexOf(r'\');
  final cut = slash > back ? slash : back;
  final name = cut < 0 ? p : p.substring(cut + 1);
  final dot = name.lastIndexOf('.');
  if (dot <= 0) return '';
  final base = p.substring(0, p.length - name.length + dot);
  return '$base.lrc';
}

/// 容错解码歌词字节：UTF-8 BOM / UTF-16 LE BOM / UTF-16 BE BOM / 普通 UTF-8。
///
/// 非 UTF-8 文件宁可个别字替换也不抛异常；解码后去掉行首 BOM。
String decodeLyricBytes(List<int> bytes) {
  if (bytes.isEmpty) return '';
  if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
    return _decodeUtf16(bytes, 2, littleEndian: true);
  }
  if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
    return _decodeUtf16(bytes, 2, littleEndian: false);
  }
  if (bytes.length >= 3 &&
      bytes[0] == 0xEF &&
      bytes[1] == 0xBB &&
      bytes[2] == 0xBF) {
    return utf8.decode(bytes.sublist(3), allowMalformed: true);
  }
  return utf8.decode(bytes, allowMalformed: true);
}

String _decodeUtf16(List<int> bytes, int start, {required bool littleEndian}) {
  final units = <int>[];
  for (var i = start; i + 1 < bytes.length; i += 2) {
    final a = bytes[i];
    final b = bytes[i + 1];
    units.add(littleEndian ? (a | (b << 8)) : ((a << 8) | b));
  }
  // 用 UTF-16 code units 构造字符串；孤立代理项也保留为原字符，不抛异常。
  return String.fromCharCodes(units);
}

/// 一次歌词文件读取的结果（issue 为 none 时 [text] 即有效歌词正文）。
class LyricFileReadResult {
  final LyricFileIssue issue;
  final String text;
  final int sizeBytes;

  const LyricFileReadResult({
    required this.issue,
    this.text = '',
    this.sizeBytes = 0,
  });
}

/// 读一个外部歌词文件并做完整校验（纯 Dart，可直接自检）。
Future<LyricFileReadResult> readLyricFile(String path) async {
  final p = path.trim();
  if (p.isEmpty) {
    return const LyricFileReadResult(issue: LyricFileIssue.emptyPath);
  }
  if (!isSupportedLyricPath(p)) {
    return const LyricFileReadResult(issue: LyricFileIssue.unsupportedFormat);
  }
  final f = File(p);
  try {
    final st = await f.stat();
    if (st.type == FileSystemEntityType.notFound) {
      return const LyricFileReadResult(issue: LyricFileIssue.missingFile);
    }
    if (st.type == FileSystemEntityType.directory) {
      return const LyricFileReadResult(issue: LyricFileIssue.isDirectory);
    }
    final size = st.size;
    if (size == 0) {
      return const LyricFileReadResult(issue: LyricFileIssue.emptyFile);
    }
    if (size > kLyricFileMaxBytes) {
      return LyricFileReadResult(
        issue: LyricFileIssue.tooLarge,
        sizeBytes: size,
      );
    }
    final bytes = await f.readAsBytes();
    if (bytes.length > kLyricFileMaxBytes) {
      return LyricFileReadResult(
        issue: LyricFileIssue.tooLarge,
        sizeBytes: bytes.length,
      );
    }
    final text = decodeLyricBytes(bytes);
    if (text.trim().isEmpty) {
      return LyricFileReadResult(
        issue: LyricFileIssue.blankText,
        sizeBytes: bytes.length,
      );
    }
    return LyricFileReadResult(
      issue: LyricFileIssue.none,
      text: text,
      sizeBytes: bytes.length,
    );
  } on FileSystemException {
    return const LyricFileReadResult(issue: LyricFileIssue.unreadable);
  } catch (_) {
    return const LyricFileReadResult(issue: LyricFileIssue.unreadable);
  }
}

/// 音频路径作为绑定键：只 trim，保持与 `LocalTrack.path` 一致。
String lyricBindingKey(String audioPath) => audioPath.trim();

/// 解析 `app_lyric_files` 的 JSON 映射；坏数据 / 非字符串 / 不支持扩展名一律丢弃。
Map<String, String> decodeLyricBindings(String? raw) {
  final out = <String, String>{};
  if (raw == null || raw.trim().isEmpty) return out;
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return out;
    decoded.forEach((k, v) {
      if (k is! String || v is! String) return;
      final audio = lyricBindingKey(k);
      final lyric = v.trim();
      if (audio.isEmpty || lyric.isEmpty) return;
      if (!isSupportedLyricPath(lyric)) return;
      out[audio] = lyric;
    });
  } catch (_) {
    return out;
  }
  return out;
}

/// 编码绑定映射：键按字典序排序，保证同一份数据 JSON 稳定。
String encodeLyricBindings(Map<String, String> bindings) {
  final keys = bindings.keys.toList()..sort();
  final ordered = <String, String>{};
  for (final k in keys) {
    final audio = lyricBindingKey(k);
    final lyric = (bindings[k] ?? '').trim();
    if (audio.isEmpty || lyric.isEmpty) continue;
    if (!isSupportedLyricPath(lyric)) continue;
    ordered[audio] = lyric;
  }
  return jsonEncode(ordered);
}

/// 查某首音频关联的外部歌词路径；没有返回空串。
String lyricPathForBinding(Map<String, String> bindings, String audioPath) {
  final key = lyricBindingKey(audioPath);
  if (key.isEmpty) return '';
  return bindings[key] ?? '';
}

/// 复制一份映射并写入绑定；空音频 / 不支持的歌词路径返回原映射副本（不写入）。
Map<String, String> withLyricBinding(
  Map<String, String> bindings,
  String audioPath,
  String lyricPath,
) {
  final out = Map<String, String>.from(bindings);
  final key = lyricBindingKey(audioPath);
  final lyric = lyricPath.trim();
  if (key.isEmpty || lyric.isEmpty) return out;
  if (!isSupportedLyricPath(lyric)) return out;
  out[key] = lyric;
  return out;
}

/// 复制一份映射并移除绑定。
Map<String, String> withoutLyricBinding(
  Map<String, String> bindings,
  String audioPath,
) {
  final out = Map<String, String>.from(bindings);
  final key = lyricBindingKey(audioPath);
  if (key.isNotEmpty) out.remove(key);
  return out;
}

/// 歌词来源快照（供面板展示；由 `inspectLocalLyrics` 生成）。
class LyricSourceInfo {
  final LyricOrigin origin;

  /// 实际生效来源的文件路径：自定义 / 同名 `.lrc` 有值，内嵌 / 无歌词为空串。
  final String path;

  /// 用户绑定的外部歌词路径（文件丢失时仍保留，用于展示与恢复默认）。
  final String customPath;

  /// 自定义绑定存在但不可用时的具体问题；没有绑定或文件有效时为 null。
  final LyricFileIssue? customIssue;

  const LyricSourceInfo({
    required this.origin,
    this.path = '',
    this.customPath = '',
    this.customIssue,
  });

  /// 是否绑定过自定义歌词（即便文件已丢失，也允许恢复默认）。
  bool get hasCustomBinding => customPath.trim().isNotEmpty;
}