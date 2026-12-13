// 诊断脚本15：找对 weapi 路由：关注/订阅/播客节目/听书（调试用）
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
  return raw.isEmpty ? <String, dynamic>{'code': -1} : jsonDecode(raw) as Map<String, dynamic>;
}

void brief(String tag, Map<String, dynamic> json, {String? listKey}) {
  print('[$tag] code=${json['code']} msg=${json['message'] ?? json['msg'] ?? ''}');
  if (listKey != null) {
    final list = json[listKey];
    if (list is List && list.isNotEmpty && list.first is Map) {
      final s = jsonEncode(list.first);
      print('  $listKey[0]: ${s.substring(0, s.length.clamp(0, 200))}');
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

  // 关注列表的各种路径形态
  brief('user/follows/495691767',
      await weapiCall('user/follows/495691767', {'limit': '3', 'offset': '0', 'order': 'true'}),
      listKey: 'follow');
  brief('friend/getfollows/495691767',
      await weapiCall('friend/getfollows/495691767', {'limit': '3', 'offset': '0'}),
      listKey: 'follow');
  // 订阅的电台
  brief('dj/sublist', await weapiCall('dj/sublist', {}));
  brief('djradio/sublist', await weapiCall('djradio/sublist', {}));
  // 播客节目列表
  brief('dj/program',
      await weapiCall('dj/program', {'rid': '336355127', 'limit': '3', 'offset': '0', 'asc': 'true'}),
      listKey: 'programs');
  // 节目榜 参数形态
  brief('dj/program/toplist 空参', await weapiCall('dj/program/toplist', {}));
  brief('dj/program/toplist 数字', await weapiCall('dj/program/toplist', {'limit': 3, 'offset': 0, 'total': true}));
  // 播客列表
  brief('voicelist/search', await weapiCall('voicelist/search', {'limit': 3, 'offset': 0}), listKey: 'data');
  // 喜欢列表
  brief('likelist', await weapiCall('likelist', {'uid': '495691767'}));
}
