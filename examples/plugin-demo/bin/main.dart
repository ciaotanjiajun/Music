// 音乐 · 在线源插件 · 最小实现（示例）
//
// 编译：dart compile exe bin/main.dart -o demo_echo.exe
// 安装：把 demo_echo.exe 与 manifest.json 放进 %LOCALAPPDATA%\音乐\plugins\demo\
//
// 协议细节见仓库 docs/PLUGIN_PROTOCOL.md。要点：
// - stdout 只写协议 JSON，日志一律 stderr
// - 必须实现 handshake，20 秒内响应，否则宿主判启动失败

import 'dart:convert';
import 'dart:io';

const int _protocol = 1;

void main(List<String> args) {
  stderr.writeln('demo plugin started, dataDir=${Platform.environment['MUSIC_DATA_DIR']}');
  stdin
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .listen(_handle, onDone: () => exit(0));
}

void _handle(String line) {
  if (line.trim().isEmpty) return;
  Map<String, dynamic> req;
  try {
    req = jsonDecode(line) as Map<String, dynamic>;
  } catch (e) {
    _error(null, -32700, 'parse error: $e');
    return;
  }
  final id = req['id'];
  final method = req['method'] as String? ?? '';
  final params = (req['params'] as Map?)?.cast<String, dynamic>() ?? const {};

  try {
    final result = _dispatch(method, params);
    _ok(id, result);
  } on _RpcError catch (e) {
    _error(id, e.code, e.message);
  } catch (e) {
    _error(id, -32603, '$e');
  }
}

Object? _dispatch(String method, Map<String, dynamic> params) {
  switch (method) {
    case 'handshake':
      return {
        'protocol': _protocol,
        'plugin': {'id': 'demo', 'name': '示例源', 'version': '0.1.0'},
        'capabilities': ['search', 'track', 'stream', 'lyric'],
      };
    case 'search':
      final q = (params['q'] ?? '').toString();
      return {
        'items': [
          _track('1', '演示曲目 · $q'),
          _track('2', '第二首演示'),
        ],
        'total': 2,
        'hasMore': false,
      };
    case 'track.get':
      return _track((params['id'] ?? '0').toString(), '演示曲目');
    case 'stream.resolve':
      return {
        'url': 'https://example.com/demo.mp3',
        'format': 'mp3',
        'bitrate': 320000,
        'headers': {'Referer': 'https://example.com/'},
      };
    case 'lyric.get':
      return {
        'lines': [
          {'timeMs': 0, 'text': '这是示例歌词'},
          {'timeMs': 3000, 'text': '第二条', 'translation': 'second line'},
        ],
      };
    case 'auth.state':
      return {'loggedIn': false};
    case 'shutdown':
      stderr.writeln('demo plugin shutting down');
      exit(0);
    default:
      throw _RpcError(-32601, 'method not found: $method');
  }
}

Map<String, Object?> _track(String id, String title) => {
      'id': id,
      'title': title,
      'artists': [
        {'name': '示例歌手'},
      ],
      'album': '示例专辑',
      'durationMs': 198000,
      'coverUrl': null,
      'fee': 0,
      'available': true,
    };

void _ok(Object? id, Object? result) {
  stdout.writeln(jsonEncode({'jsonrpc': '2.0', 'id': id, 'result': result}));
}

void _error(Object? id, int code, String message) {
  stdout.writeln(jsonEncode({
    'jsonrpc': '2.0',
    'id': id,
    'error': {'code': code, 'message': message},
  }));
}

class _RpcError implements Exception {
  _RpcError(this.code, this.message);
  final int code;
  final String message;
}
