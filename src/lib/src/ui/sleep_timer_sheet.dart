import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../state/sleep_timer_controller.dart';

/// “定时关闭”面板（参考网易云定时播放）：
/// 倒计时 / 播完当前歌曲 / 睡眠自动暂停。
class SleepTimerSheet extends StatefulWidget {
  const SleepTimerSheet({super.key});

  static Future<void> show(BuildContext context) => showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (_) => const SleepTimerSheet(),
      );

  @override
  State<SleepTimerSheet> createState() => _SleepTimerSheetState();
}

class _SleepTimerSheetState extends State<SleepTimerSheet> {
  static const _presets = [15, 30, 45, 60, 90];
  double _customMinutes = 20;
  double _idleMinutes = 20;

  @override
  Widget build(BuildContext context) {
    final timer = context.watch<SleepTimerController>();
    final text = Theme.of(context).textTheme;

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('定时关闭', style: text.titleLarge),
            const SizedBox(height: 4),
            Text(
              timer.active
                  ? timer.mode == SleepMode.countdown
                      ? '剩余 ${_fmt(timer.remaining)} 后自动暂停播放'
                      : '当前歌曲播完后自动暂停播放'
                  : '未开启定时关闭',
              style: text.bodySmall,
            ),
            const SizedBox(height: 12),

            // 不开启
            _option(
              title: '不开启',
              selected: timer.mode == SleepMode.off,
              onTap: () => context.read<SleepTimerController>().cancel(),
            ),
            // 预设时长
            ..._presets.map((m) {
              final d = Duration(minutes: m);
              final selected = timer.mode == SleepMode.countdown &&
                  timer.countdownTotal == d;
              return _option(
                title: '$m 分钟',
                selected: selected,
                onTap: () =>
                    context.read<SleepTimerController>().startCountdown(d),
              );
            }),
            // 自定义时长
            _option(
              title: '自定义：${_customMinutes.round()} 分钟',
              selected: false,
              onTap: () => context
                  .read<SleepTimerController>()
                  .startCountdown(Duration(minutes: _customMinutes.round())),
            ),
            Slider(
              value: _customMinutes,
              min: 5,
              max: 180,
              divisions: 35,
              label: '${_customMinutes.round()} 分钟',
              onChanged: (v) => setState(() => _customMinutes = v),
            ),

            const Divider(height: 24),

            // 播完当前歌曲
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('播完当前歌曲后停止'),
              subtitle: const Text('当前曲目结束后暂停，不再切换下一首'),
              value: timer.mode == SleepMode.afterCurrent,
              onChanged: (on) {
                final t = context.read<SleepTimerController>();
                if (on) {
                  t.startAfterCurrent();
                } else {
                  t.cancel();
                }
              },
            ),

            // 睡眠自动暂停
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('睡眠自动暂停'),
              subtitle: const Text('长时间无鼠标 / 键盘操作，判断已入睡后自动暂停'),
              value: timer.autoSleepEnabled,
              onChanged: (on) {
                final t = context.read<SleepTimerController>();
                t.setAutoSleep(on,
                    threshold: Duration(minutes: _idleMinutes.round()));
                setState(() {});
              },
            ),
            if (timer.autoSleepEnabled) ...[
              Text('无操作 ${_idleMinutes.round()} 分钟后自动暂停',
                  style: text.bodySmall),
              Slider(
                value: _idleMinutes,
                min: 10,
                max: 60,
                divisions: 10,
                label: '${_idleMinutes.round()} 分钟',
                onChanged: (v) => setState(() => _idleMinutes = v),
                onChangeEnd: (v) => context.read<SleepTimerController>().setAutoSleep(
                    true,
                    threshold: Duration(minutes: v.round())),
              ),
            ],

            if (timer.lastAction != null) ...[
              const SizedBox(height: 8),
              Text(timer.lastAction!,
                  style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                      fontSize: 12)),
            ],
          ],
        ),
      ),
    );
  }

  Widget _option({
    required String title,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      title: Text(title),
      trailing: selected
          ? Icon(Icons.check_circle_rounded,
              color: Theme.of(context).colorScheme.primary)
          : null,
      onTap: () {
        onTap();
        setState(() {});
      },
    );
  }

  String _fmt(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return d.inHours > 0 ? '${d.inHours}:$m:$s' : '$m:$s';
  }
}
