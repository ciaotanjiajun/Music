import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../state/sleep_timer_controller.dart';

/// 定时关闭面板（参考网易云音乐播放页的定时关闭布局）：
/// - 顶部主卡片：「选择时间」总开关 + 6 个圆形时长 + 「自定义」；
/// - 中部卡片：「智能关闭」独立开关，按无操作 / 睡眠空闲时长自动暂停；
/// - 底部：「播完整首歌再停止播放」圆形勾选。
///
/// 与旧版列表的区别：入口一眼可见、触控目标 ≥ 44dp，圆形时长一行排完不换行。
class SleepTimerSheet extends StatefulWidget {
  const SleepTimerSheet({super.key});

  static Future<void> show(BuildContext context) => showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        barrierColor: Colors.black54,
        builder: (_) => const SleepTimerSheet(),
      );

  @override
  State<SleepTimerSheet> createState() => _SleepTimerSheetState();
}

class _SleepTimerSheetState extends State<SleepTimerSheet> {
  static const _presets = [10, 20, 30, 45, 60, 90];

  int _selectedMinutes = 30;
  bool _customSelected = false;
  double _customMinutes = 20;
  double _idleMinutes = 20;
  bool _seeded = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_seeded) return;
    _seeded = true;
    final t = context.read<SleepTimerController>();
    if (t.mode == SleepMode.countdown && t.countdownTotal > Duration.zero) {
      final m = t.countdownTotal.inMinutes;
      if (m > 0) {
        _selectedMinutes = m;
        if (!_presets.contains(m)) {
          _customSelected = true;
          _customMinutes = m.toDouble();
        }
      }
    }
    _idleMinutes = t.idleThreshold.inMinutes.toDouble().clamp(10, 60);
  }

  @override
  Widget build(BuildContext context) {
    final timer = context.watch<SleepTimerController>();
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final maxH = MediaQuery.sizeOf(context).height * 0.9;

    final countdownOn = timer.mode == SleepMode.countdown;
    final afterCurrent = timer.mode == SleepMode.afterCurrent;

    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxH),
        child: Material(
          color: scheme.surfaceContainerLow,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
          clipBehavior: Clip.antiAlias,
          child: SafeArea(
            top: false,
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                        color: scheme.outlineVariant,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Text(
                      '定时关闭',
                      style: text.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.3,
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),

                  // —— 卡片 1：选择时间 ——
                  _card(
                    scheme,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                '选择时间',
                                style: text.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 18,
                                ),
                              ),
                            ),
                            Switch(
                              value: countdownOn,
                              onChanged: (on) {
                                final t = context.read<SleepTimerController>();
                                if (on) {
                                  t.startCountdown(
                                      Duration(minutes: _selectedMinutes));
                                } else {
                                  t.cancel();
                                }
                                setState(() {});
                              },
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        LayoutBuilder(
                          builder: (context, box) {
                            // 六等分轨道，圆心严格等距；圆径统一，选中只换填充色。
                            final cell = box.maxWidth / 6;
                            final size = (cell - 6).clamp(36.0, 46.0);
                            return Row(
                              children: [
                                for (final m in _presets)
                                  Expanded(
                                    child: Center(
                                      child: _timeCircle(
                                        minutes: m,
                                        size: size,
                                        selected: !_customSelected &&
                                            _selectedMinutes == m,
                                        onTap: () {
                                          final t = context
                                              .read<SleepTimerController>();
                                          setState(() {
                                            _selectedMinutes = m;
                                            _customSelected = false;
                                          });
                                          t.startCountdown(
                                              Duration(minutes: m));
                                        },
                                      ),
                                    ),
                                  ),
                              ],
                            );
                          },
                        ),
                        const SizedBox(height: 14),
                        Divider(
                          height: 1,
                          color: scheme.outlineVariant.withValues(alpha: 0.5),
                        ),
                        InkWell(
                          borderRadius: BorderRadius.circular(14),
                          onTap: _openCustomDialog,
                          child: SizedBox(
                            height: 50,
                            child: Center(
                              child: Text(
                                _customSelected
                                    ? '自定义 · ${_selectedMinutes} 分钟'
                                    : '自定义',
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                  color: _customSelected
                                      ? scheme.primary
                                      : scheme.onSurface,
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          countdownOn
                              ? '剩余 ${_fmt(timer.remaining)} 后自动暂停播放'
                              : afterCurrent
                                  ? '当前歌曲播完后自动暂停播放'
                                  : '选择时长立即开始计时，到点自动暂停',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 12,
                            color: countdownOn || afterCurrent
                                ? scheme.primary
                                : scheme.onSurfaceVariant,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 10),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),

                  // —— 卡片 2：智能关闭（无操作 / 睡眠自动暂停） ——
                  _card(
                    scheme,
                    padding: const EdgeInsets.fromLTRB(18, 12, 12, 8),
                    child: Column(
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '智能关闭',
                                    style: text.titleMedium?.copyWith(
                                      fontWeight: FontWeight.w800,
                                      fontSize: 17,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    '根据无操作 / 睡眠状态动态暂停播放',
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      color: scheme.onSurfaceVariant,
                                      height: 1.35,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Switch(
                              value: timer.autoSleepEnabled,
                              onChanged: (on) {
                                context
                                    .read<SleepTimerController>()
                                    .setAutoSleep(on,
                                        threshold: Duration(
                                            minutes: _idleMinutes.round()));
                                setState(() {});
                              },
                            ),
                          ],
                        ),
                        if (timer.autoSleepEnabled) ...[
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              Text(
                                '无操作 ${_idleMinutes.round()} 分钟后暂停',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: scheme.primary,
                                ),
                              ),
                            ],
                          ),
                          Slider(
                            value: _idleMinutes,
                            min: 10,
                            max: 60,
                            divisions: 10,
                            label: '${_idleMinutes.round()} 分钟',
                            onChanged: (v) => setState(
                                () => _idleMinutes = v.roundToDouble()),
                            onChangeEnd: (v) => context
                                .read<SleepTimerController>()
                                .setAutoSleep(
                                  true,
                                  threshold: Duration(minutes: v.round()),
                                ),
                          ),
                        ] else
                          const SizedBox(height: 4),
                      ],
                    ),
                  ),
                  const SizedBox(height: 6),

                  // —— 底部：播完整首歌再停止 ——
                  InkWell(
                    borderRadius: BorderRadius.circular(14),
                    onTap: () {
                      final t = context.read<SleepTimerController>();
                      if (afterCurrent) {
                        t.cancel();
                      } else {
                        t.startAfterCurrent();
                      }
                      setState(() {});
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 12),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          AnimatedContainer(
                            duration: const Duration(milliseconds: 160),
                            width: 22,
                            height: 22,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: afterCurrent
                                  ? scheme.primary
                                  : Colors.transparent,
                              border: Border.all(
                                color: afterCurrent
                                    ? scheme.primary
                                    : scheme.outline,
                                width: 1.6,
                              ),
                            ),
                            child: afterCurrent
                                ? Icon(Icons.check_rounded,
                                    size: 15, color: scheme.onPrimary)
                                : null,
                          ),
                          const SizedBox(width: 10),
                          Text(
                            '播完整首歌再停止播放',
                            style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: afterCurrent
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                              color: afterCurrent
                                  ? scheme.primary
                                  : scheme.onSurface,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (timer.lastAction != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      timer.lastAction!,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _card(
    ColorScheme scheme, {
    required Widget child,
    EdgeInsetsGeometry padding = const EdgeInsets.fromLTRB(18, 14, 18, 10),
  }) {
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(24),
      ),
      child: child,
    );
  }

  Widget _timeCircle({
    required int minutes,
    required double size,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      selected: selected,
      button: true,
      label: '$minutes 分钟',
      child: InkResponse(
        onTap: onTap,
        radius: size * 0.62,
        containedInkWell: true,
        borderRadius: BorderRadius.circular(size),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
          width: size,
          height: size,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: selected
                ? scheme.primaryContainer
                : scheme.surfaceContainerHighest,
          ),
          child: Text(
            '$minutes',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: selected
                  ? scheme.onPrimaryContainer
                  : scheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openCustomDialog() async {
    var minutes = _customMinutes.round().clamp(5, 180);
    final result = await showDialog<int>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setLocal) {
          final scheme = Theme.of(dialogContext).colorScheme;
          return AlertDialog(
            title: const Text('自定义定时'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(height: 6),
                Text(
                  '$minutes 分钟',
                  style: Theme.of(dialogContext)
                      .textTheme
                      .headlineMedium
                      ?.copyWith(
                        fontWeight: FontWeight.w800,
                        color: scheme.primary,
                      ),
                ),
                const SizedBox(height: 8),
                Slider(
                  value: minutes.toDouble(),
                  min: 5,
                  max: 180,
                  divisions: 35,
                  label: '$minutes 分钟',
                  onChanged: (v) => setLocal(() => minutes = v.round()),
                ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('5 分钟',
                        style: TextStyle(
                            fontSize: 12, color: scheme.onSurfaceVariant)),
                    Text('3 小时',
                        style: TextStyle(
                            fontSize: 12, color: scheme.onSurfaceVariant)),
                  ],
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(minutes),
                child: const Text('开始计时'),
              ),
            ],
          );
        },
      ),
    );
    if (result == null || !mounted) return;
    setState(() {
      _customMinutes = result.toDouble();
      _selectedMinutes = result;
      _customSelected = true;
    });
    context
        .read<SleepTimerController>()
        .startCountdown(Duration(minutes: result));
  }

  String _fmt(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return d.inHours > 0 ? '${d.inHours}:$m:$s' : '$m:$s';
  }
}
