/// 插件发布规则自检（纯 Dart，`dart run tool\verify_plugin_release.dart`）。
///
/// 续67：插件的自动更新改读 GitHub Release 列表并只认自己的 tag 前缀
/// （`<id>-v<ver>`），不再读 `/releases/latest`——同一仓库里还有主程序的
/// `v<CalVer>` 发布。这里把规则逐条钉住：tag 解析、候选筛选、选最高版、
/// 摘要格式、包完整性判据、主程序 tag 判据。
///
/// 不联网、不碰磁盘；真实链路由 `tool\verify_plugin_update_live.dart` 验。
library;

import 'dart:io';

import '../lib/src/framework/plugin/plugin_release.dart';
import '../lib/src/library/app_release.dart' as app_release;

int _pass = 0;
int _fail = 0;

void check(String name, bool ok, [String extra = '']) {
  if (ok) {
    _pass++;
    stdout.writeln('PASS  $name${extra.isEmpty ? '' : '  ($extra)'}');
  } else {
    _fail++;
    stdout.writeln('FAIL  $name${extra.isEmpty ? '' : '  ($extra)'}');
  }
}

String _hex(int n) => List.filled(n, 'a').join();

Future<void> main() async {
  // ---------- tag 约定 ----------
  check('tag.build', pluginReleaseTag('netease', '0.1.2') == 'netease-v0.1.2',
      pluginReleaseTag('netease', '0.1.2'));
  check('tag.parse',
      pluginVersionFromTag('netease', 'netease-v0.1.2') == '0.1.2');
  check('tag.build.date',
      pluginReleaseTag('netease', '2026.12.16') == 'netease-v2026.12.16');
  check('tag.parse.date',
      pluginVersionFromTag('netease', 'netease-v2026.12.16') == '2026.12.16');
  check('tag.parse.fourSegments',
      pluginVersionFromTag('netease', 'netease-v0.1.2.3') == '0.1.2.3');
  check('tag.reject.appRelease',
      pluginVersionFromTag('netease', 'v2026.12.14.32') == null);
  check('tag.reject.otherPlugin',
      pluginVersionFromTag('netease', 'demo-v0.1.0') == null);
  check('tag.reject.noVersion',
      pluginVersionFromTag('netease', 'netease-v') == null);
  check('tag.reject.nonNumeric',
      pluginVersionFromTag('netease', 'netease-vabc') == null);
  check('tag.reject.singleSegment',
      pluginVersionFromTag('netease', 'netease-v2') == null);

  // ---------- 版本比较 ----------
  check('cmp.higher', comparePluginVersions('0.1.2', '0.1.1') > 0);
  check('cmp.equal', comparePluginVersions('0.1.1', '0.1.1') == 0);
  check('cmp.padZero', comparePluginVersions('1.0', '1.0.0.0') == 0);
  check('cmp.numericNotLexical', comparePluginVersions('0.1.10', '0.1.9') > 0);
  check('cmp.fourthSegment', comparePluginVersions('0.1.2.1', '0.1.2') > 0);
  check('cmp.lower', comparePluginVersions('0.1.0', '0.1.1') < 0);
  check(
      'cmp.dateBeatsLegacy', comparePluginVersions('2026.12.16', '0.1.3') > 0);
  check('cmp.dateLaterDay',
      comparePluginVersions('2026.12.17', '2026.12.16') > 0);

  // ---------- 候选筛选 ----------
  final goodDigest = 'sha256:${_hex(64)}';
  final decoded = <dynamic>[
    {
      'tag_name': 'v2026.12.14.32',
      'draft': false,
      'prerelease': false,
      'assets': [
        {
          'name': 'music-setup-2026.12.14.32.exe',
          'browser_download_url': 'https://example.invalid/setup.exe',
          'size': 1,
        }
      ],
    },
    {
      'tag_name': 'netease-v0.1.2',
      'draft': false,
      'prerelease': false,
      'assets': [
        {
          'name': 'notes.txt',
          'browser_download_url': 'https://example.invalid/n'
        },
        {
          'name': 'netease-plugin-0.1.2.zip',
          'browser_download_url':
              'https://example.invalid/netease-plugin-0.1.2.zip',
          'size': 123,
          'digest': goodDigest,
        },
      ],
    },
    {
      'tag_name': 'netease-v0.1.3',
      'draft': true,
      'assets': [
        {
          'name': 'netease-plugin-0.1.3.zip',
          'browser_download_url': 'https://example.invalid/3.zip',
          'size': 1,
        }
      ],
    },
    {
      'tag_name': 'netease-v0.1.4',
      'prerelease': true,
      'assets': [
        {
          'name': 'netease-plugin-0.1.4.zip',
          'browser_download_url': 'https://example.invalid/4.zip',
          'size': 1,
        }
      ],
    },
    {
      'tag_name': 'netease-v0.1.5',
      'assets': [
        {
          'name': 'other.zip',
          'browser_download_url': 'https://example.invalid/o.zip'
        }
      ],
    },
    {
      'tag_name': 'netease-v0.1.6',
      'assets': [
        {'name': 'netease-plugin-0.1.6.zip', 'browser_download_url': ''}
      ],
    },
    {
      'tag_name': 'demo-v0.1.0',
      'assets': [
        {
          'name': 'demo-plugin-0.1.0.zip',
          'browser_download_url': 'https://example.invalid/demo.zip',
        }
      ],
    },
  ];
  final rels = pluginReleasesFromJson(
      'netease', 'netease-plugin-{version}.zip', decoded);
  check('parse.onlyOwnRelease', rels.length == 1, '${rels.length}');
  check('parse.version', rels.isNotEmpty && rels.first.version == '0.1.2');
  check('parse.assetName',
      rels.isNotEmpty && rels.first.assetName == 'netease-plugin-0.1.2.zip');
  check(
      'parse.assetUrl',
      rels.isNotEmpty &&
          rels.first.assetUrl ==
              'https://example.invalid/netease-plugin-0.1.2.zip');
  check('parse.size', rels.isNotEmpty && rels.first.sizeBytes == 123);
  check('parse.digest', rels.isNotEmpty && rels.first.digest == goodDigest);
  check(
      'parse.nonList',
      pluginReleasesFromJson(
          'netease', 'netease-plugin-{version}.zip', {'a': 1}).isEmpty);
  check(
      'parse.noReleases',
      pluginReleasesFromJson(
          'netease', 'netease-plugin-{version}.zip', const []).isEmpty);
  final betaRels = pluginReleasesFromJson(
      'netease', 'netease-plugin-{version}.zip', decoded,
      includePrerelease: true);
  check('parse.betaIncludesPrerelease', betaRels.length == 2,
      '${betaRels.length}');
  check(
      'parse.betaStillSkipsDraft', betaRels.every((r) => r.version != '0.1.3'));
  check('parse.betaPicksPrerelease',
      pickPluginUpdate(betaRels, '0.1.2')?.version == '0.1.4');
  check('parse.stableSkipsPrerelease', pickPluginUpdate(rels, '0.1.2') == null);

  // ---------- 选最新 ----------
  final r1 = PluginRelease(
      id: 'netease',
      version: '0.1.1',
      tag: 'netease-v0.1.1',
      assetName: 'a',
      assetUrl: 'u');
  final r2 = PluginRelease(
      id: 'netease',
      version: '0.1.2',
      tag: 'netease-v0.1.2',
      assetName: 'a',
      assetUrl: 'u');
  final r3 = PluginRelease(
      id: 'netease',
      version: '0.1.3',
      tag: 'netease-v0.1.3',
      assetName: 'a',
      assetUrl: 'u');
  final r0 = PluginRelease(
      id: 'netease',
      version: '0.1.0',
      tag: 'netease-v0.1.0',
      assetName: 'a',
      assetUrl: 'u');
  check('pick.highest',
      pickPluginUpdate([r1, r3, r2], '0.1.1')?.version == '0.1.3');
  check('pick.sameIsNotUpdate', pickPluginUpdate([r1], '0.1.1') == null);
  check('pick.olderSkipped', pickPluginUpdate([r0], '0.1.1') == null);
  check('pick.empty', pickPluginUpdate(const [], '0.1.1') == null);

  // ---------- 摘要与包完整性 ----------
  check('digest.valid', sha256HexFromDigest(goodDigest) == _hex(64));
  check('digest.uppercase',
      sha256HexFromDigest('SHA256:${_hex(64).toUpperCase()}') == _hex(64));
  check('digest.badPrefix', sha256HexFromDigest('md5:${_hex(64)}') == null);
  check('digest.badLength', sha256HexFromDigest('sha256:${_hex(63)}') == null);
  check('digest.null', sha256HexFromDigest(null) == null);
  final abc = sha256HexOf('abc'.codeUnits);
  check(
      'digest.sha256OfAbc',
      abc ==
          'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');

  final okRel = PluginRelease(
    id: 'netease',
    version: '0.1.2',
    tag: 'netease-v0.1.2',
    assetName: 'a',
    assetUrl: 'u',
    sizeBytes: 100,
    digest: 'sha256:$abc',
  );
  check('archive.ok', pluginArchiveOk(okRel, bytes: 100, actualSha256: abc));
  check('archive.sizeMismatch',
      !pluginArchiveOk(okRel, bytes: 101, actualSha256: abc));
  check('archive.digestMismatch',
      !pluginArchiveOk(okRel, bytes: 100, actualSha256: _hex(64)));
  final noDigest = PluginRelease(
    id: 'netease',
    version: '0.1.2',
    tag: 'netease-v0.1.2',
    assetName: 'a',
    assetUrl: 'u',
    sizeBytes: 100,
  );
  check('archive.noDigestSizeOk',
      pluginArchiveOk(noDigest, bytes: 100, actualSha256: _hex(64)));
  final noMeta = PluginRelease(
    id: 'netease',
    version: '0.1.2',
    tag: 'netease-v0.1.2',
    assetName: 'a',
    assetUrl: 'u',
  );
  check('archive.noMetaPass',
      pluginArchiveOk(noMeta, bytes: 7, actualSha256: _hex(64)));

  // ---------- 主程序 tag 判据（两处口径一致；双通道：正式版日期 / 测试版日期.当天第N版） ----------
  check('appTag.stable', isAppReleaseTag('v2026.12.18'));
  check('appTag.withoutV', isAppReleaseTag('2026.12.18'));
  check('appTag.debug', isAppReleaseTag('v2026.12.18.1'));
  check('appTag.withoutV.debug', isAppReleaseTag('2026.12.18.1'));
  check('appTag.debugStack', isAppReleaseTag('v2026.12.19.2'));
  check('appTag.reject.zeroSeq', !isAppReleaseTag('v2026.12.18.0'));
  check('appTag.reject.plugin', !isAppReleaseTag('netease-v0.1.2'));
  check('appTag.reject.smallV', !isAppReleaseTag('v0.1.2'));
  check('appTag.reject.empty', !isAppReleaseTag(''));
  const samples = [
    'v2026.12.18',
    '2026.12.18',
    'v2026.12.18.1',
    '2026.12.18.1',
    'v2026.12.19.2',
    'netease-v0.1.2',
    'v0.1.2',
    '',
    'v2026.13.40.99',
    'demo-v0.1.0',
  ];
  check(
      'appTag.consistentWithUpdateService',
      samples
          .every((s) => isAppReleaseTag(s) == app_release.isAppReleaseTag(s)));

  // ---------- 其它插件的 tag 互不干扰 ----------
  check('tag.demo', pluginReleaseTag('demo', '0.1.0') == 'demo-v0.1.0');
  check('tag.idWithDigits',
      pluginVersionFromTag('plugin2', 'plugin2-v1.0.0') == '1.0.0');
  check('tag.otherIdRejected',
      pluginVersionFromTag('plugin2', 'plugin-v1.0.0') == null);

  stdout.writeln('\nPASS_TOTAL=$_pass FAIL=$_fail');
  if (_fail != 0) exitCode = 1;
}
