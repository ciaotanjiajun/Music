/// 账号四态自检（纯 Dart，`dart run tool/verify_auth.dart`）。
///
/// 这段规则不涉及网络、不涉及 Flutter，全是「三个布尔 → 一个状态 → 一句文案 +
/// 一个点击行为」的映射。它出错的代价很具体：**有会话的用户被显示成「未登录」，
/// 于是跑去重新扫码**——2026-12-14 之前的真实缺陷。
///
/// 所以这里不测「代码跑得通」，只测三条底线：
/// 1. 判据顺序（先资料、再 cookie、最后才是未登录）不能反；
/// 2. 离线态**永远不许**把用户导向登录页；
/// 3. 每个状态的文案都是唯一且非空的。
library;

import 'dart:io';

import 'package:music/src/state/auth_phase.dart';

int _pass = 0;
int _fail = 0;

void check(String name, bool ok, [String extra = '']) {
  if (ok) {
    _pass++;
    stdout.writeln('PASS  $name${extra.isEmpty ? '' : '  ($extra)'}');
  } else {
    _fail++;
    stdout.writeln('FAIL  $name${extra.isEmpty ? '' : '  ($extra)'}');
  }
}

AuthPhase phase({
  bool initialized = true,
  bool hasProfile = false,
  bool hasCookie = false,
}) =>
    resolveAuthPhase(
      initialized: initialized,
      hasProfile: hasProfile,
      hasCookie: hasCookie,
    );

