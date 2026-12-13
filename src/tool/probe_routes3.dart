// 诊断脚本17：确认播客搜索/节目列表/喜欢列表的返回结构（调试用）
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

Future<void> main() async {
  final prefsFile = File(
      '${Platform.environment['APPDATA']}\\com.example\\cloud_player\\shared_preferences.json');
  final prefs = jsonDecode(prefsFile.readAsStringSync()) as Map<String, dynamic>;
  cookies = Map<String, String>.from(
      jsonDecode(prefs['flutter.ncm_cookies'] as String) as Map);

  // 1. 播客搜索 type=1009
  final s = await weapiCall('cloudsearch/pc/search',
      {'s': '有声书', 'type': '1009', 'limit': '5', 'offset': '0', 'total': 'true'});
  print('[search 1009] code=${s['code']}');
  final result = s['result'];
  if (result is Map) {
    print('  result keys: ${result.keys.join(',')}');
    final radios = result['djRadios'];
    if (radios is List && radios.isNotEmpty) {
      final r = radios.first as Map;
      print('  djRadios[0] keys: ${r.keys.join(',')}');
      print('  ${jsonEncode(r).substring(0, 200)}');
      // 2. 用第一个电台 id 拉节目列表
      final rid = r['id'];
      for (final payload in [
        {'limit': '3', 'offset': '0', 'asc': 'false'},
        {'limit': '3', 'offset': '0'},
      ]) {
        final p = await weapiCall('dj/program/$rid', payload);
        print('[dj/program/$rid $payload] code=${p['code']} keys=${p.keys.join(',')}');
        final progs = p['programs'];
        if (progs is List && progs.isNotEmpty) {
          final prog = progs.first as Map;
          print('  programs[0] keys: ${prog.keys.join(',')}');
          print('  ${jsonEncode(prog).substring(0, 220)}');
          break;
        }
      }
    }
  }

  // 3. 喜欢列表 keys
  final like = await weapiCall('song/like/get', {'uid': '495691767'});
  print('[song/like/get] code=${like['code']} keys=${like.keys.join(',')} ids=${(like['ids'] is List) ? (like['ids'] as List).length : 'null'}');

  // 4. personalized/djprogram 的 program 结构
  final dj = await weapiCall('personalized/djprogram', {'limit': '1'});
  final res = dj['result'];
  if (res is List && res.isNotEmpty) {
    final prog = (res.first as Map)['program'];
    if (prog is Map) {
      print('[djprogram.program] keys: ${prog.keys.join(',')}');
      final main = prog['mainSong'];
      print('  name=${prog['name']} duration=${prog['duration']} radio=${prog['radio'] is Map ? (prog['radio'] as Map)['name'] : null}');
      if (main is Map) print('  mainSong id=${main['id']}');
    }
  }
}
