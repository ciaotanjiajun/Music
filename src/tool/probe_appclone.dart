// 诊断脚本3：1:1 复刻 App 的 NcmApi._weapi 请求方式（长连接 client、始终带 Cookie 头），
// 按 App 启动→登录页的真实调用顺序跑，尝试复现“网络异常：请切换其他登录方式”（调试用）
import 'dart:convert';

import 'package:music/src/netease/weapi.dart';
import 'package:http/http.dart' as http;

const host = 'https://music.163.com';
const ua =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36';

final client = http.Client(); // 与 App 相同：持久连接
final cookies = <String, String>{};

String cookieHeader() =>
    cookies.entries.map((e) => '${e.key}=${e.value}').join('; ');

void captureCookies(String? setCookie) {
  if (setCookie == null || setCookie.isEmpty) return;
  final parts = setCookie.split(RegExp(r',(?=\s*[A-Za-z_][A-Za-z0-9_]*=)'));
  final nameRe = RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$');
  for (final part in parts) {
    final first = part.trim().split(';').first.trim();
    final eq = first.indexOf('=');
    if (eq <= 0) continue;
    final name = first.substring(0, eq);
    final value = first.substring(eq + 1);
    if (!nameRe.hasMatch(name) || value.isEmpty || value == 'deleted') continue;
    cookies[name] = value;
  }
}

Future<Map<String, dynamic>> weapi(String path,
    [Map<String, dynamic>? payload]) async {
  final body = WeapiCrypto.encrypt(payload ?? const {});
  final uri = Uri.parse('$host/weapi/$path?csrf_token=${cookies['__csrf'] ?? ''}');
  final resp = await client.post(
    uri,
    headers: {
      'User-Agent': ua,
      'Referer': '$host/',
      'Origin': host,
      'Content-Type': 'application/x-www-form-urlencoded',
      'Cookie': cookieHeader(), // 与 App 相同：始终带 Cookie 头（可为空串）
    },
    body: {'params': body['params']!, 'encSecKey': body['encSecKey']!},
  );
  captureCookies(resp.headers['set-cookie']);
  final json = jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
  final code = json['code'] as int? ?? -1;
  const allowed = {200, 800, 801, 802, 803};
  if (!allowed.contains(code)) {
    throw Exception(
        'NcmException(code=$code, msg=${json['msg'] ?? json['message']})');
  }
  return json;
}

Future<void> step(String tag, Future<Map<String, dynamic>> Function() f) async {
  try {
    final j = await f();
    print('  [$tag] OK code=${j['code']}');
  } catch (e) {
    print('  [$tag] ERROR $e');
  }
}

Future<void> main() async {
  print('== App 启动序列 ==');
  await step('nuser/account/get', () => weapi('nuser/account/get'));
  await step('v3/discovery/recommend/songs',
      () => weapi('v3/discovery/recommend/songs'));
  await step('top/playlist', () => weapi('top/playlist', {'limit': '30'}));

  print('== 登录页序列（unikey + 每 3 秒轮询 20 次） ==');
  String key = '';
  await step('login/qrcode/unikey', () async {
    final j = await weapi('login/qrcode/unikey', {'type': '1'});
    key = j['unikey']?.toString() ?? '';
    print('    unikey=$key');
    return j;
  });
  for (var i = 0; i < 20; i++) {
    await Future<void>.delayed(const Duration(seconds: 3));
    await step('qrCheck #$i',
        () => weapi('login/qrcode/client/login', {'key': key, 'type': '1'}));
  }
}
