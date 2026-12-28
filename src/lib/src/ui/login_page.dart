import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../framework/ipc/json_rpc.dart';
import '../framework/source/music_source.dart';
import '../framework/source/source_exception.dart';
import '../services/saved_cookie_store.dart';
import '../state/auth_controller.dart';
import 'brand_mark.dart';
import 'copy_layout.dart';
import 'page_chrome.dart';
import 'theme.dart' show AppCurve, AppMotion;
import 'touch_feedback.dart';

/// 登录方式页签。
enum LoginMethod { qr, sms, password, cookie }

/// 按插件能力决定展示哪些登录方式。
///
/// 老插件只声明 `auth` 时保留「扫码 / 验证码 / Cookie」三页签；新插件可用
/// `auth.qr` / `auth.sms` / `auth.password` / `auth.cookie` 精确声明，避免展示
/// 它不支持的登录方式。`auth.password` 对应账号密码表单（调用 auth.login.phone）。
List<LoginMethod> loginMethodsForCapabilities(
    bool Function(String capability) supports) {
  final granular = supports('auth.qr') ||
      supports('auth.sms') ||
      supports('auth.password') ||
      supports('auth.cookie');
  if (!granular) {
    return const [LoginMethod.qr, LoginMethod.sms, LoginMethod.cookie];
  }
  return [
    if (supports('auth.qr')) LoginMethod.qr,
    if (supports('auth.sms')) LoginMethod.sms,
    if (supports('auth.password')) LoginMethod.password,
    if (supports('auth.cookie')) LoginMethod.cookie,
  ];
}

