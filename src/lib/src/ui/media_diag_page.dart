import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../framework/platform/platform_shell.dart';
import '../services/rust_core.dart';
import '../state/player_controller.dart';

/// 媒体会话诊断页。
///
/// 系统媒体卡（SMTC）出问题时，「看起来没生效」和「真的没发布」在界面上没有
/// 区别。这一页把能让结论落地的四个事实摊开：
/// 1. 会话是否就绪、绑到了哪个窗口句柄；
/// 2. 最近一次上报的 HRESULT（失败码原样给出，不再只是一句"失败"）；
/// 3. 成功 / 失败 / 媒体键事件计数（媒体键有没有真的送进来）；
/// 4. 当前曲目各字段的实际取值，以及 smtc.log 的尾部。
///
/// 全部只读，唯一会改状态的是「重新发布会话」按钮。
class MediaSessionDiagPage extends StatefulWidget {
  const MediaSessionDiagPage({super.key});

  @override
  State<MediaSessionDiagPage> createState() => _MediaSessionDiagPageState();
}

class _MediaSessionDiagPageState extends State<MediaSessionDiagPage> {
  Map<String, int> _diag = const {};
  int _hwnd = 0;
  bool _tray = false;
  bool _mainVisible = true;
  List<String> _log = const [];
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    setState(() => _busy = true);
    final diag = RustCore.smtcDiag();
    final hwnd = RustCore.smtcDiagHwnd();
    final tray = PlatformShell.instance.trayAlive();
    final vis = PlatformShell.instance.mainVisible();
    final path = RustCore.smtcLogPath();
    var lines = <String>[];
    if (path != null) {
      try {
        final f = File(path);
        if (f.existsSync()) {
          final all = await f.readAsLines();
          lines = all.length > 40 ? all.sublist(all.length - 40) : all;
        }
      } catch (_) {}
    }
    if (!mounted) return;
    setState(() {
      _diag = diag;
      _hwnd = hwnd;
      _tray = tray;
      _mainVisible = vis;
      _log = lines;
      _busy = false;
    });
  }

  String _hr(int v) =>
      '0x${(v & 0xFFFFFFFF).toRadixString(16).toUpperCase().padLeft(8, '0')}';

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final player = context.watch<PlayerController>();
    final song = player.current;
    final ready = (_diag['ready'] ?? 0) == 1;
    final lastHr = _diag['lastHr'] ?? 0;
    final ok = _diag['ok'] ?? 0;
    final fail = _diag['fail'] ?? 0;
    final buttons = _diag['buttons'] ?? 0;

    return Scaffold(
      appBar: AppBar(
        title: const Text('媒体会话诊断'),
        actions: [
          IconButton(
            tooltip: '刷新',
            onPressed: _busy ? null : _refresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
        children: [
          _card(
            context,
            children: [
              Row(
                children: [
                  Icon(
                    ready ? Icons.check_circle_rounded : Icons.error_rounded,
                    color: ready ? scheme.primary : scheme.error,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(ready ? '会话已就绪' : '会话未就绪',
                            style: text.titleMedium
                                ?.copyWith(fontWeight: FontWeight.w700)),
                        Text(
                          ready
                              ? '系统媒体卡可以显示本应用，媒体键由系统转给本会话'
                              : '系统未接受本应用的媒体会话，媒体卡与媒体键都不会生效',
                          style: TextStyle(
                              fontSize: 12,
                              color: scheme.onSurfaceVariant,
                              height: 1.5),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const Divider(height: 24),
              _kv(context, '主窗口句柄', _hwnd == 0 ? '未绑定' : _hwnd.toRadixString(16)),
              _kv(context, '最近上报结果',
                  lastHr == 0 ? '无失败记录（0x00000000）' : _hr(lastHr)),
              _kv(context, '上报成功 / 失败', '$ok / $fail'),
              _kv(context, '媒体键事件', '$buttons 次'),
              _kv(context, '托盘图标', _tray ? '已创建' : '未创建'),
              _kv(context, '主窗口', _mainVisible ? '可见' : '已隐藏到托盘'),
            ],
          ),
          const SizedBox(height: 16),
          _card(
            context,
            title: '当前曲目字段',
            children: [
              _kv(context, '歌名', song?.name ?? '（无）'),
              _kv(context, '歌手', song?.artists.join(' / ') ?? '（无）'),
              _kv(context, '专辑', song?.album ?? '（无）'),
              _kv(context, '时长',
                  song == null ? '（无）' : '${(song.durationMs / 1000).round()} s'),
              _kv(context, '封面地址',
                  (song?.coverUrl ?? '').isEmpty ? '（无）' : song!.coverUrl),
            ],
          ),
          const SizedBox(height: 16),
          _card(
            context,
            title: '操作',
            children: [
              Wrap(
                spacing: 12,
                runSpacing: 8,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: () {
                      PlatformShell.instance.mediaInit();
                      _refresh();
                    },
                    icon: const Icon(Icons.restart_alt_rounded),
                    label: const Text('重新发布会话'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () {
                      final buf = StringBuffer()
                        ..writeln('会话就绪=${ready ? 1 : 0}')
                        ..writeln('主窗句柄=${_hwnd.toRadixString(16)}')
                        ..writeln('最近 HRESULT=${_hr(lastHr)}')
                        ..writeln('成功/失败=$ok/$fail')
                        ..writeln('媒体键事件=$buttons')
                        ..writeln('托盘=${_tray ? 1 : 0}')
                        ..writeln('曲目=${song?.name ?? "-"} / ${song?.artists.join("/") ?? "-"}');
                      Clipboard.setData(ClipboardData(text: buf.toString()));
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('诊断信息已复制')),
                      );
                    },
                    icon: const Icon(Icons.copy_all_rounded),
                    label: const Text('复制摘要'),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 16),
          _card(
            context,
            title: '日志尾部（smtc.log）',
            children: [
              if (_log.isEmpty)
                Text('暂无日志（会话从未初始化，或日志文件不可读）',
                    style: TextStyle(
                        fontSize: 12, color: scheme.onSurfaceVariant))
              else
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: SelectableText(
                    _log.join('\n'),
                    style: const TextStyle(
                        fontFamily: 'Consolas', fontSize: 11, height: 1.5),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _card(BuildContext context,
      {String? title, required List<Widget> children}) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Card(
      elevation: 0,
      color: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (title != null) ...[
              Text(title,
                  style: text.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
              const SizedBox(height: 12),
            ],
            ...children,
          ],
        ),
      ),
    );
  }

  Widget _kv(BuildContext context, String k, String v) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 118,
            child: Text(k,
                style: TextStyle(
                    fontSize: 12.5, color: scheme.onSurfaceVariant)),
          ),
          Expanded(
            child: SelectableText(v,
                style: const TextStyle(fontSize: 13, height: 1.45)),
          ),
        ],
      ),
    );
  }
}
