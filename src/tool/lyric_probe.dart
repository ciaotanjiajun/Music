// 歌词字段探针：抓 song/lyric 原始响应，看有哪些字段（romalrc 罗马音 / klyric 假名 / yrc 逐字）。
// 用法： dart run tool\lyric_probe.dart <songId>
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:crypto/crypto.dart';
import 'package:pointycastle/export.dart';

const _nonce = '0CoJUm6Qyw8W8jud';
const _iv = '0102030405060708';
const _publicKey = '010001';
const _modulus =
    '00e0b509f6259df8642dbc35662901477df22677ec152b5ff68ace615bb7b725'
    '152b3ab17a876aea8a5aa76d2e417629ec4ee341f56135fccf695280104e0312e'
    'cbda92557c93870114af6c9d05c4f7f0c3685b7a46bee255932575cce10b424d8'
    '13cfe4875d3e82047b97ddef52741d546b8e289dc6935b3ece0462db0a22b8e7';
const _chars =
    'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
final _rnd = Random.secure();

String _rand(int n) =>
    List.generate(n, (_) => _chars[_rnd.nextInt(_chars.length)]).join();

String _aes(String plain, String key) {
  final cipher = PaddedBlockCipher('AES/CBC/PKCS7');
  cipher.init(
    true,
    PaddedBlockCipherParameters(
      ParametersWithIV<KeyParameter>(
        KeyParameter(Uint8List.fromList(utf8.encode(key))),
        Uint8List.fromList(utf8.encode(_iv)),
      ),
      null,
    ),
  );
  return base64.encode(cipher.process(Uint8List.fromList(utf8.encode(plain))));
}

String _rsa(String secret) {
  final bytes = utf8.encode(secret).reversed.toList();
  final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  final m = BigInt.parse(hex, radix: 16);
  return m
      .modPow(BigInt.parse(_publicKey, radix: 16), BigInt.parse(_modulus, radix: 16))
      .toRadixString(16)
      .padLeft(256, '0');
}

Map<String, String> encrypt(Map<String, dynamic> payload) {
  final secret = _rand(16);
  return {
    'params': _aes(_aes(jsonEncode(payload), _nonce), secret),
    'encSecKey': _rsa(secret),
  };
}

String _md5Hex(String s) =>
    md5.convert(utf8.encode(s)).toString();

String _aesEcbHex(String plain, String key) {
  final cipher = PaddedBlockCipher('AES/ECB/PKCS7');
  cipher.init(true,
      PaddedBlockCipherParameters(KeyParameter(utf8.encode(key)), null));
  return cipher
      .process(utf8.encode(plain))
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join();
}

/// 网易云 eapi 加密（PC 客户端协议），用于拉取逐字歌词 song/lyric/v1。
String eapiParams(String encUrl, Map<String, dynamic> object,
    {bool useMsgDigest = false}) {
  final message = jsonEncode(object);
  String digest;
  if (useMsgDigest) {
    digest = _md5Hex(message);
  } else {
    digest = _md5Hex('nobody${encUrl}use${message}md5forencrypt');
  }
  final payload = '$encUrl-36cf-$message-36cf-$digest';
  return _aesEcbHex(payload, 'e82ckenh8dichen8');
}

Future<void> fetchEapiLyric(String id) async {
  // 先验证 eapi 加密是否可用：打一个简单端点，看是否返回非空。
  Future<void> probe(String host, String encUrl, Map<String, dynamic> obj,
      String label) async {
    final params = eapiParams(encUrl, obj);
    final resp = await http.post(
      Uri.parse('https://$host/eapi${encUrl.replaceFirst('/api', '')}'),
      headers: {
        'Cookie': 'os=pc; appver=8.9.70;',
        'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
        'Referer': 'https://music.163.com/',
      },
      body: {'params': params},
    );
    final raw = utf8.decode(resp.bodyBytes);
    print('  [$label] $host$encUrl -> status=${resp.statusCode} len=${raw.length}');
    if (raw.trim().isNotEmpty) {
      print('     body: ${raw.length > 600 ? raw.substring(0, 600) : raw}');
    }
  }

  print('\n=== EAPI 诊断 ===');
  await probe('interface3.music.163.com', '/api/song/lyric/v1',
      {'id': int.parse(id), 'cp': false, 'lv': -1, 'kv': -1, 'tv': -1, 'rv': -1, 'yv': -1, 'ymv': -1}, 'lyric/int');
  await probe('music.163.com', '/api/song/lyric/v1',
      {'id': id, 'cp': false, 'lv': -1, 'kv': -1, 'tv': -1, 'rv': -1, 'yv': -1, 'ymv': -1}, 'lyric/str');
  await probe('interface3.music.163.com', '/api/nuser/account/get', {}, 'account');
  await probe('music.163.com', '/api/v1/artist/get', {'id': 6452}, 'artist');
}

Future<void> main(List<String> args) async {
  var id = args.isNotEmpty ? args[0] : '186016'; // 默认一首
  if (id.startsWith('s:')) {
    // 搜索模式： s:关键词 -> 取第一首的 id
    final kw = id.substring(2);
    final enc = encrypt({'s': kw, 'type': '1', 'limit': '5', 'offset': '0'});
    final resp = await http.post(
      Uri.parse('https://music.163.com/weapi/search/get'),
      headers: {
        'Cookie': 'os=pc; appver=8.9.70;',
        'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
        'Referer': 'https://music.163.com/',
      },
      body: enc,
    );
    final sj = jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
    final songs = sj['result']?['songs'] as List? ?? [];
    if (songs.isEmpty) {
      print('搜索无结果');
      return;
    }
    for (final s in songs) {
      print('候选: id=${s['id']} ${s['name']} - ${(s['artists'] as List?)?.map((a) => a['name']).join('/')}');
    }
    id = '${songs.first['id']}';
    print('>>> 用 id=$id\n');
  }
  final enc = encrypt({
    'id': id,
    'lv': -1,
    'kv': -1,
    'tv': -1,
    'rv': -1,
    'yv': -1,
    'ymv': -1,
    'os': 'pc',
  });
  final resp = await http.post(
    Uri.parse('https://music.163.com/weapi/song/lyric'),
    headers: {
      'Cookie': 'os=pc; appver=8.9.70;',
      'User-Agent':
          'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
      'Referer': 'https://music.163.com/',
    },
    body: enc,
  );
  final json = jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
  print('=== top-level keys ===');
  print(json.keys.toList());
  for (final k in json.keys) {
    final v = json[k];
    if (v is Map) {
      final lyric = v['lyric'];
      print('[$k] subkeys=${v.keys.toList()} lyricLen=${lyric is String ? lyric.length : 'null'}');
      if (lyric is String && lyric.trim().isNotEmpty) {
        final preview = lyric.split('\n').take(4).join(' ⏎ ');
        print('    preview: $preview');
      }
    }
  }
  await fetchEapiLyric(id);
}
