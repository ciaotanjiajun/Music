// 诊断脚本7：实现 eapi 加密，测试匿名注册与 eapi 播放地址（调试用）
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:pointycastle/export.dart';

const host = 'https://music.163.com';
const ua =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36';
const eapiKey = 'e82ckenh8dichen8';

final client = http.Client();
final cookies = <String, String>{};

String aesEcbHexUpper(String plain) {
  final cipher = PaddedBlockCipher('AES/ECB/PKCS7');
  cipher.init(
    true,
    PaddedBlockCipherParameters(
        KeyParameter(Uint8List.fromList(utf8.encode(eapiKey))), null),
  );
  final out = cipher.process(Uint8List.fromList(utf8.encode(plain)));
  return out.map((b) => b.toRadixString(16).padLeft(2, '0')).join().toUpperCase();
}

/// eapi：加密用 /api/ 路径，请求发到 /eapi/ 路径。
Future<Map<String, dynamic>> eapi(String apiPath,
    [Map<String, dynamic>? payload]) async {
  final data = <String, dynamic>{...?payload};
  data['header'] = {
    'osver': '10',
    'deviceId': '',
    'appver': '8.7.01',
    'versioncode': '140',
    'mobilename': '',
    'buildver': DateTime.now().millisecondsSinceEpoch.toString().substring(0, 10),
    'resolution': '1920x1080',
    '__csrf': cookies['__csrf'] ?? '',
    'os': 'android',
    'channel': '',
    'requestId': '${DateTime.now().millisecondsSinceEpoch}_0001',
  };
  final bodyJson = jsonEncode(data);
  final digest = md5
      .convert(utf8.encode('nobody$apiPath' 'md5' '$bodyJson' '1625n4i26k5a1s4d'))
      .toString();
  final params = aesEcbHexUpper('$apiPath-36cf-$bodyJson-36cf-$digest');
  final resp = await client.post(
    Uri.parse('$host${apiPath.replaceFirst('/api', '/eapi')}'),
    headers: {
      'User-Agent': ua,
      'Referer': '$host/',
      'Content-Type': 'application/x-www-form-urlencoded',
      'Cookie': cookies.entries.map((e) => '${e.key}=${e.value}').join('; '),
    },
    body: {'params': params},
  );
  final sc = resp.headers['set-cookie'];
  if (sc != null) {
    for (final part in sc.split(RegExp(r',(?=\s*[A-Za-z_][A-Za-z0-9_]*=)'))) {
      final first = part.trim().split(';').first.trim();
      final eq = first.indexOf('=');
      if (eq > 0) {
        final n = first.substring(0, eq);
        final v = first.substring(eq + 1);
        if (RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(n) &&
            v.isNotEmpty &&
            v != 'deleted') {
          cookies[n] = v;
        }
      }
    }
  }
  final raw = utf8.decode(resp.bodyBytes);
  print('  [eapi $apiPath] HTTP ${resp.statusCode} body=${raw.length > 200 ? raw.substring(0, 200) : raw}');
  if (raw.isEmpty) return {'code': -1};
  final json = jsonDecode(raw) as Map<String, dynamic>;
  if (json['cookie'] is String) {
    for (final kv in (json['cookie'] as String).split(';')) {
      final eq = kv.indexOf('=');
      if (eq > 0) {
        cookies[kv.substring(0, eq).trim()] = kv.substring(eq + 1).trim();
      }
    }
  }
  return json;
}

Future<void> main() async {
  print('== 1. eapi register/anonimous ==');
  try {
    final r = await eapi('/api/register/anonimous');
    print('  code=${r['code']} userId=${r['userId']} msg=${r['msg']}');
    print('  cookies=${cookies.keys.toList()}');
  } catch (e, s) {
    print('  ERROR $e\n$s');
  }

  final ids = [33911781, 29307041, 718765];
  print('== 2. eapi song/enhance/player/url ==');
  try {
    final r = await eapi(
        '/api/song/enhance/player/url', {'ids': jsonEncode(ids), 'br': 320000});
    final d = r['data'];
    if (d is List) {
      for (final x in d) {
        print('  id=${x['id']} code=${x['code']} url=${x['url']}');
      }
    } else {
      print('  raw=${jsonEncode(r)}');
    }
  } catch (e) {
    print('  ERROR $e');
  }
}
