// 诊断脚本：对比 纯Dart加密 与 Rust加密 在真实接口上的表现（调试用）
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:music/src/netease/weapi.dart';
import 'package:ffi/ffi.dart';
import 'package:http/http.dart' as http;

const host = 'https://music.163.com';
const ua =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36';

typedef WeapiFn = Int32 Function(
    Pointer<Utf8>, Pointer<Utf8>, IntPtr, Pointer<Utf8>, IntPtr);
typedef WeapiDart = int Function(
    Pointer<Utf8>, Pointer<Utf8>, int, Pointer<Utf8>, int);

Map<String, String> rustEncrypt(Map<String, dynamic> payload) {
  final dllPath = File('rust/target/release/cloud_player_core.dll').absolute.path;
  final lib = DynamicLibrary.open(dllPath);
  final fn = lib.lookupFunction<WeapiFn, WeapiDart>('weapi_encrypt');
  final jsonPtr = jsonEncode(payload).toNativeUtf8();
  final paramsPtr = calloc<Uint8>(65536);
  final secPtr = calloc<Uint8>(512);
  try {
    final rc = fn(jsonPtr.cast<Utf8>(), paramsPtr.cast<Utf8>(), 65536,
        secPtr.cast<Utf8>(), 512);
    if (rc != 0) throw 'weapi_encrypt rc=$rc';
    return {
      'params': paramsPtr.cast<Utf8>().toDartString(),
      'encSecKey': secPtr.cast<Utf8>().toDartString(),
    };
  } finally {
    malloc.free(jsonPtr);
    calloc.free(paramsPtr);
    calloc.free(secPtr);
  }
}

Future<void> run(String tag, Map<String, String> Function(Map<String, dynamic>) enc) async {
  print('==== 模式：$tag ====');
  Future<Map<String, dynamic>> weapi(String path,
      [Map<String, dynamic> payload = const {}]) async {
    final body = enc(payload);
    final resp = await http.post(
      Uri.parse('$host/weapi/$path?csrf_token='),
      headers: {
        'User-Agent': ua,
        'Referer': '$host/',
        'Origin': host,
        'Content-Type': 'application/x-www-form-urlencoded',
      },
      body: {'params': body['params']!, 'encSecKey': body['encSecKey']!},
    );
    final text = utf8.decode(resp.bodyBytes);
    print('  [$path] HTTP ${resp.statusCode} body=${text.substring(0, text.length > 160 ? 160 : text.length)}');
    return jsonDecode(text) as Map<String, dynamic>;
  }

  try {
    final key = await weapi('login/qrcode/unikey', {'type': '1'});
    final unikey = key['unikey']?.toString() ?? '';
    print('  unikey = $unikey');
    await Future<void>.delayed(const Duration(seconds: 1));
    final c1 = await weapi('login/qrcode/client/login', {'key': unikey, 'type': '1'});
    print('  check code = ${c1['code']}');
    await Future<void>.delayed(const Duration(seconds: 1));
    await weapi('login/qrcode/client/login', {'key': unikey, 'type': '1'});
    final top = await weapi('top/playlist', {
      'cat': '全部',
      'order': 'hot',
      'limit': '5',
      'offset': '0',
      'total': 'true',
    });
    final playlists = top['playlists'];
    print('  top/playlist code=${top['code']} count=${playlists is List ? playlists.length : 'null'}');
    final acc = await weapi('nuser/account/get');
    print('  account code=${acc['code']} profile=${acc['profile']}');
  } catch (e, s) {
    print('  ERROR: $e');
    print('  $s');
  }
  print('');
}

Future<void> main() async {
  await run('纯 Dart 加密（WeapiCrypto）', WeapiCrypto.encrypt);
  await run('Rust 加密（cloud_player_core.dll）', rustEncrypt);
}
