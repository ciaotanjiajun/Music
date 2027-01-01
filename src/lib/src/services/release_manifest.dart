/// 主程序 Release 资产清单与 SHA256SUMS 校验适配层，规则由 Rust `library` 唯一实现。
library;

import '../services/business_core.dart';

class ReleaseManifest {
  const ReleaseManifest._();

  static const String checksumFileName = 'SHA256SUMS.txt';

  static Map<String, dynamic> _call(String action, Map<String, dynamic> payload) {
    final env = BusinessCore.instance.command('library', action, payload);
    if (env['ok'] != true) {
      throw StateError('library.$action 失败：${env['error']}');
    }
    return Map<String, dynamic>.from(env['result'] as Map);
  }

  static List<String> expectedPackageNames(String version) => [
        for (final e in _call('releaseExpectedPackages', {'version': version})['names'] as List)
          e.toString(),
      ];

  static List<String> validateAssetNames(
      String version, Iterable<String> actualNames) => [
        for (final e in _call('releaseValidateAssetNames', {
          'version': version,
          'actualNames': actualNames.toList(),
        })['missing'] as List)
          e.toString(),
      ];

  static Map<String, String> parseSha256Sums(String text) => {
        for (final e in (_call('releaseParseSums', {'text': text})['ordered']
            as List).cast<Map>())
          e['name'].toString(): e['hash'].toString(),
      };

  static List<String> validateSha256Sums(
    String version,
    Map<String, String> actualHashes,
    String sumsText,
  ) => [
        for (final e in _call('releaseValidateSums', {
          'version': version,
          'actualHashes': actualHashes,
          'text': sumsText,
        })['problems'] as List)
          e.toString(),
      ];
}
