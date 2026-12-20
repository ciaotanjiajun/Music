import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../framework/source/music_source.dart';
import '../state/auth_controller.dart';
import 'account_page.dart';
import 'login_page.dart';

/// 用指定插件的认证控制器与在线源包裹路由，避免推入的页面回落到全局网易云源。
Widget wrapAuthRoute(AuthController auth, Widget child) {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AuthController>.value(value: auth),
      Provider<MusicSource>.value(value: auth.api),
    ],
    child: child,
  );
}

Future<T?> pushAuthPage<T>(
  BuildContext context,
  AuthController auth,
  Widget page,
) {
  return Navigator.of(context).push<T>(
    MaterialPageRoute<T>(builder: (_) => wrapAuthRoute(auth, page)),
  );
}

Future<void> openLoginForAuth(BuildContext context, AuthController auth) =>
    pushAuthPage<void>(context, auth, const LoginPage());

Future<void> openAccountForAuth(BuildContext context, AuthController auth) =>
    pushAuthPage<void>(context, auth, const AccountPage());
