// 诊断脚本11：验证歌曲评论接口路径（调试用）
import 'dart:convert';
import 'dart:io';

import 'package:music/src/netease/weapi.dart';
import 'package:http/http.dart' as http;

const host = 'https://music.163.com';
const ua =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36';

Future<void> main() async {
  final prefsFile = File(
      '${Platform.environment['APPDATA']}\\com.example\\cloud_player\\shared_preferences.json');
  final prefs = jsonDecode(prefsFile.readAsStringSync()) as Map<String, dynamic>;
  final cookies = Map<String, String>.from(
      jsonDecode(prefs['flutter.ncm_cookies'] as String) as Map);

  Future<Map<String, dynamic>> weapiCall(String path,
      [Map<String, dynamic>? payload]) async {
    final body = WeapiCrypto.encrypt(payload ?? const {});
    final resp = await http.post(
      Uri.parse(
          '$host/weapi/$path?csrf_token=${cookies['__csrf'] ?? ''}'),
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

  const id = 29307041;
  for (final path in [
    'v1/resource/comments/R_SO_4_$id',
    'v1/resource/comments/R_SO_4_$id/',
  ]) {
    final r = await weapiCall(path, {
      'rid': '$id',
      'type': '0',
      'limit': '5',
      'offset': '0',
      'beforeTime': '0',
    });
    final comments = r['comments'];
    print('[$path] code=${r['code']} total=${r['total']} '
        'comments=${comments is List ? comments.length : 'null'} '
        'hot=${r['hotComments'] is List ? (r['hotComments'] as List).length : 'null'}');
    if (comments is List && comments.isNotEmpty) {
      final c = comments.first as Map;
      final user = c['user'] as Map?;
      print('  first: user=${user?['nickname']} content=${(c['content'] ?? '').toString().substring(0, 30)} '
          'liked=${c['likedCount']} time=${c['time']} ip=${c['ipLocation']}');
    }
  }
}
