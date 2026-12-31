/// 主程序 Release 选择与 CalVer 比较适配层：规则由 Rust `storage` 唯一实现。
library;

import '../services/business_core.dart';

Map<String, dynamic> _call(String action, Map<String, dynamic> payload) {
  final env = BusinessCore.instance.command('storage', action, payload);
  if (env['ok'] != true) {
    throw StateError('storage.$action 失败：${env['error']}');
  }
  return Map<String, dynamic>.from(env['result'] as Map);
}

String normalizeAppTag(String raw) =>
    _call('releaseNormalizeTag', {'tag': raw})['tag'] as String;

bool isStableAppReleaseTag(String tag) =>
    _call('releaseIsStableTag', {'tag': tag})['ok'] == true;

bool isDebugAppReleaseTag(String tag) =>
    _call('releaseIsDebugTag', {'tag': tag})['ok'] == true;

bool isAppReleaseTag(String tag) =>
    _call('releaseIsAppTag', {'tag': tag})['ok'] == true;

int compareAppVersions(String remote, String local) =>
    (_call('releaseCompareVersions', {'remote': remote, 'local': local})['cmp']
            as num)
        .toInt();

bool isNewerAppVersion(String remote, String local) =>
    compareAppVersions(remote, local) > 0;

Map<String, dynamic>? pickLatestAppRelease(
  List<dynamic> rawList, {
  bool includeDebug = false,
}) {
  final r = _call('releasePickLatest', {
    'list': rawList,
    'includeDebug': includeDebug,
  });
  final release = r['release'];
  return release is Map ? Map<String, dynamic>.from(release) : null;
}
