import 'adaptive.dart';
import 'package:flutter/material.dart';

import '../library/equalizer.dart';
import '../state/player_controller.dart';

/// 均衡器面板：Material 3 纯色底部面板，无渐变。
///
/// 10 段 ISO 频率纵向滑杆（-12…+12 dB，1 dB 步进）+ 9 个预设；
/// 交互（选预设/拖滑杆）会自动打开均衡器；开关关闭时保留增益数值但旁路效果。
Future<void> showEqualizerSheet(BuildContext context, PlayerController player) {
  final scheme = Theme.of(context).colorScheme;
  return showAdaptiveSheet<void>(
    context: context,
    isScrollControlled: true,
    desktopScrollable: false,
    backgroundColor: scheme.surfaceContainerHigh,
    builder: (ctx) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(ctx).size.height * 0.88,
        ),
        child: ListenableBuilder(
          listenable: player,
          builder: (context, _) => EqualizerPanel(
            enabled: player.eqEnabled,
            gains: player.eqGains,
            errorText: player.eqError,
            onEnabledChanged: (v) {
              if (v) {
                player.setEqEnabled(true);
              } else {
                player.setEqEnabled(false);
              }
            },
            onPresetSelected: (id) {
              if (!player.eqEnabled) player.setEqEnabled(true);
              player.setEqPreset(id);
            },
            onGainChanged: (i, g) {
              if (!player.eqEnabled) player.setEqEnabled(true);
              player.setEqGain(i, g);
            },
            onReset: () => player.resetEqualizer(),
            onClose: () => Navigator.of(ctx).pop(),
          ),
        ),
      ),
    ),
  );
}

/// 纯展示 + 回调的均衡器面板（不依赖 PlayerController，便于 widget 测试）。
class EqualizerPanel extends StatelessWidget {
  const EqualizerPanel({
    super.key,
    required this.enabled,
    required this.gains,
    this.errorText,
    required this.onEnabledChanged,
    required this.onPresetSelected,
    required this.onGainChanged,
    required this.onReset,
    required this.onClose,
  });

  final bool enabled;
  final List<int> gains;

  /// 系统均衡器应用失败时的简短提示（例如 Android 设备不支持）。
  final String? errorText;
  final ValueChanged<bool> onEnabledChanged;
  final ValueChanged<String> onPresetSelected;
  final void Function(int index, int gain) onGainChanged;
  final VoidCallback onReset;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final g = normalizeEqGains(gains);
    final presetId = matchEqPresetId(g);
    final eqError =
        (errorText?.trim().isNotEmpty ?? false) ? errorText!.trim() : null;
    final bypassLabel = !enabled && eqError != null
        ? eqError
        : '已旁路，保留当前增益数值';
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.graphic_eq_rounded,
                size: 26,
                color: enabled ? scheme.primary : scheme.onSurfaceVariant,
              ),
              const SizedBox(width: 8),
              Text(
                '均衡器',
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                  color: enabled ? scheme.onSurface : scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 10),
              Text(
                eqSummary(enabled, g),
                style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
              ),
            ],
          ),
          const SizedBox(height: 2),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            value: enabled,
            title: const Text('开启均衡器'),
            subtitle: Text(
              enabled ? '正在处理本机播放输出' : bypassLabel,
              style: TextStyle(
                fontSize: 12,
                color: (!enabled && eqError != null)
                    ? scheme.error
                    : scheme.onSurfaceVariant,
              ),
            ),
            onChanged: onEnabledChanged,
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final p in kEqPresets)
                ChoiceChip(
                  label: Text(p.name),
                  selected: presetId == p.id,
                  onSelected: (_) => onPresetSelected(p.id),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Text(
                  '低音',
                  style:
                      TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
                ),
              ),
              Text(
                '单位 dB',
                style:
                    TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
              ),
              Expanded(
                child: Text(
                  '高音',
                  textAlign: TextAlign.end,
                  style:
                      TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < kEqBandCount; i++)
                  _EqBandSlider(
                    label: eqBandLabel(kEqFrequencies[i]),
                    gain: g[i],
                    active: enabled,
                    onChanged: (v) => onGainChanged(i, v.round()),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              OutlinedButton.icon(
                onPressed: (!enabled && isFlatEq(g)) ? null : onReset,
                icon: const Icon(Icons.restart_alt_rounded, size: 18),
                label: const Text('恢复默认'),
              ),
              const SizedBox(width: 12),
              TextButton(
                onPressed: onClose,
                child: const Text('完成'),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '10 段均衡器 · -12…+12 dB\n仅影响本机播放输出，重启后保持',
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
                fontSize: 11, height: 1.4, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

class _EqBandSlider extends StatelessWidget {
  const _EqBandSlider({
    required this.label,
    required this.gain,
    required this.active,
    required this.onChanged,
  });

  final String label;
  final int gain;
  final bool active;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = active ? scheme.primary : scheme.onSurfaceVariant;
    return SizedBox(
      width: 42,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
          SizedBox(
            width: 42,
            height: 156,
            child: RotatedBox(
              quarterTurns: 3,
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 3,
                  thumbShape:
                      const RoundSliderThumbShape(enabledThumbRadius: 7),
                  overlayShape:
                      const RoundSliderOverlayShape(overlayRadius: 14),
                ),
                child: Slider(
                  value: gain.toDouble().clamp(
                        kEqMinGain.toDouble(),
                        kEqMaxGain.toDouble(),
                      ),
                  min: kEqMinGain.toDouble(),
                  max: kEqMaxGain.toDouble(),
                  divisions: kEqDivisions,
                  label: '${eqSignedGain(gain)} dB',
                  onChanged: onChanged,
                ),
              ),
            ),
          ),
          Text(
            eqSignedGain(gain),
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}