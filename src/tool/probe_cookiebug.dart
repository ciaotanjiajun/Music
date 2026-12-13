// 诊断脚本4：验证“脏 cookie”是否触发网易云风控
// 模拟旧版 cookie 解析 bug 存下的畸形值，观察扫码接口是否返回
// “网络异常：请切换其他登录方式或升级新版本再试”（调试用）
import 'dart:convert';

import 'package:music/src/netease/weapi.dart';
import 'package:http/http.dart' as http;

const host = 'https://music.163.com';
const ua =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36';

final client = http.Client();

Future<void> call(String tag, String cookieHeader) async {
  Future<Map<String, dynamic>> weapi(String path,
      [Map<String, dynamic>? payload]) async {
    final body = WeapiCrypto.encrypt(payload ?? const {});
    final resp = await client.post(
      Uri.parse('$host/weapi/$path?csrf_token='),
      headers: {
        'User-Agent': ua,
        'Referer': '$host/',
        'Origin': host,
        'Content-Type': 'application/x-www-form-urlencoded',
        'Cookie': cookieHeader,
      },
      body: {'params': body['params']!, 'encSecKey': body['encSecKey']!},
    );
    return jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
  }

  print('==== $tag ====');
  try {
    final k = await weapi('login/qrcode/unikey', {'type': '1'});
    final key = k['unikey']?.toString() ?? '';
    print('  unikey code=${k['code']} key=$key');
    await Future<void>.delayed(const Duration(milliseconds: 800));
    final c = await weapi('login/qrcode/client/login', {'key': key, 'type': '1'});
    print('  check1 = ${jsonEncode(c)}');
    await Future<void>.delayed(const Duration(milliseconds: 800));
    final c2 = await weapi('login/qrcode/client/login', {'key': key, 'type': '1'});
    print('  check2 = ${jsonEncode(c2)}');
  } catch (e) {
    print('  ERROR $e');
  }
}

Future<void> main() async {
  await call('A：干净 cookie', '');
  await call(
      'B：旧 bug 畸形 cookie（值里夹带 ; Max-Age=... 片段）',
      'NMTID=00OLKFIhyFfkjOhU05ukEWy6ieqmUkAAAGiRKtlEg; Max-Age=315360000; Expires=Tue');
  await call('C：只有非法注入片段', 'Max-Age=315360000; Expires=Tue; Path=/; Domain=music.163.com');
}
