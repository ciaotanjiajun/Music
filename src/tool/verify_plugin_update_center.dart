/// 插件「一键检查更新 / 全部更新」汇总规则自检（续130，纯 Dart）。
///
/// 用法（在 src 目录）：`dart run tool\verify_plugin_update_center.dart`
///
/// 覆盖 `lib/src/framework/plugin/plugin_update_center.dart` 的汇总标题、
/// 明细行、失败说明、全部更新结果文案，以及更新后旧汇总的收窄逻辑。
library;

import 'dart:io';

import 'package:music/src/framework/plugin/plugin_update_center.dart';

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

PluginUpdateItem _item(String id, String name, String from, String to) =>
    PluginUpdateItem(id: id, name: name, currentVersion: from, newVersion: to);

void main() {
  // 1) 明细行：插件名 + 当前版本 → 新版本
  final item = _item('netease', '网易云音乐', '2026.12.20.3', '2026.12.20.5');
  _check('明细行格式', item.label == '网易云音乐 2026.12.20.3 → 2026.12.20.5',
      item.label);

  // 2) 汇总标题
  const none = PluginUpdateSummary(checked: 0, updates: []);
  _check('没有可更新插件', none.headline == '没有可在线更新的插件', none.headline);

  const latest = PluginUpdateSummary(checked: 2, updates: []);
  _check('全部已是最新', latest.headline == '全部已是最新', latest.headline);
  _check('全部最新无失败说明', latest.failureNote == null);

  final twoUpdates = PluginUpdateSummary(
    checked: 2,
    updates: [
      _item('netease', '网易云音乐', '2026.12.20.3', '2026.12.20.5'),
      _item('bilibili', '哔哩哔哩', '2026.12.20.4', '2026.12.20.6'),
    ],
  );
  _check('发现 N 个更新', twoUpdates.headline == '发现 2 个更新',
      twoUpdates.headline);
  _check('hasUpdates 为真', twoUpdates.hasUpdates);
  _check(
    '明细行按顺序列出',
    twoUpdates.detailLines.join(' | ') ==
        '网易云音乐 2026.12.20.3 → 2026.12.20.5 | 哔哩哔哩 2026.12.20.4 → 2026.12.20.6',
    twoUpdates.detailLines.join(' | '),
  );
  _check('有更新时 failureNote 仍为 null', twoUpdates.failureNote == null);

  const allFailed = PluginUpdateSummary(
    checked: 1,
    updates: [],
    failedNames: ['网易云音乐'],
  );
  _check('全部失败：暂时无法检查更新', allFailed.headline == '暂时无法检查更新',
      allFailed.headline);
  _check('失败说明', allFailed.failureNote == '网易云音乐 检查失败',
      allFailed.failureNote ?? 'null');

  const partialFailed = PluginUpdateSummary(
    checked: 2,
    updates: [],
    failedNames: ['网易云音乐'],
  );
  _check('部分失败：不说全部已是最新', partialFailed.headline == '其余插件已是最新',
      partialFailed.headline);

  final failedWithUpdate = PluginUpdateSummary(
    checked: 2,
    updates: [_item('bilibili', '哔哩哔哩', '2026.12.20.4', '2026.12.20.6')],
    failedNames: const ['网易云音乐'],
  );
  _check('有更新又有失败：仍报发现更新',
      failedWithUpdate.headline == '发现 1 个更新', failedWithUpdate.headline);
  _check('有更新又有失败：保留失败说明',
      failedWithUpdate.failureNote == '网易云音乐 检查失败',
      failedWithUpdate.failureNote ?? 'null');

  // 3) 全部更新结果文案
  _check('空结果', summarizePluginUpdateOutcomes(const []) == '没有可更新的插件');
  final allOk = summarizePluginUpdateOutcomes(const [
    PluginUpdateOutcome(
        name: '网易云音乐', fromVersion: '2026.12.20.3', toVersion: '2026.12.20.5'),
    PluginUpdateOutcome(
        name: '哔哩哔哩', fromVersion: '2026.12.20.4', toVersion: '2026.12.20.6'),
  ]);
  _check(
    '全部更新成功文案',
    allOk == '已更新 2 个插件：网易云音乐 → v2026.12.20.5、哔哩哔哩 → v2026.12.20.6',
    allOk,
  );
  final mixed = summarizePluginUpdateOutcomes(const [
    PluginUpdateOutcome(
        name: '网易云音乐', fromVersion: '2026.12.20.3', toVersion: '2026.12.20.5'),
    PluginUpdateOutcome(name: '哔哩哔哩', fromVersion: '2026.12.20.4', toVersion: null),
  ]);
  _check(
    '部分失败文案',
    mixed == '已更新 1 个插件：网易云音乐 → v2026.12.20.5；更新失败：哔哩哔哩（已保持原版）',
    mixed,
  );
  final noneOk = summarizePluginUpdateOutcomes(const [
    PluginUpdateOutcome(name: '哔哩哔哩', fromVersion: '2026.12.20.4', toVersion: null),
  ]);
  _check('全部失败文案', noneOk == '更新失败：哔哩哔哩（已保持原版）', noneOk);

  // 4) 更新 / 卸载后收窄旧汇总
  final before = PluginUpdateSummary(
    checked: 2,
    updates: [
      _item('netease', '网易云音乐', '2026.12.20.3', '2026.12.20.5'),
      _item('bilibili', '哔哩哔哩', '2026.12.20.4', '2026.12.20.6'),
    ],
  );
  // 网易云已装完（availableUpdate 清空），哔哩哔哩还待更新。
  final narrowed = reconcilePluginUpdateSummary(before, availableUpdateById: {
    'netease': null,
    'bilibili': '2026.12.20.6',
  });
  _check('收窄后只剩未装的那项',
      narrowed.updates.length == 1 && narrowed.updates.single.id == 'bilibili');
  _check('收窄后标题随数量变化', narrowed.headline == '发现 1 个更新',
      narrowed.headline);

  // 两个都装完：收窄成「全部已是最新」。
  final done = reconcilePluginUpdateSummary(before, availableUpdateById: {
    'netease': null,
    'bilibili': null,
  });
  _check('全部装完后不再显示更新',
      !done.hasUpdates && done.headline == '全部已是最新', done.headline);

  // 插件被卸载：id 不在当前条目里，同样丢弃。
  final removed = reconcilePluginUpdateSummary(before, availableUpdateById: {
    'netease': '2026.12.20.5',
  });
  _check('已卸载的插件从汇总移除',
      removed.updates.length == 1 && removed.updates.single.id == 'netease');

  // 远端又出了更新的版本：旧汇总的 newVersion 对不上，丢弃等下次检查刷新。
  final changed = reconcilePluginUpdateSummary(before, availableUpdateById: {
    'netease': '2026.12.20.7',
    'bilibili': '2026.12.20.6',
  });
  _check('版本变化的旧项被丢弃',
      changed.updates.length == 1 && changed.updates.single.id == 'bilibili');

  // 完全一致：原样返回同一对象（不产生多余重建）。
  final same = reconcilePluginUpdateSummary(before, availableUpdateById: {
    'netease': '2026.12.20.5',
    'bilibili': '2026.12.20.6',
  });
  _check('完全一致原样返回', identical(same, before));

  print('PASS_TOTAL=$_pass FAIL_TOTAL=$_fail');
  if (_fail > 0) {
    exitCode = 1;
  }
}