/// 下载规则适配层：URL 扩展名解析、文件名清洗、临时路径与长度校验由 Rust `storage` 唯一实现。
library;

import '../services/business_core.dart';

const List<String> kSupportedAudioExtensions = <String>[
  '.mp3', '.flac', '.m4a', '.aac', '.ogg', '.wav', '.opus',
];
const int kDownloadStemMaxRunes = 120;

Map<String, dynamic> _call(String action, Map<String, dynamic> payload) {
  final env = BusinessCore.instance.command('storage', action, payload);
  if (env['ok'] != true) {
    throw StateError('storage.$action 失败：${env['error']}');
  }
  return Map<String, dynamic>.from(env['result'] as Map);
}

String? audioExtensionFromUrl(String url) =>
    _call('downloadAudioExtension', {'url': url})['extension'] as String?;

String safeDownloadStem(String raw) =>
    _call('downloadSafeStem', {'raw': raw})['stem'] as String;

String downloadFileName({
  required String stem,
  required String extension,
}) {
  final env = BusinessCore.instance.command('storage', 'downloadFileName', {
    'stem': stem,
    'extension': extension,
  });
  if (env['ok'] == true) {
    return (Map<String, dynamic>.from(env['result'] as Map))['name'] as String;
  }
  final r = env['result'];
  if (r is Map && r['error'] == '不受支持的音频扩展名') {
    throw ArgumentError.value(extension, 'extension', '不受支持的音频扩展名');
  }
  throw StateError('storage.downloadFileName 失败：${env['error']}');
}

String partialPathFor(String finalPath) =>
    _call('downloadPartialPath', {'path': finalPath})['path'] as String;

String partialMetaPathFor(String finalPath) =>
    _call('downloadMetaPath', {'path': finalPath})['path'] as String;

bool isAcceptableDownloadStatus(int statusCode) => statusCode == 200;

String? contentLengthError({
  required int contentLength,
  required int receivedBytes,
}) =>
    _call('downloadContentLengthError', {
      'contentLength': contentLength,
      'receivedBytes': receivedBytes,
    })['message'] as String?;

double downloadProgress(int receivedBytes, int totalBytes) =>
    (_call('downloadRuleProgress', {
      'receivedBytes': receivedBytes,
      'totalBytes': totalBytes,
    })['progress'] as num)
        .toDouble();
