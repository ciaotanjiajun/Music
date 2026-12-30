/// 下载纯规则（续91，纯 Dart，不 import Flutter）。
///
/// 口径：不兜底、不兼容。
/// - 扩展名只认下载 URL 路径里的受支持音频后缀，不猜、不默认 `.mp3`；
/// - 文件名清洗规则保持原 `DownloadManager._safeName` 的正常结果不变，
///   额外拦截控制字符与 Windows 保留设备名，并限制长度；
/// - `.part` 是唯一临时文件形态，断点续传复用已有 `.part` 并用旁挂 `.meta` 校验。
library;

/// 下载允许的音频扩展名（全部小写，含前导点）。
const List<String> kSupportedAudioExtensions = <String>[
  '.mp3',
  '.flac',
  '.m4a',
  '.aac',
  '.ogg',
  '.wav',
  '.opus',
];

/// 从下载地址严格解析音频扩展名；缺失或不支持返回 null（不兜底）。
///
/// 只看 URI 的 path 部分（忽略 query / fragment），例如
/// `https://cdn.example.com/a/b/song.flac?auth=x` → `.flac`。
String? audioExtensionFromUrl(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) return null;
  final path = uri.path.toLowerCase();
  final slash = path.lastIndexOf('/');
  final dot = path.lastIndexOf('.');
  if (dot <= slash + 1 || dot == path.length - 1) return null;
  final ext = path.substring(dot);
  return kSupportedAudioExtensions.contains(ext) ? ext : null;
}

const Set<String> _reservedWindowsNames = <String>{
  'CON',
  'PRN',
  'AUX',
  'NUL',
  'COM1',
  'COM2',
  'COM3',
  'COM4',
  'COM5',
  'COM6',
  'COM7',
  'COM8',
  'COM9',
  'LPT1',
  'LPT2',
  'LPT3',
  'LPT4',
  'LPT5',
  'LPT6',
  'LPT7',
  'LPT8',
  'LPT9',
};

/// 下载文件名主干长度上限（按 Unicode 码点计，防 Windows 路径过长）。
const int kDownloadStemMaxRunes = 120;

String _trimTrailingDotsAndSpaces(String s) {
  var out = s;
  while (out.endsWith('.') || out.endsWith(' ')) {
    out = out.substring(0, out.length - 1);
  }
  return out;
}

/// 清洗下载文件名主干（不含扩展名）。
///
/// 与原 `_safeName` 的常规结果一致：非法字符替换为 `_`、去首尾空白、
/// 去掉尾部点与空格、空串用「未命名」。另外：
/// - 控制字符 `0x00-0x1F` 同样替换为 `_`；
/// - 超过 [kDownloadStemMaxRunes] 个码点时截断；
/// - Windows 保留设备名（CON / NUL / COM1 等）前加 `_`。
String safeDownloadStem(String raw) {
  var s = raw.replaceAll(RegExp(r'[\x00-\x1F\\/:*?"<>|]'), '_').trim();
  s = _trimTrailingDotsAndSpaces(s);
  if (s.runes.length > kDownloadStemMaxRunes) {
    s = String.fromCharCodes(s.runes.take(kDownloadStemMaxRunes));
    s = _trimTrailingDotsAndSpaces(s);
  }
  if (s.isEmpty) return '未命名';
  final upper = s.toUpperCase();
  final dot = upper.indexOf('.');
  final base = dot < 0 ? upper : upper.substring(0, dot);
  if (_reservedWindowsNames.contains(base)) s = '_$s';
  return s;
}

/// 生成最终文件名：清洗后的主干 + 受支持的扩展名。
///
/// 扩展名必须来自 [kSupportedAudioExtensions] 且为小写；否则抛
/// [ArgumentError]（不自动补 `.mp3`、不改写扩展名）。
String downloadFileName({
  required String stem,
  required String extension,
}) {
  if (!kSupportedAudioExtensions.contains(extension)) {
    throw ArgumentError.value(extension, 'extension', '不受支持的音频扩展名');
  }
  return '${safeDownloadStem(stem)}$extension';
}

/// 最终文件对应的唯一临时文件路径。
String partialPathFor(String finalPath) => '$finalPath.part';

/// `.part` 旁的轻量校验元信息路径（ETag / Last-Modified）。
String partialMetaPathFor(String finalPath) =>
    '${partialPathFor(finalPath)}.meta';

/// 旧口径的 200 完整响应判定（保留给底层兼容工具；断点续传由下载器单独处理 206 / 416）。
bool isAcceptableDownloadStatus(int statusCode) => statusCode == 200;

/// 校验响应内容长度；通过返回 null，否则返回明确中文错误。
///
/// - [contentLength] 为 Dart `HttpClientResponse.contentLength` 语义：
///   `> 0` 已知长度，`0` 明确空响应，`< 0` 未知（chunked）；
/// - 空内容（0 字节）一律拒绝；已知长度时必须逐字节相等。
String? contentLengthError({
  required int contentLength,
  required int receivedBytes,
}) {
  if (receivedBytes <= 0) return '下载内容为空';
  if (contentLength == 0) return '下载内容为空';
  if (contentLength > 0) {
    if (receivedBytes < contentLength) {
      return '下载不完整 | $receivedBytes/$contentLength 字节';
    }
    if (receivedBytes > contentLength) {
      return '响应长度异常 | $receivedBytes/$contentLength 字节';
    }
  }
  return null;
}

/// 下载进度 0~1；总长度未知或非正时返回 0。
double downloadProgress(int receivedBytes, int totalBytes) {
  if (totalBytes <= 0) return 0.0;
  final p = receivedBytes / totalBytes;
  if (p < 0) return 0.0;
  if (p > 1) return 1.0;
  return p;
}
