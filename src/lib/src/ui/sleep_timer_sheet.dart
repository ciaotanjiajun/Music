import 'adaptive.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../state/sleep_timer_controller.dart';
import 'touch_feedback.dart';

/// 定时关闭面板（参考网易云音乐）：
/// - 顶部主卡片：「选择时间」总开关 + 6 个圆形时长 + 「自定义」；
/// - 开启「智能关闭」后，主卡片切换为「把手机放在枕边」引导图；
/// - 中部卡片：「智能关闭」开关，Android 按睡眠声音动态调整定时；
/// - 底部：「播完整首歌再停止播放」圆形勾选。
///
/// 与旧版列表的区别：入口一眼可见、触控目标 ≥ 44dp，圆形时长一行排完不换行。
class SleepTimerSheet extends StatefulWidget {
  const SleepTimerSheet({super.key});

  static Future<void> show(BuildContext context) => showAdaptiveSheet(
        context: context,
        isScrollControlled: true,
        desktopScrollable: false,
        showDragHandle: false,
        backgroundColor: Colors.transparent,
        barrierColor: Colors.black54,
        builder: (_) => const SleepTimerSheet(),
      );

  @override
  State<SleepTimerSheet> createState() => _SleepTimerSheetState();
}

class _SleepTimerSheetState extends State<SleepTimerSheet> {
  static const _presets = [10, 20, 30, 45, 60, 90];

