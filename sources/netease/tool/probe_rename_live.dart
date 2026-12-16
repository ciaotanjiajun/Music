// 续70：真联网确认「歌单改名」哪条接口口径可用。
//
// 流程：用本机已登录 cookie 新建一张临时空歌单（「临时改名探针_<时间戳>」），
// 依次打 playlist/name/update 与 playlist/update/name（只改这张临时歌单），
// 打印各自返回 code/msg 与改后详情名，最后删除这张临时歌单。
//
// 用法（在 sources\netease 下）：dart run tool\probe_rename_live.dart
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:netease_source/ncm.dart';
import 'package:netease_source/weapi.dart';

const _host = 'https://music.163.com';
const _ua =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36';

Future<Map<String, dynamic>> _call(
  Map<String, String> cookies,
  String path,
  Map<String, dynamic> payload,
) async {
  final body = WeapiCrypto.encrypt(payload);
  final csrf = cookies['__csrf'] ?? '';
  final cookieHeader =
      cookies.entries.map((e) => '${e.key}=${e.value}').join('; ');
  final resp = await http.post(
    Uri.parse('$_host/weapi/$path?csrf_token=$csrf'),
    headers: {
      'User-Agent': _ua,
      'Referer': '$_host/',
      'Origin': _host,
      'Content-Type': 'application/x-www-form-urlencoded',
      'Cookie': cookieHeader,
    },
    body: {'params': body['params']!, 'encSecKey': body['encSecKey']!},
  );
  final text = utf8.decode(resp.bodyBytes);
  final j = jsonDecode(text) as Map<String, dynamic>;
  return {
    'http': resp.statusCode,
    'code': j['code'],
    'msg': j['msg'] ?? j['message'] ?? '',
    'len': text.length,
  };
}

Future<void> main() async {
  final dataDir = '${Platform.environment['LOCALAPPDATA']}\\音乐';
  final c = NcmClient(dataDir);
  await c.loadCookies();
  print('LOGIN hasMusicU=${c.hasLoginCookie}');
  if (!c.hasLoginCookie) {
    print('RESULT NO_LOGIN');
    return;
  }
  final cookieMap = Map<String, String>.from(c.cookies);
  final stamp = DateTime.now().millisecondsSinceEpoch % 100000;
  final name1 = '临时改名探针_$stamp';
  final name2 = '临时改名探针_改名A_$stamp';
  final name3 = '临时改名探针_改名B_$stamp';
  int? id;
  try {
    id = await c.playlistCreate(name1);
    print('CREATED id=$id name=$name1');
    final r1 = await _call(cookieMap, 'playlist/name/update',
        {'id': '$id', 'name': name2});
    print('EP1 playlist/name/update -> $r1');
    final detail1 = await c.playlistDetail(id);
    print('AFTER_EP1 name=${(detail1['playlist'] as Map?)?['name']}');
    final r2 = await _call(cookieMap, 'playlist/update/name',
        {'id': '$id', 'name': name3});
    print('EP2 playlist/update/name -> $r2');
    final detail2 = await c.playlistDetail(id);
    print('AFTER_EP2 name=${(detail2['playlist'] as Map?)?['name']}');
    print('RESULT DONE');
  } catch (e) {
    print('ERROR $e');
  } finally {
    if (id != null) {
      try {
        await c.playlistDelete(id);
        final gone = await c.playlistDetail(id);
        print('DELETED id=$id detailCode=${gone['code']}');
      } catch (e) {
        print('DELETE_FAILED id=$id err=$e');
      }
    }
  }
}