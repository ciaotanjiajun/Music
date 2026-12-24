/// 插件批量更新（一键检查更新 / 全部更新）的纯数据与文案规则。
///
/// 本文件不 import Flutter、不碰磁盘、不发网络请求，只负责把 [PluginHost]
/// 检查与安装的结果折叠成插件页顶部「插件更新」卡片要展示的汇总；
/// 可脱离 Flutter 宿主直接验证（`dart run tool/verify_plugin_update_center.dart`）。
library;

/// 单个插件自动更新动作的结果类型。
enum PluginUpdateAction { updated, upToDate, failed, blocked }

/// 自动更新 / 立即检查更新的单插件结果，用于页面提示与最近状态记录。
class PluginUpdateResult {
  const PluginUpdateResult({
    required this.action,
    required this.message,
    this.version,
    this.error,
  });

  factory PluginUpdateResult.updated(String version) => PluginUpdateResult(
        action: PluginUpdateAction.updated,
        message: '已更新到 $version',
        version: version,
      );

  factory PluginUpdateResult.upToDate() => const PluginUpdateResult(
        action: PluginUpdateAction.upToDate,
        message: '已是最新版本',
      );

  factory PluginUpdateResult.failed(String error) => PluginUpdateResult(
        action: PluginUpdateAction.failed,
        message: '自动更新失败：$error',
        error: error,
      );

  factory PluginUpdateResult.blocked(String message) => PluginUpdateResult(
        action: PluginUpdateAction.blocked,
        message: message,
        error: message,
      );

  final PluginUpdateAction action;
  final String message;

  /// 更新成功时的目标版本。
  final String? version;

  /// 失败 / 被阻止时的具体原因。
  final String? error;

  bool get ok =>
      action == PluginUpdateAction.updated ||
      action == PluginUpdateAction.upToDate;

  bool get failed =>
      action == PluginUpdateAction.failed ||
      action == PluginUpdateAction.blocked;
}

/// 一个已发现新版本的插件：插件名 + 当前版本 → 新版本。
class PluginUpdateItem {
  const PluginUpdateItem({
    required this.id,
    required this.name,
    required this.currentVersion,
    required this.newVersion,
  });

  final String id;
  final String name;
  final String currentVersion;
  final String newVersion;

  /// 汇总明细行：`插件名 当前版本 → 新版本`。
  String get label => '$name $currentVersion → $newVersion';
}

/// 一次「一键检查更新」的汇总结果（检查全部已装且具备在线更新能力的插件）。
class PluginUpdateSummary {
  const PluginUpdateSummary({
    required this.checked,
    required this.updates,
    this.failedNames = const <String>[],
  });

  /// 参与本次检查的已装插件数（`canUpdate` 为 true 的条目）。
  final int checked;

  /// 发现的新版本，顺序与已装插件顺序一致。
  final List<PluginUpdateItem> updates;

  /// 检查失败（网络 / 解析失败，无法判断是否有更新）的插件显示名。
  final List<String> failedNames;

  /// 是否有可安装的更新（决定「全部更新」按钮是否出现）。
  bool get hasUpdates => updates.isNotEmpty;

  /// 汇总标题：发现 N 个更新 / 全部已是最新 / 其余插件已是最新（部分失败）/
  /// 暂时无法检查更新（全部失败）/ 没有可在线更新的插件。
  ///
  /// 只要有一个插件检查失败了，就不把没检查到的说成「全部已是最新」：
  /// 全部失败给「暂时无法检查更新」，部分失败给「其余插件已是最新」，
  /// 具体哪个失败看 [failureNote]。
  String get headline {
    if (updates.isNotEmpty) return '发现 ${updates.length} 个更新';
    if (checked == 0) return '没有可在线更新的插件';
    if (failedNames.isEmpty) return '全部已是最新';
    return failedNames.length == checked ? '暂时无法检查更新' : '其余插件已是最新';
  }

  /// 失败项的补充说明；没有失败项时为 null。
  String? get failureNote =>
      failedNames.isEmpty ? null : '${failedNames.join('、')} 检查失败';

  /// 每个可用更新的明细行：`插件名 当前版本 → 新版本`。
  List<String> get detailLines => [for (final u in updates) u.label];
}

/// 单个插件在「全部更新」里的安装结果。
class PluginUpdateOutcome {
  const PluginUpdateOutcome({
    required this.name,
    required this.fromVersion,
    required this.toVersion,
  });

  final String name;
  final String fromVersion;

  /// 更新后的版本；null 表示没装成（下载 / 校验失败，已保持原版）。
  final String? toVersion;

  bool get ok => toVersion != null;
}

/// 「全部更新」的结果文案：
/// `已更新 N 个插件：插件名 → v新版本、…`，失败项另起一句 `更新失败：… · 已保持原版`。
String summarizePluginUpdateOutcomes(List<PluginUpdateOutcome> outcomes) {
  if (outcomes.isEmpty) return '没有可更新的插件';
  final ok = [for (final o in outcomes) if (o.ok) o];
  final failed = [for (final o in outcomes) if (!o.ok) o.name];
  final parts = <String>[];
  if (ok.isNotEmpty) {
    parts.add('已更新 ${ok.length} 个插件：'
        '${ok.map((o) => '${o.name} → v${o.toVersion}').join('、')}');
  }
  if (failed.isNotEmpty) {
    parts.add('更新失败：${failed.join('、')} · 已保持原版');
  }
  return parts.join('；');
}

/// 更新 / 卸载 / 重扫之后，用最新条目状态收窄旧汇总：
/// 只保留仍在装、且 `availableUpdate` 仍等于当时查到的版本的更新项，
/// 避免卡片继续展示已经装完或已卸载的插件。
///
/// [availableUpdateById] 为当前所有已装插件的 `id → availableUpdate`。
PluginUpdateSummary reconcilePluginUpdateSummary(
  PluginUpdateSummary summary, {
  required Map<String, String?> availableUpdateById,
}) {
  final kept = <PluginUpdateItem>[
    for (final u in summary.updates)
      if (availableUpdateById.containsKey(u.id) &&
          availableUpdateById[u.id] == u.newVersion)
        u,
  ];
  if (kept.length == summary.updates.length) return summary;
  return PluginUpdateSummary(
    checked: summary.checked,
    updates: List<PluginUpdateItem>.unmodifiable(kept),
    failedNames: summary.failedNames,
  );
}