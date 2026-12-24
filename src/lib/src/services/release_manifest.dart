/// 主程序 Release 资产清单与 `SHA256SUMS.txt` 校验规则。
///
/// 所有发布（正式版与测试版）必须同时包含三平台安装包与两个桌面便携包：
/// - Windows 安装版：`Music-Setup-<版本>-x64.exe`
/// - Windows 便携版：`Music-Portable-<版本>-x64.zip`
/// - Android：`Music-Android-<版本>-arm64.apk`（只发 APK，不要求便携包）
/// - Linux 安装版：`Music-Linux-<版本>-amd64.deb`
/// - Linux 便携版：`Music-Linux-Portable-<版本>-amd64.tar.gz`
/// 缺任意一个直接判定发版失败；校验文件必须包含这五个包的文件名与哈希。
class ReleaseManifest {
  const ReleaseManifest._();

  static const String checksumFileName = 'SHA256SUMS.txt';

  static List<String> expectedPackageNames(String version) => [
        'Music-Setup-$version-x64.exe',
        'Music-Portable-$version-x64.zip',
        'Music-Android-$version-arm64.apk',
        'Music-Linux-$version-amd64.deb',
        'Music-Linux-Portable-$version-amd64.tar.gz',
      ];

  /// 返回缺失的预期资产；空列表表示清单齐全。
  static List<String> validateAssetNames(
      String version, Iterable<String> actualNames) {
    final actual = actualNames.toSet();
    final missing = <String>[];
    for (final name in [...expectedPackageNames(version), checksumFileName]) {
      if (!actual.contains(name)) missing.add(name);
    }
    return missing;
  }

  /// 解析 `SHA256SUMS.txt` 的 `hash  filename` 行。
  static Map<String, String> parseSha256Sums(String text) {
    final result = <String, String>{};
    final pattern = RegExp(r'^([0-9a-fA-F]{64})\s+\*?(.+)$');
    for (final raw in text.split(RegExp(r'\r?\n'))) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      final match = pattern.firstMatch(line);
      if (match == null) continue;
      result[match.group(2)!.trim()] = match.group(1)!.toLowerCase();
    }
    return result;
  }

  /// 校验五个包的哈希是否都写入 `SHA256SUMS.txt` 且与实际文件哈希一致。
  static List<String> validateSha256Sums(
    String version,
    Map<String, String> actualHashes,
    String sumsText,
  ) {
    final sums = parseSha256Sums(sumsText);
    final problems = <String>[];
    for (final name in expectedPackageNames(version)) {
      final expected = sums[name];
      if (expected == null) {
        problems.add('$checksumFileName 未包含 $name 的 SHA256');
        continue;
      }
      final actual = actualHashes[name]?.toLowerCase();
      if (actual == null) {
        problems.add('缺少实际文件哈希：$name');
        continue;
      }
      if (actual != expected) {
        problems.add('$checksumFileName 中 $name 哈希与文件不一致');
      }
    }
    return problems;
  }
}