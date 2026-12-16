/// 主程序 Release 选择顺序自检（续81，纯 Dart）。
///
/// 用法（在 src 目录）：`dart run tool\verify_update_order.dart`
///
/// 回归背景：GitHub `/releases` 实测把 `v2026.12.16.10` 排在 `v2026.12.16.9`
/// 之后（列表并不按版本号排序），旧 `fetchLatest` 取第一条会把 `.9` 当最新，
/// 导致 `.10` 更新复验失败并回退装机目录。本脚本固化“扫描全部 + 按版本号取最大”。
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
  _check('normalize v 前缀', normalizeAppTag('v2026.12.16.10') == '2026.12.16.10');
  _check('normalize V 前缀', normalizeAppTag('V2026.12.16.9') == '2026.12.16.9');
  _check('normalize 去空白', normalizeAppTag('  v2026.12.16.11  ') == '2026.12.16.11');
  _check('normalize 无前缀', normalizeAppTag('2026.12.16.1') == '2026.12.16.1');

  // 2) tag 形状
  for (final okTag in <String>[
    'v2026.12.16.10',
    'V2026.12.16.9',
    '2026.12.16.1',
    'v2026.12.16',
    'v2026.1.2.3',
  ]) {
    _check('tag 合法 $okTag', isAppReleaseTag(okTag));
  }
  for (final badTag in <String>[
    'netease-v2026.12.16',
    'netease-v0.1.3',
    'demo-v0.1.0',
    'v2026.12',
    'v26.12.16.1',
    'release-1',
    '',
  ]) {
    _check('tag 非法 $badTag', !isAppReleaseTag(badTag));
  }

  // 3) 四段数字比较（两位数构建号回归核心）
  _check('compare .10 > .9', compareAppVersions('2026.12.16.10', '2026.12.16.9') > 0);
  _check('compare .9 < .10', compareAppVersions('2026.12.16.9', '2026.12.16.10') < 0);
  _check('isNewer .10 > .9', isNewerAppVersion('2026.12.16.10', '2026.12.16.9'));
  _check('isNewer .9 对 .10 为 false', !isNewerAppVersion('2026.12.16.9', '2026.12.16.10'));
  _check('compare .11 > .10', compareAppVersions('v2026.12.16.11', '2026.12.16.10') > 0);
  _check('compare .10 > .2', compareAppVersions('2026.12.16.10', '2026.12.16.2') > 0);
  _check('compare .100 > .99', compareAppVersions('2026.12.16.100', '2026.12.16.99') > 0);
  _check('compare 跨天', compareAppVersions('2026.12.17.1', '2026.12.16.99') > 0);
  _check('compare 跨月', compareAppVersions('2027.1.1.1', '2026.12.31.99') > 0);
  _check('compare 跨年', compareAppVersions('2027.1.1', '2026.12.31.99') > 0);
  _check('compare 缺构建号按 0', compareAppVersions('2026.12.16', '2026.12.16.0') == 0);
  _check('compare 相等', compareAppVersions('v2026.12.16.10', '2026.12.16.10') == 0);
  _check('isNewer 相等为 false', !isNewerAppVersion('2026.12.16.10', '2026.12.16.10'));

  // 4) 真实 GitHub 顺序回归：.9 在最前，.10 在第 9 位，中间夹插件 tag
  final realOrder = <dynamic>[
    _rel('v2026.12.16.9', id: 1),
    _rel('v2026.12.16.8', id: 2),
    _rel('v2026.12.16.7', id: 3),
    _rel('v2026.12.16.6', id: 4),
    _rel('v2026.12.16.5', id: 5),
    _rel('v2026.12.16.4', id: 6),
    _rel('v2026.12.16.3', id: 7),
    _rel('v2026.12.16.2', id: 8),
    _rel('v2026.12.16.10', id: 9),
    _rel('v2026.12.16.1', id: 10),
    _rel('netease-v2026.12.16', id: 11),
    _rel('netease-v0.1.3', id: 12),
  ];
  final pickedReal = pickLatestAppRelease(realOrder);
  _check('真实顺序取到 .10', pickedReal?['tag_name'] == 'v2026.12.16.10',
      'got=${pickedReal?['tag_name']}');
  _check('真实顺序 .10 记录 id=9', pickedReal?['id'] == 9);
  _check('真实顺序 .10 比当前 .10 非更新',
      !isNewerAppVersion(normalizeAppTag('${pickedReal?['tag_name']}'), '2026.12.16.10'));

  // 5) 不信任顺序：打乱、倒序、最新在头/尾都取最大
  final shuffled = <dynamic>[
    _rel('v2026.12.16.3'),
    _rel('v2026.12.16.11'),
    _rel('v2026.12.16.9'),
    _rel('v2026.12.16.10'),
    _rel('v2026.12.15.99'),
  ];
  _check('打乱顺序取 .11', pickLatestAppRelease(shuffled)?['tag_name'] == 'v2026.12.16.11');
  final reversed = List<dynamic>.from(shuffled.reversed);
  _check('倒序仍取 .11', pickLatestAppRelease(reversed)?['tag_name'] == 'v2026.12.16.11');
  _check('最新在头仍取 .11', pickLatestAppRelease(<dynamic>[
    _rel('v2026.12.16.11'),
    _rel('v2026.12.16.10'),
    _rel('v2026.12.16.9'),
  ])?['tag_name'] == 'v2026.12.16.11');
  _check('跨日期取最新', pickLatestAppRelease(<dynamic>[
    _rel('v2026.12.16.99'),
    _rel('v2026.12.17.1'),
    _rel('v2026.12.16.100'),
  ])?['tag_name'] == 'v2026.12.17.1');

  // 6) 过滤 draft / prerelease / 插件 / 非法 / 非 Map
  final filtered = <dynamic>[
    null,
    'v2026.12.18.1',
    <String, dynamic>{'tag_name': 123},
    _rel('v2026.12.18.2', draft: true),
    _rel('v2026.12.18.3', prerelease: true),
    _rel('netease-v2026.12.18'),
    _rel('netease-v9.9.9'),
    _rel('v2026.12.16.10'),
    _rel('v2026.12.16.9'),
  ];
  _check('过滤 draft/pre/插件后取 .10',
      pickLatestAppRelease(filtered)?['tag_name'] == 'v2026.12.16.10');

  // 7) 边界：空列表 / 全不合格返回 null
  _check('空列表返回 null', pickLatestAppRelease(const <dynamic>[]) == null);
  _check('全插件 tag 返回 null', pickLatestAppRelease(<dynamic>[
    _rel('netease-v2026.12.16'),
    _rel('demo-v0.1.0'),
  ]) == null);
  _check('全 draft/pre 返回 null', pickLatestAppRelease(<dynamic>[
    _rel('v2026.12.16.10', draft: true),
    _rel('v2026.12.16.11', prerelease: true),
  ]) == null);

  // 8) 同版本并列保留靠前那条
  final tie = <dynamic>[
    _rel('v2026.12.16.10', id: 100),
    _rel('v2026.12.16.10', id: 200),
  ];
  _check('同版本保留靠前', pickLatestAppRelease(tie)?['id'] == 100);

  print('PASS_TOTAL=$_pass FAIL_TOTAL=$_fail');
  if (_fail > 0) {
    exitCode = 1;
  }
}