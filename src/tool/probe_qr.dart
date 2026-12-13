// 二维码登录接口探测脚本（调试用，纯 Dart，不依赖 Flutter）
import 'dart:convert';

import 'package:music/src/netease/weapi.dart';
import 'package:http/http.dart' as http;

const host = 'https://music.163.com';
const ua =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36';

Future<Map<String, dynamic>> weapi(String path, Map<String, dynamic> payload,
    Map<String, String> cookies) async {
  final body = WeapiCrypto.encrypt(payload);
  final csrf = cookies['__csrf'] ?? '';
  final resp = await http.post(
    Uri.parse('$host/weapi/$path?csrf_token=$csrf'),
    headers: {
      'User-Agent': ua,
      'Referer': '$host/',
      'Origin': host,
      'Content-Type': 'application/x-www-form-urlencoded',
      'Cookie': cookies.entries.map((e) => '${e.key}=${e.value}').join('; '),
    },
    body: {'params': body['params']!, 'encSecKey': body['encSecKey']!},
  );
  print('  [HTTP ${resp.statusCode}] set-cookie=${resp.headers['set-cookie']}');
  return jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
}

Future<void> main() async {
  final cookies = <String, String>{};
  try {
    print('== 1. 申请二维码 unikey ==');
    final key = await weapi('login/qrcode/unikey', {'type': '1'}, cookies);
    print('  resp = $key');
    final unikey = key['unikey']?.toString() ?? '';
    print('  qrurl = $host/login?codekey=$unikey');

    print('== 2. 轮询扫码状态（预期 code=801） ==');
    for (var i = 0; i < 3; i++) {
      await Future<void>.delayed(const Duration(seconds: 2));
      final r = await weapi(
          'login/qrcode/client/login', {'key': unikey, 'type': '1'}, cookies);
      print('  check#$i code=${r['code']} message=${r['message']}');
    }

    print('== 3. 未登录查账号（预期 code=200, profile=null） ==');
    final acc = await weapi('nuser/account/get', {}, cookies);
    print('  code=${acc['code']} profile=${acc['profile']}');
    print('ALL OK');
  } catch (e, s) {
    print('ERROR: $e');
    print(s);
  }
}