  /// 主卡片固定高度：同时覆盖手动卡片（含提示行占位）与枕边引导图的最大高度，
  /// 切换智能关闭、倒计时或待暂停时卡片与底部内容都不再跳动。
  static const double _mainCardHeight = 228;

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
    if (t.countdownActive && t.countdownTotal > Duration.zero) {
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

    final countdownOn = timer.countdownActive;
    final pendingFinish = timer.pendingFinishCurrentTrack;
    final sleepSoundMode = timer.usesSleepSound;
    final smartActive = timer.showSmartGuide;
    final showTimeCard = timer.showTimeCard;
    final finishLocked = timer.finishCurrentTrackLocked ||
        timer.finishCurrentTrack && timer.autoSleepEnabled;
    final finishSelected = timer.finishCurrentTrack || finishLocked;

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

                  // —— 卡片 1：选择时间 / 「枕边」引导共用固定卡位 ——
                  // 用 Visibility(maintainSize) 让两种内容同时参与布局，
                  // 切换智能关闭时只交叉显隐、不改变卡片高度与下方间距。
                  _card(
                    scheme,
                    key: const ValueKey('sleep-main-card'),
                    padding: EdgeInsets.zero,
                    child: SizedBox(
                      height: _mainCardHeight,
                      child: Stack(
                        alignment: Alignment.topCenter,
                        children: [
                          Visibility(
                            key: const ValueKey('sleep-time-card'),
                            visible: showTimeCard,
                            maintainState: true,
                            maintainAnimation: true,
                            maintainSize: true,
                            child: Padding(
                              padding:
                                  const EdgeInsets.fromLTRB(18, 14, 18, 12),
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
                                          final t = context
                                              .read<SleepTimerController>();
                                          if (on) {
                                            t.startCountdown(Duration(
                                                minutes: _selectedMinutes));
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
                                                    final t = context.read<
                                                        SleepTimerController>();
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
                                    color: scheme.outlineVariant
                                        .withValues(alpha: 0.5),
                                  ),
                                  InkWell(
                                    borderRadius: BorderRadius.circular(14),
                                    onTap: _openCustomDialog,
                                    child: SizedBox(
                                      height: 50,
                                      child: Center(
                                        child: Text(
                                          _customSelected
                                              ? '自定义 | $_selectedMinutes 分钟'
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
                                  SizedBox(
                                    height: 18,
                                    child: Visibility(
                                      visible: countdownOn || pendingFinish,
                                      maintainState: true,
                                      maintainAnimation: true,
                                      maintainSize: true,
                                      child: Text(
                                        timer.panelHintText,
                                        textAlign: TextAlign.center,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: scheme.primary,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          Visibility(
                            key: const ValueKey('sleep-guide-card'),
                            visible: smartActive,
                            maintainState: true,
                            maintainAnimation: true,
                            maintainSize: true,
                            child: Padding(
                              padding:
                                  const EdgeInsets.fromLTRB(18, 18, 18, 18),
                              child: _smartGuideContent(scheme),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),

                  // —— 卡片 2：智能关闭 ——
                  // 状态合并到副标题一行；不再因开启而临时插入状态行/滑杆，
                  // 保证卡片与下方选项的间距在开关前后完全一致。
                  _card(
                    scheme,
                    key: const ValueKey('sleep-smart-card'),
                    padding: const EdgeInsets.fromLTRB(18, 12, 12, 10),
                    child: SizedBox(
                      height: 76,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SizedBox(
                            height: 48,
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    '智能关闭',
                                    style: text.titleMedium?.copyWith(
                                      fontWeight: FontWeight.w800,
                                      fontSize: 17,
                                    ),
                                  ),
                                ),
                                Switch(
                                  value: timer.autoSleepEnabled,
                                  onChanged: (on) async {
                                    final t =
                                        context.read<SleepTimerController>();
                                    final messenger =
                                        ScaffoldMessenger.of(context);
                                    final ok = await t.setAutoSleep(
                                      on,
                                      threshold: Duration(
                                          minutes: _idleMinutes.round()),
                                    );
                                    if (!mounted) return;
                                    if (on && !ok) {
                                      messenger.showSnackBar(
                                        SnackBar(
                                          content: Text(t.lastAction ??
                                              '需要麦克风权限才能使用智能关闭'),
                                        ),
                                      );
                                    }
                                    setState(() {});
                                  },
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 4),
                          // Android 睡眠声音模式不显示滑杆，但仍保留固定高度占位，
                          // 保证卡片与底部胶囊坐标在 Android 与桌面端、各状态下完全一致。
                          SizedBox(
                            height: 24,
                            child: Visibility(
                              visible: !sleepSoundMode,
                              maintainState: true,
                              maintainAnimation: true,
                              maintainSize: true,
                              child: SliderTheme(
                                data: SliderTheme.of(context).copyWith(
                                  trackHeight: 3,
                                  thumbShape: const RoundSliderThumbShape(
                                      enabledThumbRadius: 6),
                                  overlayShape: const RoundSliderOverlayShape(
                                      overlayRadius: 12),
                                ),
                                child: Slider(
                                  value: _idleMinutes,
                                  min: 10,
                                  max: 60,
                                  divisions: 10,
                                  onChangeEnd: timer.autoSleepEnabled
                                      ? (v) => context
                                          .read<SleepTimerController>()
                                          .setAutoSleep(
                                            true,
                                            threshold:
                                                Duration(minutes: v.round()),
                                          )
                                      : null,
                                  onChanged: timer.autoSleepEnabled
                                      ? (v) => setState(() =>
                                          _idleMinutes = v.roundToDouble())
                                      : null,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),

                  // —— 底部：播完整首歌再停止（官方 ChoiceChip）——
                  // 手动与智能关闭模式下始终显示并参与布局；智能关闭时固定选中且不可取消。
                  SizedBox(
                    height: 44,
                    child: Center(
                      child: SizedBox(
                        width: 236,
                        height: 40,
                        child: ChoiceChip(
                          key: const ValueKey('sleep-after-current'),
                          label: const SizedBox(
                            width: double.infinity,
                            child: Center(child: Text('播完整首歌再停止播放')),
                          ),
                          selected: finishSelected,
                          onSelected: finishLocked
                              ? null
                              : (_) {
                                  TouchFeedback.fire(TouchHaptic.selection);
                                  context
                                      .read<SleepTimerController>()
                                      .toggleFinishCurrentTrack();
                                },
                          showCheckmark: true,
                          shape: const StadiumBorder(),
                          selectedColor: scheme.primaryContainer,
                          disabledColor: scheme.primaryContainer,
                          backgroundColor: scheme.surfaceContainerHigh,
                          side: BorderSide.none,
                          checkmarkColor: scheme.onPrimaryContainer,
                          labelStyle: TextStyle(
                            fontSize: 14.5,
                            fontWeight: finishSelected
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: finishSelected
                                ? scheme.onPrimaryContainer
                                : scheme.onSurface,
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                          materialTapTargetSize:
                              MaterialTapTargetSize.shrinkWrap,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _smartGuideContent(ColorScheme scheme) {
    return Column(
      children: [
        SizedBox(
          width: 190,
          height: 130,
          child: CustomPaint(
            painter: _SmartSleepPainter(color: scheme.primary),
          ),
        ),
        const SizedBox(height: 12),
        Text(
          '把手机放在枕边',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            color: scheme.onSurface,
          ),
        ),
      ],
    );
  }

  Widget _card(
    ColorScheme scheme, {
    Key? key,
    required Widget child,
    EdgeInsetsGeometry padding = const EdgeInsets.fromLTRB(18, 14, 18, 10),
  }) {
    return Container(
      key: key,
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
    return ChoiceChip(
      key: ValueKey('sleep-minute-$minutes'),
      label: SizedBox(
        width: size,
        height: size,
        child: Center(child: Text('$minutes')),
      ),
      selected: selected,
      onSelected: (_) {
        TouchFeedback.fire(TouchHaptic.selection);
        onTap();
      },
      showCheckmark: false,
      shape: const CircleBorder(),
      selectedColor: scheme.primaryContainer,
      backgroundColor: scheme.surfaceContainerHighest,
      side: BorderSide.none,
      clipBehavior: Clip.antiAlias,
      labelPadding: EdgeInsets.zero,
      padding: EdgeInsets.zero,
      labelStyle: TextStyle(
        fontSize: 14,
        fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
        color: selected ? scheme.onPrimaryContainer : scheme.onSurfaceVariant,
      ),
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: VisualDensity.standard,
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
}

/// 播放页与歌词页共用的顶部定时状态胶囊。
///
/// 文案统一来自 [SleepTimerController.statusCapsuleText]：手动倒计时显示
/// 剩余时间，等待当前曲播完显示「播完整首歌后暂停」，智能关闭显示
/// [SleepTimerController.smartStatusText]。
class SleepTimerCapsule extends StatelessWidget {
  const SleepTimerCapsule({super.key});

  @override
  Widget build(BuildContext context) {
    final timer = context.watch<SleepTimerController>();
    if (!timer.active) return const SizedBox.shrink();
    final label = timer.statusCapsuleText;
    if (label.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return IgnorePointer(
      key: const ValueKey('sleep-timer-capsule'),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          decoration: BoxDecoration(
            color: scheme.primaryContainer,
            borderRadius: BorderRadius.circular(999),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.18),
                blurRadius: 12,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Text(
            label,
            key: const ValueKey('sleep-timer-capsule-text'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: scheme.onPrimaryContainer,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }
}

/// 智能关闭引导图：横放的手机 + 枕头，使用当前莫奈主题色描边。
/// 属于装饰插画，Material 3 没有等价官方组件，保留 CustomPainter 自绘。
class _SmartSleepPainter extends CustomPainter {
  const _SmartSleepPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.4
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final fill = Paint()..color = color.withValues(alpha: 0.13);

    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);

    final pillow = RRect.fromRectAndRadius(
      Rect.fromCenter(center: const Offset(0, 42), width: 190, height: 44),
      const Radius.circular(18),
    );
    canvas.drawRRect(pillow, fill);
    canvas.drawRRect(pillow, stroke);

    // 手机微微倾斜地靠在枕头上。
    canvas.save();
    canvas.translate(-8, -10);
    canvas.rotate(-0.12);
    final phone = RRect.fromRectAndRadius(
      Rect.fromCenter(center: Offset.zero, width: 138, height: 68),
      const Radius.circular(13),
    );
    canvas.drawRRect(phone, fill);
    canvas.drawRRect(phone, stroke);

    final screen = RRect.fromRectAndRadius(
      Rect.fromCenter(center: const Offset(-10, 0), width: 94, height: 42),
      const Radius.circular(7),
    );
    canvas.drawRRect(
      screen,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4
        ..strokeCap = StrokeCap.round,
    );
    final speaker = RRect.fromRectAndRadius(
      Rect.fromCenter(center: const Offset(50, 0), width: 11, height: 26),
      const Radius.circular(5.5),
    );
    canvas.drawRRect(
      speaker,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4
        ..strokeCap = StrokeCap.round,
    );
    canvas.restore();

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _SmartSleepPainter oldDelegate) =>
      oldDelegate.color != color;
}

/// 选中进度构建器：背景、边框、勾选图标与文字共用同一个 0→1 进度，
/// 统一 180ms decelerate，首次构建直接落位。
