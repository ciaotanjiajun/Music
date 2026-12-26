import 'adaptive.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../framework/platform/platform_shell.dart';
import '../state/sleep_timer_controller.dart';
import 'motion.dart';
import 'touch_feedback.dart';

/// 定时关闭面板（参考网易云音乐）：
/// - 顶部主卡片：「选择时间」总开关 + 6 个圆形时长 + 「自定义」；
/// - 开启「智能关闭」后，主卡片切换为「将手机放置在枕头旁」引导图；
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
    final sleepSoundMode = PlatformShell.instance.hasSleepSound;
    final smartActive = timer.autoSleepEnabled && sleepSoundMode;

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

                  // —— 卡片 1：选择时间 / 「枕头旁」引导共用固定卡位 ——
                  // 用 Visibility(maintainSize) 让两种内容同时参与布局，
                  // 切换智能关闭时只交叉显隐、不改变卡片高度与下方间距。
                  _card(
                    scheme,
                    key: const ValueKey('sleep-main-card'),
                    padding: EdgeInsets.zero,
                    // 固定卡高（与选择时间内容自然高度 223dp 一致）：不再依赖
                    // Stack 取两套内容的最大高度，字体/系统字号或隐显切换都不会
                    // 让卡 1 / 卡 2 / 底部选项整体上下移动。
                    child: SizedBox(
                      height: 223,
                      child: Stack(
                        alignment: Alignment.topCenter,
                        children: [
                          Visibility(
                            key: const ValueKey('sleep-time-card'),
                            visible: !smartActive,
                            maintainSize: true,
                            maintainAnimation: true,
                            maintainState: true,
                            child: Padding(
                              padding:
                                  const EdgeInsets.fromLTRB(18, 14, 18, 10),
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
                                      final size =
                                          (cell - 6).clamp(36.0, 46.0);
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
                                              ? '自定义 | ${_selectedMinutes} 分钟'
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
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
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
                          ),
                          Visibility(
                            key: const ValueKey('sleep-guide-card'),
                            visible: smartActive,
                            maintainSize: true,
                            maintainAnimation: true,
                            maintainState: true,
                            child: Padding(
                              padding:
                                  const EdgeInsets.fromLTRB(18, 20, 18, 22),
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
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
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
                                  SizedBox(
                                    height: 17,
                                    child: Text(
                                      timer.autoSleepEnabled
                                          ? (sleepSoundMode
                                              ? timer.smartStatusText
                                              : '无操作 ${_idleMinutes.round()} 分钟后自动暂停')
                                          : (sleepSoundMode
                                              ? '根据睡眠状况动态调整定时'
                                              : '根据无操作状态动态调整定时'),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        height: 1.35,
                                        fontWeight: timer.autoSleepEnabled
                                            ? FontWeight.w600
                                            : FontWeight.w400,
                                        color: timer.autoSleepEnabled
                                            ? scheme.primary
                                            : scheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Switch(
                              value: timer.autoSleepEnabled,
                              onChanged: (on) async {
                                final t = context.read<SleepTimerController>();
                                final ok = await t.setAutoSleep(
                                  on,
                                  threshold:
                                      Duration(minutes: _idleMinutes.round()),
                                );
                                if (!mounted) return;
                                if (on && !ok) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                          t.lastAction ?? '需要麦克风权限才能使用智能关闭'),
                                    ),
                                  );
                                }
                                setState(() {});
                              },
                            ),
                          ],
                        ),
                        if (!sleepSoundMode) ...[
                          const SizedBox(height: 4),
                          SizedBox(
                            height: 24,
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
                                onChanged: timer.autoSleepEnabled
                                    ? (v) => setState(
                                        () => _idleMinutes = v.roundToDouble())
                                    : null,
                                onChangeEnd: timer.autoSleepEnabled
                                    ? (v) => context
                                        .read<SleepTimerController>()
                                        .setAutoSleep(
                                          true,
                                          threshold:
                                              Duration(minutes: v.round()),
                                        )
                                    : null,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 6),

                  // —— 底部：播完整首歌再停止 ——
                  InkWell(
                    key: const ValueKey('sleep-after-current'),
                    borderRadius: BorderRadius.circular(14),
                    // 圆形勾选与文字由同一进度动画驱动，禁用默认按压/splash 覆盖。
                    overlayColor: selfDrawnSelectionOverlayWithFocus(
                      scheme.primary.withValues(alpha: 0.14),
                    ),
                    splashFactory: NoSplash.splashFactory,
                    splashColor: Colors.transparent,
                    highlightColor: Colors.transparent,
                    hoverColor: Colors.transparent,
                    focusColor: scheme.primary.withValues(alpha: 0.14),
                    onTap: () {
                      final t = context.read<SleepTimerController>();
                      if (afterCurrent) {
                        t.cancel();
                      } else {
                        t.startAfterCurrent();
                      }
                      setState(() {});
                    },
                    child: _SelectProgress(
                      selected: afterCurrent,
                      builder: (context, t) {
                        final circleColor = Color.lerp(
                            Colors.transparent, scheme.primary, t)!;
                        final borderColor =
                            Color.lerp(scheme.outline, scheme.primary, t)!;
                        final textStyle = TextStyle.lerp(
                          TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w500,
                            color: scheme.onSurface,
                          ),
                          TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w700,
                            color: scheme.primary,
                          ),
                          t,
                        )!;
                        return Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 12),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Container(
                                width: 22,
                                height: 22,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: circleColor,
                                  border: Border.all(
                                    color: borderColor,
                                    width: 1.6,
                                  ),
                                ),
                                child: Opacity(
                                  opacity: t.clamp(0.0, 1.0),
                                  child: Transform.scale(
                                    scale: 0.75 + 0.25 * t,
                                    child: Icon(Icons.check_rounded,
                                        size: 15, color: scheme.onPrimary),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Text('播完整首歌再停止播放', style: textStyle),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 2),
                  SizedBox(
                    height: 16,
                    child: Center(
                      child: Text(
                        timer.lastAction ?? '',
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: scheme.onSurfaceVariant,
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
          width: 214,
          height: 146,
          child: CustomPaint(
            painter: _SmartSleepPainter(color: scheme.primary),
          ),
        ),
        const SizedBox(height: 14),
        Text(
          '将手机放置在枕头旁',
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
    return Semantics(
      selected: selected,
      button: true,
      label: '$minutes 分钟',
      child: InkResponse(
        onTap: onTap,
        radius: size * 0.62,
        containedInkWell: true,
        borderRadius: BorderRadius.circular(size),
        // 选中圆块与数字高亮由同一进度动画驱动，禁用默认按压/splash 覆盖。
        overlayColor: selfDrawnSelectionOverlayWithFocus(
                      scheme.primary.withValues(alpha: 0.14),
                    ),
        splashFactory: NoSplash.splashFactory,
        splashColor: Colors.transparent,
        highlightColor: Colors.transparent,
        hoverColor: Colors.transparent,
        focusColor: scheme.primary.withValues(alpha: 0.14),
        child: _SelectProgress(
          selected: selected,
          builder: (context, t) {
            final bg = Color.lerp(
                scheme.surfaceContainerHighest, scheme.primaryContainer, t)!;
            final textStyle = TextStyle.lerp(
              TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: scheme.onSurfaceVariant,
              ),
              TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: scheme.onPrimaryContainer,
              ),
              t,
            )!;
            return AnimatedContainer(
              duration: Duration.zero,
              width: size,
              height: size,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: bg,
              ),
              child: Text('$minutes', style: textStyle),
            );
          },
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

/// 智能关闭引导图：横放的手机 + 枕头，使用当前莫奈主题色描边。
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
class _SelectProgress extends StatelessWidget {
  const _SelectProgress({required this.selected, required this.builder});

  final bool selected;
  final Widget Function(BuildContext context, double t) builder;

  @override
  Widget build(BuildContext context) {
    final disable = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    if (disable) return builder(context, selected ? 1.0 : 0.0);
    final value = selected ? 1.0 : 0.0;
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: value, end: value),
      duration: AppMotion.smallState,
      curve: AppCurve.decelerate,
      builder: (context, t, _) => builder(context, t.clamp(0.0, 1.0)),
    );
  }
}
