/// 主程序 Release 选择顺序自检（续81，纯 Dart；续96 改为正式版 / debug 双通道口径）。
///
/// 用法（在 src 目录）：`dart run tool\verify_update_order.dart`
///
/// 回归背景：
/// - 续81：GitHub `/releases` 实测把 `v2026.12.16.10` 排在 `v2026.12.16.9`
///   之后（列表并不按版本号排序），旧 `fetchLatest` 取第一条会把 `.9` 当最新。
/// - 续96：版本号改成双通道——正式版 `vYYYY.MM.DD`（只有日期），debug 版
///   `vYYYY.MM.DD.1`。旧的 `.2`~`.10` 序号 tag 不再当作可更新版本（否则
///   `2026.12.18.9` 在数字比较里会压过新的日期正式版 `2026.12.18`）。
library;

import 'dart:io';

import 'package:music/src/library/app_release.dart';

int _pass = 0;
int _fail = 0;

void _check(String name, bool ok, [String detail = '']) {
  if (ok) {
    _pass++;
    print('PASS $name');
  } else {
    _fail++;
    print('FAIL $name${detail.isEmpty ? '' : ' :: $detail'}');
  }
}

Map<String, dynamic> _rel(
  String tag, {
  bool draft = false,
  bool prerelease = false,
  int id = 0,
}) =>
    <String, dynamic>{
      'tag_name': tag,
      'draft': draft,
      'prerelease': prerelease,
      'id': id,
      'assets': <dynamic>[],
    };

