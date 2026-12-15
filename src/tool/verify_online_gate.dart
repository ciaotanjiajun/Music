// 在线能力门闸自检：仅插件模式下，插件缺席必须**失败**，不允许静默走内置直连。
//
// 这是「插件就是插件」的契约证据：卸载插件后在线能力不存在，而不是偷偷被内置实现顶上。
// 用法（在 src 目录）：dart run tool/verify_online_gate.dart
import 'dart:io';

import '../lib/src/netease/ncm_api.dart';

Future<void> main() async {
  final api = NcmApi()..requireRemote = true;
  stdout.writeln('requireRemote=${api.requireRemote} remoteMode=${api.remoteMode} '
      'hasLoginCookie=${api.hasLoginCookie} onlineAvailable=${api.onlineAvailable}');

  var failed = false;
  try {
    final key = await api.qrKey();
    stdout.writeln('qrKey 竟然成功：$key');
  } catch (e) {
    failed = true;
    stdout.writeln('qrKey 抛出：$e');
  }
  stdout.writeln('RESULT ${failed ? 'OK' : 'FAIL（在线能力没有被门闸挡住）'}');
  if (!failed) exit(1);
}
