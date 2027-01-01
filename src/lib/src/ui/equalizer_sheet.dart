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
    desktopMaxWidth: 500,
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
    return LayoutBuilder(
      builder: (context, constraints) {
        // 窄屏压缩水平内边距，把宽度尽量留给 10 段滑杆。
        final horizontal = constraints.maxWidth < 380 ? 10.0 : 16.0;
        return SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(horizontal, 14, horizontal, 12),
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
                      color: enabled
                          ? scheme.onSurface
                          : scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: enabled,
                title: const Text('开启均衡器'),
                onChanged: onEnabledChanged,
              ),
              if (eqError != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    eqError,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                      color: scheme.error,
                    ),
                  ),
                ),
              const SizedBox(height: 6),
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
              const SizedBox(height: 14),
              // 10 段等宽均分当前可用宽度，任何宽度都不横向滚动、不裁切。
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var i = 0; i < kEqBandCount; i++)
                    Expanded(
                      child: _EqBandSlider(
                        label: eqBandLabel(kEqFrequencies[i]),
                        gain: g[i],
                        active: enabled,
                        onChanged: (v) => onGainChanged(i, v.round()),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 10),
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
            ],
          ),
        );
      },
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
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: double.infinity,
          height: 18,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              label,
              maxLines: 1,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ),
        ),
        SizedBox(
          key: ValueKey('eq-band-$label'),
          width: double.infinity,
          height: 156,
          child: RotatedBox(
            quarterTurns: 3,
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 3,
                thumbShape:
                    const RoundSliderThumbShape(enabledThumbRadius: 7),
                overlayShape:
                    const RoundSliderOverlayShape(overlayRadius: 13),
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
        SizedBox(
          width: double.infinity,
          height: 18,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              eqSignedGain(gain),
              maxLines: 1,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ),
        ),
      ],
    );
  }
}