/// 登录页：扫码 / 短信验证码 / 密码 / Cookie（Material 3 Expressive 风格）。
class LoginPage extends StatefulWidget {
  const LoginPage({super.key});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage>
    with SingleTickerProviderStateMixin {
  LoginMethod _tab = LoginMethod.qr;
  late final AnimationController _contentController;
  late final CurvedAnimation _contentCurve;
  late final Animation<Offset> _contentSlide;
  bool _disableAnimations = false;

  @override
  void initState() {
    super.initState();
    _contentController = AnimationController(
      vsync: this,
      duration: AppMotion.tab,
      value: 1,
    );
    _contentCurve = CurvedAnimation(
      parent: _contentController,
      curve: AppCurve.decelerate,
      reverseCurve: AppCurve.accelerate,
    );
    _contentSlide = Tween<Offset>(
      begin: const Offset(0, 0.02),
      end: Offset.zero,
    ).animate(_contentCurve);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _disableAnimations =
        MediaQuery.maybeOf(context)?.disableAnimations ?? false;
  }

  @override
  void dispose() {
    _contentCurve.dispose();
    _contentController.dispose();
    super.dispose();
  }

  void _selectTab(LoginMethod method) {
    if (_tab == method) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _tab = method);
    // 仅重播内容区 240ms decelerate 淡入/轻微上移，IndexedStack 子树保持不变，
    // 扫码状态不丢；目标页在同一帧完成挂载。
    if (_disableAnimations) {
      _contentController.value = 1;
    } else {
      _contentController.forward(from: 0);
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final auth = context.watch<AuthController>();
    final methods = loginMethodsForCapabilities(auth.api.supports);
    final selected = methods.contains(_tab)
        ? _tab
        : (methods.isEmpty ? LoginMethod.qr : methods.first);
    _tab = selected;
    final selectedIndex = methods.isEmpty ? 0 : methods.indexOf(selected);
    final syncCopy =
        auth.api.supports('playlist') ? '登录账号，同步你的歌单与每日推荐' : '登录账号，同步你的账号资料与推荐';
    return Scaffold(
      body: Container(
        // MD3：纯色 surface 打底，不用渐变（渐变已按用户口径移除）。
        // 背景铺满状态栏 / 挖孔区域，但主体必须避开顶部安全区。
        color: scheme.surface,
        child: SafeArea(
          top: true,
          bottom: false,
          child: LayoutBuilder(
            builder: (context, constraints) {
              // constraints 已扣除顶部安全区；最小高度还要扣除顶部 24 与
              // 底部 24 + 手势条安全区，避免居中时把 BrandMark 又顶进挖孔区。
              final minH =
                  constraints.maxHeight - 24 - pageBottomInset(context, 24);
              return SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(
                    24, 24, 24, pageBottomInset(context, 24)),
                // 撑满整行宽度，让滚动条贴窗口右缘，避免错位。
                child: SizedBox(
                  width: constraints.maxWidth - 48 < 0
                      ? 0
                      : constraints.maxWidth - 48,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: minH < 0 ? 0 : minH),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 440),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            // 品牌块：MD3 tonal 纯色（primaryContainer）+ 音符，无渐变
                            const BrandMark(),
                            const SizedBox(height: 16),
                            Text('音乐',
                                style: text.headlineMedium
                                    ?.copyWith(fontWeight: FontWeight.w800)),
                            const SizedBox(height: 6),
                            Text(syncCopy,
                                style: text.bodyMedium
                                    ?.copyWith(color: scheme.onSurfaceVariant)),
                            const SizedBox(height: 24),

                            // 胶囊切换：按当前插件能力展示登录方式；滑块与文字高亮由同一个
                            // 240ms decelerate 进度驱动，等宽槽位不因字重切换抖动。
                            if (methods.isNotEmpty)
                              Container(
                                padding: const EdgeInsets.all(4),
                                decoration: BoxDecoration(
                                  color: scheme.surfaceContainerHighest,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: _LoginMethodSwitch(
                                  methods: methods,
                                  selectedIndex: selectedIndex,
                                  labelOf: _methodLabel,
                                  scheme: scheme,
                                  onSelected: _selectTab,
                                ),
                              ),
                            if (methods.isNotEmpty) const SizedBox(height: 20),

                            Card(
                              color: scheme.surfaceContainerHigh,
                              clipBehavior: Clip.antiAlias,
                              shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(32)),
                              child: SizedBox(
                                width: double.infinity,
                                // 用 IndexedStack 保留登录组件状态：切换立即完成，
                                // 扫码不会因为切走再切回而重新拉取二维码。
                                child: FadeTransition(
                                  opacity: _contentCurve,
                                  child: SlideTransition(
                                    position: _contentSlide,
                                    child: IndexedStack(
                                      index: selectedIndex,
                                      alignment: Alignment.topCenter,
                                      children: methods.isEmpty
                                          ? const [
                                              QrLoginTab(key: ValueKey('qr'))
                                            ]
                                          : [
                                              for (final m in methods)
                                                _methodWidget(m,
                                                    active: m == selected),
                                            ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(height: 16),
                            // 游客入口：不登录也能用
                            TextButton.icon(
                              onPressed: () {
                                final nav = Navigator.of(context);
                                if (nav.canPop()) nav.pop();
                              },
                              icon: const Icon(Icons.explore_outlined),
                              label: const Text('先逛逛，稍后登录'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  String _methodLabel(LoginMethod method) => switch (method) {
        LoginMethod.qr => '扫码',
        LoginMethod.sms => '验证码',
        LoginMethod.password => '密码',
        LoginMethod.cookie => 'Cookie',
      };

  Widget _methodWidget(LoginMethod method, {bool active = false}) =>
      switch (method) {
        LoginMethod.qr => const QrLoginTab(key: ValueKey('qr')),
        LoginMethod.sms => const SmsLoginTab(key: ValueKey('sms')),
        LoginMethod.password =>
          const PasswordLoginTab(key: ValueKey('password')),
        LoginMethod.cookie =>
          CookieLoginTab(key: ValueKey('ck'), active: active),
      };
}

/// 登录方式分段：选中胶囊位置、文字颜色与字重全部由同一个 AnimationController
/// 进度驱动；槽位等宽固定，切换/快速连点都不会让标签发生位移。
class _LoginMethodSwitch extends StatefulWidget {
  const _LoginMethodSwitch({
    required this.methods,
    required this.selectedIndex,
    required this.labelOf,
    required this.scheme,
    required this.onSelected,
  });

  final List<LoginMethod> methods;
  final int selectedIndex;
  final String Function(LoginMethod) labelOf;
  final ColorScheme scheme;
  final ValueChanged<LoginMethod> onSelected;

  @override
  State<_LoginMethodSwitch> createState() => _LoginMethodSwitchState();
}

class _LoginMethodSwitchState extends State<_LoginMethodSwitch>
    with SingleTickerProviderStateMixin {
  late final AnimationController _anim;
  double _from = 0;
  double _to = 0;
  bool _disableAnimations = false;

  double get _current {
    final eased = AppCurve.decelerate.transform(_anim.value);
    return (_from + (_to - _from) * eased).clamp(0.0, 1.0);
  }

  @override
  void initState() {
    super.initState();
    _anim = AnimationController(
      vsync: this,
      duration: AppMotion.tab,
      value: 1.0,
    );
    _to = _normalized(widget.selectedIndex);
    _from = _to;
  }

  double _normalized(int index) {
    final max = widget.methods.length - 1;
    if (max <= 0) return 0;
    return index.clamp(0, max) / max;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _disableAnimations =
        MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    if (_disableAnimations) {
      _anim.stop();
      _anim.value = 1.0;
      _to = _normalized(widget.selectedIndex);
      _from = _to;
    }
  }

  @override
  void didUpdateWidget(covariant _LoginMethodSwitch oldWidget) {
    super.didUpdateWidget(oldWidget);
    final structureChanged =
        oldWidget.methods.length != widget.methods.length ||
            !listEquals(oldWidget.methods, widget.methods);
    final target = _normalized(widget.selectedIndex);
    if (structureChanged) {
      _anim.stop();
      _anim.value = 1.0;
      _to = target;
      _from = target;
      return;
    }
    if (oldWidget.selectedIndex != widget.selectedIndex) {
      if (_disableAnimations) {
        _anim.stop();
        _anim.value = 1.0;
        _to = target;
        _from = target;
        return;
      }
      _from = _current;
      _to = target;
      _anim.forward(from: 0.0);
    }
  }

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = widget.scheme;
    final count = widget.methods.length;
    final radius = BorderRadius.circular(999);
    return SizedBox(
      height: 44,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final slot = constraints.maxWidth / count;
          return AnimatedBuilder(
            key: const ValueKey('login-tab-indicator'),
            animation: _anim,
            builder: (context, _) {
              final p = _disableAnimations ? _to : _current;
              final position = p * (count - 1);
              return Stack(
                children: [
                  Positioned(
                    left: slot * position,
                    top: 0,
                    bottom: 0,
                    width: slot,
                    child: IgnorePointer(
                      child: DecoratedBox(
                        key: const ValueKey('login-tab-indicator-block'),
                        decoration: BoxDecoration(
                          color: scheme.primaryContainer,
                          borderRadius: radius,
                        ),
                      ),
                    ),
                  ),
                  Row(
                    children: [
                      for (var i = 0; i < count; i++)
                        Expanded(
                          child: Semantics(
                            key:
                                ValueKey('login-tab-${widget.methods[i].name}'),
                            button: true,
                            selected: widget.selectedIndex == i,
                            child: InkWell(
                              borderRadius: radius,
                              // 选中胶囊与文字高亮由同一进度驱动，禁用默认按压/splash 覆盖。
                              overlayColor: selfDrawnSelectionOverlayWithFocus(
                                scheme.primary.withValues(alpha: 0.14),
                              ),
                              splashFactory: NoSplash.splashFactory,
                              splashColor: Colors.transparent,
                              highlightColor: Colors.transparent,
                              hoverColor: Colors.transparent,
                              focusColor:
                                  scheme.primary.withValues(alpha: 0.14),
                              onTap: () => widget.onSelected(widget.methods[i]),
                              child: SizedBox(
                                height: 44,
                                child: Center(
                                  child: Text(
                                    widget.labelOf(widget.methods[i]),
                                    textAlign: TextAlign.center,
                                    style: TextStyle.lerp(
                                      TextStyle(
                                        fontWeight: FontWeight.w500,
                                        fontSize: 13,
                                        color: scheme.onSurfaceVariant,
                                      ),
                                      TextStyle(
                                        fontWeight: FontWeight.w700,
                                        fontSize: 13,
                                        color: scheme.onPrimaryContainer,
                                      ),
                                      (1.0 - (position - i).abs())
                                          .clamp(0.0, 1.0),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }
}

Future<void> _openExternal(String url) async {
  try {
    final cmd = Platform.isWindows
        ? [
            'cmd',
            ['/c', 'start', '', url]
          ]
        : Platform.isMacOS
            ? [
                'open',
                [url]
              ]
            : [
                'xdg-open',
                [url]
              ];
    await Process.start(cmd[0] as String, cmd[1] as List<String>,
        mode: ProcessStartMode.detached);
  } catch (_) {}
}

// ------------------------------------------------------------- 扫码登录

class _QrChannelSwitch extends StatelessWidget {
  const _QrChannelSwitch({
    required this.channels,
    required this.selectedId,
    required this.onSelected,
  });

  final List<QrChannel> channels;
  final String selectedId;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(999);
    return Container(
      key: const ValueKey('qr-channel-switch'),
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: radius,
      ),
      child: Row(
        children: [
          for (final channel in channels)
            Expanded(
              child: Semantics(
                button: true,
                selected: channel.id == selectedId,
                child: InkWell(
                  key: ValueKey('qr-channel-${channel.id}'),
                  borderRadius: radius,
                  onTap: () => onSelected(channel.id),
                  child: AnimatedContainer(
                    duration: AppMotion.tab,
                    curve: AppCurve.decelerate,
                    height: 36,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: channel.id == selectedId
                          ? scheme.primaryContainer
                          : Colors.transparent,
                      borderRadius: radius,
                    ),
                    child: Text(
                      channel.label,
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: channel.id == selectedId
                            ? FontWeight.w700
                            : FontWeight.w500,
                        color: channel.id == selectedId
                            ? scheme.onPrimaryContainer
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class QrLoginTab extends StatefulWidget {
  const QrLoginTab({super.key});

  @override
  State<QrLoginTab> createState() => _QrLoginTabState();
}

bool _isQrRiskMessage(String message) {
  if (message.contains('安全风险') ||
      message.contains('风控') ||
      message.contains('行为验证') ||
      message.contains('8812') ||
      message.contains('8821') ||
      message.contains('8822')) {
    return true;
  }
  if (message.contains('版本限制') ||
      message.contains('版本受限') ||
      message.contains('版本过低') ||
      message.contains('版本不支持')) {
    return true;
  }
  return message.contains('版本') &&
      (message.contains('限制') ||
          message.contains('受限') ||
          message.contains('过低') ||
          message.contains('升级') ||
          message.contains('不支持'));
}

String _qrFailureHint(String message) =>
    _isQrRiskMessage(message) ? '网易风控拦截，请稍后再试或改用其他登录方式。' : '二维码登录失败，请刷新二维码重试';

class _QrLoginTabState extends State<QrLoginTab> {
  String? _key;
  String? _qrData;
  String? _channel;
  List<QrChannel> _channels = const [];
  String _status = '正在获取二维码…';
  String? _error;
  String? _captchaUrl;
  bool _refreshing = true;
  int _failCount = 0;
  bool _busy = false;
  int _generation = 0;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
  }

  @override
  void dispose() {
    _generation++;
    _poll?.cancel();
    super.dispose();
  }

  String? get _selectedChannelId {
    if (_channels.isEmpty) return _channel;
    for (final channel in _channels) {
      if (channel.id == _channel) return channel.id;
    }
    return _channels.first.id;
  }

  void _selectChannel(String id) {
    if (id == _channel) return;
    _channel = id;
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    final generation = ++_generation;
    _poll?.cancel();
    _poll = null;
    _busy = false;
    _failCount = 0;
    setState(() {
      _key = null;
      _qrData = null;
      _error = null;
      _captchaUrl = null;
      _refreshing = true;
      _status = '正在获取二维码…';
    });
    try {
      final auth = context.read<AuthController>();
      final session = await auth.api.createQr(channel: _channel);
      if (!mounted || generation != _generation) return;
      final hint = session.hint?.trim();
      final channel = session.channel?.trim();
      setState(() {
        _key = session.key;
        _qrData = session.url;
        if (channel != null && channel.isNotEmpty) {
          _channel = channel;
        }
        if (session.channels.isNotEmpty) {
          _channels = List.unmodifiable(session.channels);
        }
        _refreshing = false;
        _failCount = 0;
        _status = hint != null && hint.isNotEmpty
            ? hint
            : '请使用${auth.api.displayName} App 扫码登录';
      });
      _poll =
          Timer.periodic(const Duration(milliseconds: 3000), (_) => _check());
    } on SourceException catch (e) {
      if (!mounted || generation != _generation) return;
      final message = e.message.trim();
      final detail = message.isEmpty ? '获取二维码失败，请检查网络后重试' : message;
      setState(() {
        _refreshing = false;
        _error = detail;
        _status =
            _isQrRiskMessage(detail) ? _qrFailureHint(detail) : '请点击「刷新二维码」重试';
      });
    } catch (e) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _refreshing = false;
        _error = '获取二维码失败，请检查网络后重试';
        _status = '请点击「刷新二维码」重试';
      });
    }
  }

  void _stopPollingWithFailure(String rawMessage,
      {String fallback = '二维码登录失败'}) {
    _poll?.cancel();
    _poll = null;
    final message = rawMessage.trim();
    final detail = message.isEmpty ? fallback : message;
    if (!mounted) return;
    setState(() {
      _error = detail;
      _status = _qrFailureHint(detail);
      _captchaUrl = null;
    });
  }

  Future<void> _check() async {
    final key = _key;
    final generation = _generation;
    if (key == null || _busy) return;
    _busy = true;
    try {
      final auth = context.read<AuthController>();
      final json = await auth.api.qrCheck(key);
      if (!mounted || generation != _generation || key != _key) return;
      _failCount = 0;
      switch (json.status) {
        case QrStatus.waiting:
          // 等待扫码：保持现状。
          break;
        case QrStatus.scanned:
          setState(() {
            _error = null;
            _status = '已扫描，请在手机上点击确认';
          });
        case QrStatus.authorized:
          _poll?.cancel();
          _poll = null;
          setState(() {
            _error = null;
            _status = '登录成功，正在同步账号…';
          });
          // 会话 cookie 由源侧落盘，这里只负责同步账号资料。
          final ok = await auth.onQrLoginSuccess();
          if (!mounted || generation != _generation || key != _key) return;
          if (!ok) {
            setState(() {
              _error = '登录成功但同步账号失败，请重新扫码';
              _status = _error!;
            });
          } else if (Navigator.of(context).canPop()) {
            Navigator.of(context).pop();
          }
        case QrStatus.expired:
          // 二维码过期：自动换新码，无需手动刷新。
          setState(() {
            _error = '二维码已过期，正在自动刷新…';
            _status = _error!;
          });
          await _refresh();
        case QrStatus.failed:
          _stopPollingWithFailure(json.message ?? '',
              fallback: '二维码登录失败，请刷新二维码重试');
      }
    } on SourceException catch (e) {
      if (!mounted || generation != _generation || key != _key) return;
      final message = e.message.trim();
      if (e.verificationUrl == null &&
          (_isQrRiskMessage(message) ||
              e.code == RpcErrorCode.notSupported ||
              e.code == RpcErrorCode.notLoggedIn)) {
        _stopPollingWithFailure(message, fallback: '二维码登录失败，请刷新二维码重试');
      } else {
        _failCount++;
        if (e.verificationUrl != null) {
          // 源侧风控：触发人机验证，打开验证页面完成后继续轮询即可。
          setState(() {
            _captchaUrl = e.verificationUrl;
            _error = '触发人机验证，请在浏览器完成验证后回来\n或改用「Cookie」登录';
            _status = e.message;
          });
        } else if (_failCount >= 3) {
          if (_failCount == 3) {
            // 连续失败：清掉可能已损坏的会话 cookie 后自动重试。
            try {
              await context.read<AuthController>().api.logout();
            } catch (_) {}
            if (!mounted || generation != _generation || key != _key) return;
          }
          setState(() {
            _error = '网络异常，正在自动重试…';
            _status = '网络异常：$e';
          });
        }
        if (_failCount >= 8) {
          // 长时间失败：换个新二维码重新来过。
          _failCount = 0;
          await _refresh();
        }
      }
    } catch (e) {
      if (!mounted || generation != _generation || key != _key) return;
      _failCount++;
      if (_failCount >= 3) {
        setState(() {
          _error = '网络异常，正在自动重试…';
          _status = '网络异常：$e';
        });
      }
    } finally {
      if (generation == _generation) {
        _busy = false;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final key = _key;
    final selectedChannelId = _selectedChannelId;
    return Padding(
      padding: EdgeInsets.fromLTRB(24, 28, 24, pageBottomInset(context, 28)),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (_channels.length > 1) ...[
            _QrChannelSwitch(
              channels: _channels,
              selectedId: selectedChannelId ?? _channels.first.id,
              onSelected: _selectChannel,
            ),
            const SizedBox(height: 12),
          ],
          // 白底圆角二维码卡片（不再使用无变化属性的 AnimatedContainer）
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(28),
            ),
            child: AnimatedSwitcher(
              duration: AppMotion.qrReveal,
              switchInCurve: AppCurve.decelerate,
              switchOutCurve: AppCurve.accelerate,
              transitionBuilder: (child, animation) =>
                  FadeTransition(opacity: animation, child: child),
              child: key != null && (_qrData ?? '').isNotEmpty
                  ? QrImageView(
                      key: ValueKey('qr-image-$_qrData'),
                      data: _qrData!,
                      size: 216,
                      backgroundColor: Colors.white,
                    )
                  : const SizedBox(
                      key: ValueKey('qr-loading'),
                      width: 216,
                      height: 216,
                      child: Center(child: CircularProgressIndicator()),
                    ),
            ),
          ),
          const SizedBox(height: 20),
          if (_error != null)
            Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.errorContainer,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Text(
                _error!.trim(),
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    color: Theme.of(context).colorScheme.onErrorContainer,
                    fontSize: 13,
                    height: 1.35),
              ),
            ),
          Text(_status, textAlign: TextAlign.center),
          const SizedBox(height: 12),
          if (_captchaUrl != null)
            FilledButton.tonalIcon(
              onPressed: () => _openExternal(_captchaUrl!),
              icon: const Icon(Icons.open_in_new_rounded),
              label: const Text('打开验证页面'),
            ),
          TextButton.icon(
            onPressed: _refreshing ? null : _refresh,
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('刷新二维码'),
          ),
        ],
      ),
    );
  }
}

// --------------------------------------------------------- 短信验证码登录

class SmsLoginTab extends StatefulWidget {
  const SmsLoginTab({super.key});

  @override
  State<SmsLoginTab> createState() => _SmsLoginTabState();
}

class _SmsLoginTabState extends State<SmsLoginTab> {
  final _phone = TextEditingController();
  final _code = TextEditingController();
  int _countdown = 0;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    _phone.dispose();
    _code.dispose();
    super.dispose();
  }

  void _snack(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _send() async {
    if (_countdown > 0) return;
    final phone = _phone.text.trim();
    if (phone.length < 11) {
      _snack('请输入正确的手机号');
      return;
    }
    final auth = context.read<AuthController>();
    final ok = await auth.sendSmsCaptcha(phone);
    if (!mounted) return;
    _snack(ok ? '验证码已发送，请注意查收短信' : (auth.error ?? '发送失败，请稍后重试'));
    if (ok) {
      setState(() => _countdown = 60);
      _timer?.cancel();
      _timer = Timer.periodic(const Duration(seconds: 1), (t) {
        if (!mounted) return;
        setState(() {
          _countdown--;
          if (_countdown <= 0) t.cancel();
        });
      });
    }
  }

  Future<void> _submit() async {
    final phone = _phone.text.trim();
    final code = _code.text.trim();
    if (phone.length < 11 || code.length < 4) {
      _snack('请输入手机号与短信验证码');
      return;
    }
    final auth = context.read<AuthController>();
    final ok = await auth.smsLogin(phone, code);
    if (!mounted) return;
    if (!ok) {
      _snack(auth.error ?? '登录失败，请稍后重试');
    } else if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(24, 28, 24, pageBottomInset(context, 28)),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          TextField(
            controller: _phone,
            keyboardType: TextInputType.phone,
            decoration: const InputDecoration(
              labelText: '手机号',
              prefixIcon: Icon(Icons.phone_android_rounded),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _code,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: '短信验证码',
                    prefixIcon: Icon(Icons.password_rounded),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              FilledButton.tonal(
                onPressed: _countdown > 0 ? null : _send,
                child: Text(_countdown > 0 ? '${_countdown}s' : '获取验证码'),
              ),
            ],
          ),
          const SizedBox(height: 24),
          Consumer<AuthController>(
            builder: (context, auth, _) => FilledButton(
              onPressed: auth.loading ? null : _submit,
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(56),
              ),
              child: auth.loading
                  ? const SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Text('登录'),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            '若提示安全风险，请稍后再试或改用扫码、Cookie 等方式登录',
            textAlign: TextAlign.center,
            style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
                fontSize: 12,
                height: 1.35),
          ),
        ],
      ),
    );
  }
}

// --------------------------------------------------------- 账号密码登录

class PasswordLoginTab extends StatefulWidget {
  const PasswordLoginTab({super.key});

  @override
  State<PasswordLoginTab> createState() => _PasswordLoginTabState();
}

class _PasswordLoginTabState extends State<PasswordLoginTab> {
  final _phone = TextEditingController();
  final _password = TextEditingController();
  bool _obscure = true;

  @override
  void dispose() {
    _phone.dispose();
    _password.dispose();
    super.dispose();
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _submit() async {
    final phone = _phone.text.trim();
    final password = _password.text;
    if (phone.length < 11) {
      _snack('请输入正确的手机号');
      return;
    }
    if (password.isEmpty) {
      _snack('请输入密码');
      return;
    }
    final auth = context.read<AuthController>();
    final ok = await auth.phoneLogin(phone, password);
    if (!mounted) return;
    if (!ok) {
      _snack(auth.error ?? '登录失败，请检查手机号与密码');
    } else if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(24, 28, 24, pageBottomInset(context, 28)),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          TextField(
            key: const ValueKey('password-phone'),
            controller: _phone,
            keyboardType: TextInputType.phone,
            textInputAction: TextInputAction.next,
            autofillHints: const [AutofillHints.telephoneNumber],
            decoration: const InputDecoration(
              labelText: '手机号',
              prefixIcon: Icon(Icons.phone_android_rounded),
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            key: const ValueKey('password-value'),
            controller: _password,
            obscureText: _obscure,
            textInputAction: TextInputAction.done,
            autofillHints: const [AutofillHints.password],
            onSubmitted: (_) => _submit(),
            decoration: InputDecoration(
              labelText: '密码',
              prefixIcon: const Icon(Icons.lock_outline_rounded),
              suffixIcon: IconButton(
                tooltip: _obscure ? '显示密码' : '隐藏密码',
                onPressed: () => setState(() => _obscure = !_obscure),
                icon: Icon(_obscure
                    ? Icons.visibility_outlined
                    : Icons.visibility_off_outlined),
              ),
            ),
          ),
          const SizedBox(height: 24),
          Consumer<AuthController>(
            builder: (context, auth, _) => FilledButton(
              key: const ValueKey('password-submit'),
              onPressed: auth.loading ? null : _submit,
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(56),
              ),
              child: auth.loading
                  ? const SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Text('登录'),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            '使用账号绑定的手机号与密码登录',
            style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
                fontSize: 12),
          ),
        ],
      ),
    );
  }
}

// ------------------------------------------------------------- Cookie 登录

class CookieLoginTab extends StatefulWidget {
  const CookieLoginTab({super.key, this.active = true});

  /// 仅在打开 Cookie 页签时请求 `auth.cookie.help`，IndexedStack 预构建不会提前触发。
  final bool active;

  @override
  State<CookieLoginTab> createState() => _CookieLoginTabState();
}

class _CookieLoginTabState extends State<CookieLoginTab> {
  final _cookie = TextEditingController();
  CookieHelp? _help;
  SavedCookie? _saved;
  bool _loaded = false;
  bool _loadingHelp = false;

  @override
  void initState() {
    super.initState();
    if (widget.active) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _ensureLoaded());
    }
  }

  @override
  void didUpdateWidget(covariant CookieLoginTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _ensureLoaded());
    }
  }

  Future<void> _ensureLoaded() async {
    if (_loaded || _loadingHelp || !mounted) return;
    final auth = context.read<AuthController>();
    final api = auth.api;
    _loadingHelp = true;
    final saved = SavedCookieStore.load(api.id);
    CookieHelp? help;
    if (api is CookieAuthSource) {
      try {
        help = await (api as CookieAuthSource).cookieHelp();
      } catch (_) {
        help = null;
      }
    }
    if (!mounted) return;
    setState(() {
      _saved = saved;
      _help = help;
      _loaded = true;
      _loadingHelp = false;
    });
  }

  @override
  void dispose() {
    _cookie.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final auth = context.read<AuthController>();
    final raw = _cookie.text.trim();
    if (raw.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('请粘贴 Cookie')));
      return;
    }
    final ok = await auth.loginWithCookie(raw);
    if (!mounted) return;
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(auth.error ?? 'Cookie 无效或已过期，请重新填写')));
    } else if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _useSaved(SavedCookie saved) async {
    final auth = context.read<AuthController>();
    final ok = await auth.loginWithCookie(saved.cookie);
    if (!mounted) return;
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(auth.error ?? '已保存 Cookie 无效或已过期，请重新填写')));
    } else if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final auth = context.watch<AuthController>();
    final help = _help;
    final summary = cookieSummaryText(
      (help?.summary.trim().isNotEmpty ?? false)
          ? help!.summary.trim()
          : kCookieHelpFallbackSummary,
    );
    final steps = cookieStepLines(
      (help?.steps.trim().isNotEmpty ?? false)
          ? help!.steps.trim()
          : kCookieHelpFallbackSteps,
    );
    final placeholder = (help?.placeholder.trim().isNotEmpty ?? false)
        ? help!.placeholder.trim()
        : kCookieHelpFallbackPlaceholder;
    final saved = _saved;
    return Padding(
      padding: EdgeInsets.fromLTRB(24, 28, 24, pageBottomInset(context, 28)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (saved != null) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: scheme.primaryContainer,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    saved.nickname.isEmpty
                        ? '本机已保存 Cookie'
                        : '本机已保存「${saved.nickname}」的 Cookie',
                    style: TextStyle(
                      color: scheme.onPrimaryContainer,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '保存时间：${formatSavedCookieTime(saved.savedAt)}',
                    style: TextStyle(
                      color: scheme.onPrimaryContainer,
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    maskCookie(saved.cookie),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: scheme.onPrimaryContainer,
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(height: 10),
                  FilledButton.tonalIcon(
                    key: const ValueKey('cookie-use-saved'),
                    onPressed: auth.loading ? null : () => _useSaved(saved),
                    icon: const Icon(Icons.restore_rounded, size: 18),
                    label: const Text('使用已保存 Cookie 登录'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
          ],
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: scheme.secondaryContainer,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.info_outline_rounded,
                    size: 18, color: scheme.onSecondaryContainer),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    summary,
                    key: const ValueKey('cookie-help-summary'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        color: scheme.onSecondaryContainer,
                        fontSize: 13,
                        height: 1.4,
                        fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ),
          if (steps.isNotEmpty) ...[
            const SizedBox(height: 12),
            Column(
              key: const ValueKey('cookie-help-steps'),
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '获取方法：',
                  style: TextStyle(
                      color: scheme.onSurfaceVariant,
                      fontSize: 12.5,
                      height: 1.45,
                      fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 1),
                for (var i = 0; i < steps.length; i++)
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: 12,
                          child: Text(
                            '·',
                            key: ValueKey('cookie-help-step-bullet-$i'),
                            style: TextStyle(
                                color: scheme.onSurfaceVariant,
                                fontSize: 12.5,
                                height: 1.45),
                          ),
                        ),
                        Expanded(
                          child: Text(
                            steps[i],
                            key: ValueKey('cookie-help-step-$i'),
                            style: TextStyle(
                                color: scheme.onSurfaceVariant,
                                fontSize: 12.5,
                                height: 1.45),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 16),
          TextField(
            key: const ValueKey('cookie-input'),
            controller: _cookie,
            minLines: 3,
            maxLines: 6,
            keyboardType: TextInputType.multiline,
            decoration: InputDecoration(
              labelText: 'Cookie',
              hintText: placeholder,
              alignLabelWithHint: true,
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 20),
          Consumer<AuthController>(
            builder: (context, auth, _) => FilledButton(
              key: const ValueKey('cookie-submit'),
              onPressed: auth.loading ? null : _submit,
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(56),
              ),
              child: auth.loading
                  ? const SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Text('登录'),
            ),
          ),
        ],
      ),
    );
  }
}