void main() {
  // 1) normalize
  _check('normalize v 前缀', normalizeAppTag('v2026.12.18') == '2026.12.18');
  _check('normalize V 前缀', normalizeAppTag('V2026.12.18.1') == '2026.12.18.1');
  _check('normalize 去空白', normalizeAppTag('  v2026.12.18  ') == '2026.12.18');
  _check('normalize 无前缀', normalizeAppTag('2026.12.18') == '2026.12.18');

  // 2) tag 形状：正式版 = 只有日期；debug 版 = 日期 + .1
  for (final okTag in <String>[
    'v2026.12.18',
    'V2026.12.18',
    '2026.12.18',
    'v2026.12.18.1',
    '2026.12.18.1',
    'v2026.1.2.1',
  ]) {
    _check('tag 合法 $okTag', isAppReleaseTag(okTag));
  }
  for (final badTag in <String>[
    'netease-v2026.12.18',
    'netease-v0.1.3',
    'demo-v0.1.0',
    'v2026.12',
    'v26.12.16.1',
    'v2026.12.18.2',
    'v2026.12.18.9',
    'v2026.12.18.10',
    'release-1',
    '',
  ]) {
    _check('tag 非法 $badTag', !isAppReleaseTag(badTag));
  }
  _check('正式版 tag 判据', isStableAppReleaseTag('v2026.12.18') &&
      !isStableAppReleaseTag('v2026.12.18.1'));
  _check('debug tag 判据', isDebugAppReleaseTag('v2026.12.18.1') &&
      !isDebugAppReleaseTag('v2026.12.18') &&
      !isDebugAppReleaseTag('v2026.12.18.2'));

  // 3) 四段数字比较：debug 版（同日 .1）> 正式版（同日）；跨天正式版 > 前一天 debug
  _check('compare debug > 同日正式版',
      compareAppVersions('2026.12.18.1', '2026.12.18') > 0);
  _check('compare 正式版 < 同日 debug',
      compareAppVersions('2026.12.18', '2026.12.18.1') < 0);
  _check('compare 跨天正式版 > 前一天 debug',
      compareAppVersions('2026.12.19', '2026.12.18.1') > 0);
  _check('compare 跨天 debug > 当天正式版',
      compareAppVersions('2026.12.19.1', '2026.12.19') > 0);
  _check('compare 跨月', compareAppVersions('2027.1.1', '2026.12.31.1') > 0);
  _check('compare 跨年', compareAppVersions('2027.1.1.1', '2026.12.31.1') > 0);
  _check('compare 缺段按 0', compareAppVersions('2026.12.18', '2026.12.18.0') == 0);
  _check('compare 相等', compareAppVersions('v2026.12.18', '2026.12.18') == 0);
  _check('isNewer 相等为 false', !isNewerAppVersion('2026.12.18', '2026.12.18'));
  _check('isNewer 同日 debug', isNewerAppVersion('2026.12.18.1', '2026.12.18'));
  _check('isNewer 旧序号不压过新正式版',
      !isNewerAppVersion('2026.12.18', '2026.12.18.9'));

  // 4) 正式版通道：只认非 prerelease 的日期 tag；旧序号 / debug 版 / 插件都被跳过
  final mixed = <dynamic>[
    _rel('v2026.12.18.9', id: 1),
    _rel('v2026.12.18.10', id: 2),
    _rel('v2026.12.18.1', id: 3, prerelease: true),
    _rel('v2026.12.18', id: 4),
    _rel('v2026.12.17.3', id: 5),
    _rel('netease-v2026.12.18', id: 6),
    _rel('netease-v0.1.3', id: 7),
  ];
  final pickedStable = pickLatestAppRelease(mixed);
  _check('正式版通道取到 v2026.12.18', pickedStable?['tag_name'] == 'v2026.12.18',
      'got=${pickedStable?['tag_name']}');
  _check('正式版通道记录 id=4', pickedStable?['id'] == 4);
  _check('正式版通道忽略旧序号 .9/.10',
      pickLatestAppRelease(<dynamic>[
        _rel('v2026.12.18.10', id: 1),
        _rel('v2026.12.18.9', id: 2),
      ]) ==
          null);
  _check('正式版通道跳过 prerelease 的 date tag',
      pickLatestAppRelease(<dynamic>[
        _rel('v2026.12.19', prerelease: true),
        _rel('v2026.12.18'),
      ])?['tag_name'] ==
          'v2026.12.18');

  // 5) debug 版通道（includeDebug: true）：正式版与 debug 版都认，取最大
  _check('debug 通道同日取 .1',
      pickLatestAppRelease(mixed, includeDebug: true)?['tag_name'] ==
          'v2026.12.18.1');
  _check('debug 通道跨天正式版更大',
      pickLatestAppRelease(<dynamic>[
        _rel('v2026.12.18.1', prerelease: true),
        _rel('v2026.12.19'),
      ], includeDebug: true)?['tag_name'] ==
          'v2026.12.19');
  _check('debug 通道跨天 debug 更大',
      pickLatestAppRelease(<dynamic>[
        _rel('v2026.12.18.1', prerelease: true),
        _rel('v2026.12.19'),
        _rel('v2026.12.19.1', prerelease: true),
      ], includeDebug: true)?['tag_name'] ==
          'v2026.12.19.1');
  _check('debug 通道同样忽略旧序号',
      pickLatestAppRelease(<dynamic>[
        _rel('v2026.12.18.9', id: 1),
        _rel('v2026.12.18.10', id: 2),
      ], includeDebug: true) ==
          null);
  _check('debug 通道忽略 draft 的 debug tag',
      pickLatestAppRelease(<dynamic>[
        _rel('v2026.12.18.1', draft: true, prerelease: true),
        _rel('v2026.12.18'),
      ], includeDebug: true)?['tag_name'] ==
          'v2026.12.18');

  // 6) 不信任列表顺序：打乱 / 倒序 / 最新在头都取最大
  final shuffled = <dynamic>[
    _rel('v2026.12.18'),
    _rel('v2026.12.19'),
    _rel('v2026.12.17.1'),
    _rel('v2026.12.18.1', prerelease: true),
  ];
  _check('正式版打乱取 12.19', pickLatestAppRelease(shuffled)?['tag_name'] == 'v2026.12.19');
  _check('正式版倒序仍取 12.19',
      pickLatestAppRelease(List<dynamic>.from(shuffled.reversed))?['tag_name'] ==
          'v2026.12.19');
  _check('debug 打乱取 12.18.1 / 12.19 中最大',
      pickLatestAppRelease(shuffled, includeDebug: true)?['tag_name'] ==
          'v2026.12.19');
  _check('最新在头仍取最大',
      pickLatestAppRelease(<dynamic>[
        _rel('v2026.12.19.1', prerelease: true),
        _rel('v2026.12.19'),
        _rel('v2026.12.18.1', prerelease: true),
      ], includeDebug: true)?['tag_name'] ==
          'v2026.12.19.1');

  // 7) 过滤 draft / 插件 / 非法 / 非 Map
  final filtered = <dynamic>[
    null,
    'v2026.12.18',
    <String, dynamic>{'tag_name': 123},
    _rel('v2026.12.19', draft: true),
    _rel('netease-v2026.12.18'),
    _rel('netease-v9.9.9'),
    _rel('v2026.12.18'),
  ];
  _check('过滤 draft/插件后取 v2026.12.18',
      pickLatestAppRelease(filtered)?['tag_name'] == 'v2026.12.18');

  // 8) 边界：空列表 / 全不合格返回 null
  _check('空列表返回 null', pickLatestAppRelease(const <dynamic>[]) == null);
  _check('全插件 tag 返回 null', pickLatestAppRelease(<dynamic>[
    _rel('netease-v2026.12.18'),
    _rel('demo-v0.1.0'),
  ]) == null);
  _check('全 draft/pre 返回 null', pickLatestAppRelease(<dynamic>[
    _rel('v2026.12.15', draft: true),
    _rel('v2026.12.16', prerelease: true),
    _rel('v2026.12.16.1', prerelease: true),
  ]) == null);

  // 9) 同版本并列保留靠前那条
  final tie = <dynamic>[
    _rel('v2026.12.18', id: 100),
    _rel('v2026.12.18', id: 200),
  ];
  _check('同版本保留靠前', pickLatestAppRelease(tie)?['id'] == 100);

  print('PASS_TOTAL=$_pass FAIL_TOTAL=$_fail');
  if (_fail > 0) {
    exitCode = 1;
  }
}