void main() {
  // ------------------------------------------------ 判据顺序
  // 有资料就是在线，别的布尔再怎么乱都不影响。
  check('phase.online.basic',
      phase(hasProfile: true) == AuthPhase.online);
  check('phase.online.ignoresCookie',
      phase(hasProfile: true, hasCookie: false) == AuthPhase.online);
  check('phase.online.ignoresNotInitialized',
      phase(hasProfile: true, initialized: false) == AuthPhase.online);

  // 没资料又没确认完 → 启动中（此时界面上通常还是转圈）。
  check('phase.booting', phase(initialized: false) == AuthPhase.booting);
  check('phase.booting.withCookie',
      phase(initialized: false, hasCookie: true) == AuthPhase.booting);

  // 确认完了、有 cookie、没资料 → 离线。**这是本条规则存在的理由。**
  check('phase.offline', phase(hasCookie: true) == AuthPhase.offline);
  check('phase.signedOut', phase() == AuthPhase.signedOut);

  // 穷举 2×2×2：只有 (hasProfile) 那一组能出 online，只有「没资料 + 已确认 +
  // 有 cookie」才是 offline，其余没资料的组合都是 signedOut / booting。
  var combos = 0;
  var onlineCount = 0;
  var offlineCount = 0;
  for (final init in [true, false]) {
    for (final prof in [true, false]) {
      for (final cookie in [true, false]) {
        combos++;
        final p = phase(initialized: init, hasProfile: prof, hasCookie: cookie);
        if (p == AuthPhase.online) onlineCount++;
        if (p == AuthPhase.offline) offlineCount++;
        if (prof) {
          check('matrix.$init.$prof.$cookie.online', p == AuthPhase.online);
        } else if (!init) {
          check('matrix.$init.$prof.$cookie.booting', p == AuthPhase.booting);
        } else if (cookie) {
          check('matrix.$init.$prof.$cookie.offline', p == AuthPhase.offline);
        } else {
          check('matrix.$init.$prof.$cookie.signedOut', p == AuthPhase.signedOut);
        }
      }
    }
  }
  check('matrix.cover8', combos == 8, 'combos=$combos');
  check('matrix.online4', onlineCount == 4, 'online=$onlineCount');
  check('matrix.offline1', offlineCount == 1, 'offline=$offlineCount');

  // ------------------------------------------------ 文案
  check('title.online.nickname',
      authChipTitle(AuthPhase.online, nickname: '漓凪Rinagi') == '漓凪Rinagi');
  check('title.online.emptyNickname',
      authChipTitle(AuthPhase.online, nickname: '') == '已登录');
  check('title.online.blankNickname',
      authChipTitle(AuthPhase.online, nickname: '   ') == '已登录');
  check('title.online.nullNickname',
      authChipTitle(AuthPhase.online) == '已登录');
  check('title.offline', authChipTitle(AuthPhase.offline) == '离线');
  check('title.signedOut', authChipTitle(AuthPhase.signedOut) == '未登录');
  check('title.booting', authChipTitle(AuthPhase.booting) == '正在连接…');

  check('subtitle.offline', authChipSubtitle(AuthPhase.offline) == '账号未确认');
  check('subtitle.online.none', authChipSubtitle(AuthPhase.online) == null);
  check('subtitle.signedOut.none', authChipSubtitle(AuthPhase.signedOut) == null);
  check('subtitle.booting.none', authChipSubtitle(AuthPhase.booting) == null);

  // 远端标题与副标题不许出现「未登录」以外的登录诱导，也不许把两者搞混。
  check('title.offline.notSignedOut',
      authChipTitle(AuthPhase.offline) != authChipTitle(AuthPhase.signedOut));
  check('title.unique',
      {
            authChipTitle(AuthPhase.online, nickname: 'X'),
            authChipTitle(AuthPhase.offline),
            authChipTitle(AuthPhase.signedOut),
            authChipTitle(AuthPhase.booting),
          }.length ==
          4);

  // ------------------------------------------------ 点击行为
  check('action.online', authActionFor(AuthPhase.online) == AuthAction.openAccount);
  check('action.signedOut', authActionFor(AuthPhase.signedOut) == AuthAction.openLogin);
  check('action.booting', authActionFor(AuthPhase.booting) == AuthAction.none);

  // 核心红线：离线态**绝不能**跳登录页；也不能什么都不做（用户会以为卡住）。
  final offlineAction = authActionFor(AuthPhase.offline);
  check('action.offline.notLogin', offlineAction != AuthAction.openLogin);
  check('action.offline.hint', offlineAction == AuthAction.showOfflineHint);
  check('action.offline.notNone', offlineAction != AuthAction.none);

  // ------------------------------------------------ 提示语
  check('hint.notEmpty', kOfflineHint.trim().isNotEmpty);
  check('hint.noLoginWord', !kOfflineHint.contains('登录'));
  check('hint.mentionsAutoRecover',
      kOfflineHint.contains('自动') || kOfflineHint.contains('恢复'));
  check('hint.mentionsLocalOk', kOfflineHint.contains('本地'));

  // ------------------------------------------------ 在线板块的「要登录」话术
  // 离线时不劝人去登录，改口 + 给「重试」；其余态保持原话术。
  const signInText = '登录后可添加到我喜欢的音乐';
  const offlineText = '离线中，暂时加不了喜欢';
  check('needLogin.offline.usesOfflineText',
      authNeedLoginText(AuthPhase.offline, signIn: signInText, offline: offlineText) ==
          offlineText);
  for (final p in [AuthPhase.online, AuthPhase.signedOut, AuthPhase.booting]) {
    check('needLogin.${p.name}.usesSignIn',
        authNeedLoginText(p, signIn: signInText, offline: offlineText) == signInText);
  }
  // 离线话术本身不许再出现「登录」，否则等于换汤不换药。
  check('needLogin.offline.noLoginWord', !offlineText.contains('登录'));
  check('retry.onlyOffline', authWantsRetry(AuthPhase.offline));
  for (final p in [AuthPhase.online, AuthPhase.signedOut, AuthPhase.booting]) {
    check('retry.${p.name}.false', !authWantsRetry(p));
  }

  stdout.writeln('\n${'=' * 56}');
  stdout.writeln('PASS=$_pass  FAIL=$_fail');
  if (_fail > 0) exitCode = 1;
}