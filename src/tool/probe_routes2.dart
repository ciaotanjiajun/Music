// 诊断脚本16：继续找 weapi 路由（关注/喜欢/歌手收藏/电台节目）（调试用）
import 'dart:convert';
import 'dart:io';

import 'package:music/src/netease/weapi.dart';
import 'package:http/http.dart' as http;

const host = 'https://music.163.com';
const ua =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36';

late Map<String, String> cookies;

Future<Map<String, dynamic>> weapiCall(String path,
    [Map<String, dynamic>? payload]) async {
  final body = WeapiCrypto.encrypt(payload ?? const {});
  final resp = await http.post(
    Uri.parse('$host/weapi/$path?csrf_token=${cookies['__csrf'] ?? ''}'),
    headers: {
      'User-Agent': ua,
      'Referer': '$host/',
      'Content-Type': 'application/x-www-form-urlencoded',
      'Cookie': cookies.entries.map((e) => '${e.key}=${e.value}').join('; '),
    },
    body: {'params': body['params']!, 'encSecKey': body['encSecKey']!},
  );
  final raw = utf8.decode(resp.bodyBytes);
  return raw.isEmpty
      ? <String, dynamic>{'code': -1}
      : jsonDecode(raw) as Map<String, dynamic>;
}

void brief(String tag, Map<String, dynamic> json, {String? listKey}) {
  print('[$tag] code=${json['code']} msg=${json['message'] ?? json['msg'] ?? ''}');
  if (listKey != null) {
    final list = json[listKey];
    if (list is List && list.isNotEmpty && list.first is Map) {
      final s = jsonEncode(list.first);
      print('  $listKey[0]: ${s.substring(0, s.length.clamp(0, 220))}');
    } else {
      print('  $listKey 空');
    }
  }
}

Future<void> main() async {
  final prefsFile = File(
      '${Platform.environment['APPDATA']}\\com.example\\cloud_player\\shared_preferences.json');
  final prefs = jsonDecode(prefsFile.readAsStringSync()) as Map<String, dynamic>;
  cookies = Map<String, String>.from(
      jsonDecode(prefs['flutter.ncm_cookies'] as String) as Map);

  brief('user/getfollows/495691767',
      await weapiCall('user/getfollows/495691767', {'limit': '3', 'offset': '0'}),
      listKey: 'follow');
  brief('song/like/get',
      await weapiCall('song/like/get', {'uid': '495691767'}));
  brief('artist/sublist',
      await weapiCall('artist/sublist', {'limit': '3', 'offset': '0'}),
      listKey: 'data');
  brief('dj/program/336355127',
      await weapiCall('dj/program/336355127', {'limit': '3', 'offset': '0', 'asc': 'true'}),
      listKey: 'programs');
  brief('dj/program/toplist total',
      await weapiCall('dj/program/toplist', {'limit': '3', 'offset': '0', 'total': 'true'}),
      listKey: 'toplist');
  brief('dj/radio/hot',
      await weapiCall('dj/radio/hot', {'cateId': '2001', 'limit': '3', 'offset': '0'}),
      listKey: 'djRadios');
}
