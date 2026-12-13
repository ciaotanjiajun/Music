// 诊断脚本13：验证播客/听书/收藏/关注等接口（调试用）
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
  return jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
}

void brief(String tag, Map<String, dynamic> json,
    {String? listKey, int show = 1}) {
  final keys = json.keys.take(8).join(',');
  print('[$tag] code=${json['code']} keys=$keys');
  if (listKey != null) {
    final list = json[listKey];
    if (list is List && list.isNotEmpty) {
      final first = list.first;
      if (first is Map) {
        print('  $listKey[0] keys: ${first.keys.join(',')}');
        print('  ${jsonEncode(first).substring(0, 220)}');
      }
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

  brief('personalized/djprogram',
      await weapiCall('personalized/djprogram', {'limit': '3'}),
      listKey: 'result');
  brief('dj/program/toplist',
      await weapiCall('dj/program/toplist', {'limit': '3', 'offset': '0'}),
      listKey: 'toplist');
  brief('dj/category/recommend', await weapiCall('dj/category/recommend'));
  brief('dj/catelist', await weapiCall('dj/catelist'));
  brief('album/sublist',
      await weapiCall('album/sublist', {'limit': '3', 'offset': '0'}),
      listKey: 'data');
  brief('dj/sublist',
      await weapiCall('dj/sublist', {'limit': '3', 'offset': '0'}),
      listKey: 'data');
  final acct = await weapiCall('nuser/account/get');
  brief('nuser/account/get', acct);
  final profile = acct['profile'];
  if (profile is Map) {
    final uid = profile['userId'];
    print('  uid=$uid nickname=${profile['nickname']}');
    brief('user/detail/$uid', await weapiCall('user/detail/$uid'));
    brief('user/follows',
        await weapiCall('user/follows', {'uid': '$uid', 'limit': '3', 'offset': '0'}),
        listKey: 'follow');
  }
}
