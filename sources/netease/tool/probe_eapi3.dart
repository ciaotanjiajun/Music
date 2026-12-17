// 诊断脚本14：批量验证 eapi（App端）接口：播客/听书/关注/订阅（调试用）
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:pointycastle/export.dart';

const eapiKey = 'e82ckenh8dichen8';
const ua =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36';

String aesEcbHex(String plain) {
  final cipher = PaddedBlockCipher('AES/ECB/PKCS7');
  cipher.init(
    true,
    PaddedBlockCipherParameters(
      KeyParameter(Uint8List.fromList(utf8.encode(eapiKey))),
      null,
    ),
  );
  final out = cipher.process(Uint8List.fromList(utf8.encode(plain)));
  return out.map((b) => b.toRadixString(16).padLeft(2, '0')).join().toUpperCase();
}

String eapiParams(String url, String text) {
  final digest =
      md5.convert(utf8.encode('nobody${url}use${text}md5forencrypt')).toString();
  return aesEcbHex('$url-36cd479b6b5-$text-36cd479b6b5-$digest');
}

late Map<String, String> cookies;

Future<void> tryApi(String tag, String path, Map<String, dynamic> payload,
    {String? listKey}) async {
  final url = '/eapi$path';
  final text = jsonEncode(payload);
  try {
    final resp = await http.post(
      Uri.parse('https://music.163.com$url'),
      headers: {
        'User-Agent': ua,
        'Referer': 'https://music.163.com/',
        'Content-Type': 'application/x-www-form-urlencoded',
        'Cookie': cookies.entries.map((e) => '${e.key}=${e.value}').join('; '),
      },
      body: {'params': eapiParams(url, text)},
    ).timeout(const Duration(seconds: 8));
    final raw = utf8.decode(resp.bodyBytes);
    final body = raw.isEmpty ? <String, dynamic>{} : jsonDecode(raw) as Map<String, dynamic>;
    print('[$tag] HTTP=${resp.statusCode} code=${body['code']} msg=${body['message'] ?? body['msg'] ?? ''}');
    if (listKey != null) {
      final list = body[listKey];
      if (list is List && list.isNotEmpty && list.first is Map) {
        print('  $listKey[0] keys: ${(list.first as Map).keys.join(',')}');
        final s = jsonEncode(list.first);
        print('  ${s.substring(0, s.length.clamp(0, 200))}');
      } else {
        print('  $listKey 空 (${list.runtimeType})');
      }
    }
  } catch (e) {
    print('[$tag] 异常 $e');
  }
}

Future<void> main() async {
  final prefsFile = File(
      '${Platform.environment['APPDATA']}\\com.example\\cloud_player\\shared_preferences.json');
  final prefs = jsonDecode(prefsFile.readAsStringSync()) as Map<String, dynamic>;
  cookies = Map<String, String>.from(
      jsonDecode(prefs['flutter.ncm_cookies'] as String) as Map);

  await tryApi('dj/sublist', '/dj/sublist', {'limit': 3, 'offset': 0}, listKey: 'data');
  await tryApi('dj/catelist', '/dj/catelist', {});
  await tryApi('dj/category/recommend', '/dj/category/recommend', {});
  await tryApi('user/follows', '/user/follows',
      {'uid': cookies['MUSIC_U'] == null ? '0' : '495691767', 'limit': 3, 'offset': 0},
      listKey: 'follow');
  await tryApi('dj/program', '/dj/program', {'rid': '336355127', 'limit': 3, 'offset': 0, 'asc': true}, listKey: 'programs');
  await tryApi('dj/program/toplist', '/dj/program/toplist', {'limit': 3, 'offset': 0}, listKey: 'toplist');
  await tryApi('voicelist/search', '/voicelist/search', {'limit': 3, 'offset': 0}, listKey: 'data');
  await tryApi('personalized/djprogram', '/personalized/djprogram', {'limit': 3}, listKey: 'result');
}
