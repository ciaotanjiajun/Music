import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music/src/framework/plugin/js_plugin_process.dart';

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('music-plugin-state-');
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  test('插件状态超过旧 2MB 但在 8MB 内可正常写入', () {
    final file = File('${tmp.path}${Platform.pathSeparator}state.json');
    // 2.4MB 文本：旧上限会静默丢弃，新上限 8MB 应正常落盘。
    final payload = {'lyricsCache': 'a' * (2400 * 1024)};
    final error = JsPluginProcess.persistState(file, payload);
    expect(error, isNull);
    expect(file.existsSync(), isTrue);
    expect(file.lengthSync(), greaterThan(2 * 1024 * 1024));
    final decoded = jsonDecode(file.readAsStringSync()) as Map;
    expect((decoded['lyricsCache'] as String).length, 2400 * 1024);
  });

  test('插件状态超过 8MB 时记录日志并暴露可读错误，不覆盖已有状态', () {
    final file = File('${tmp.path}${Platform.pathSeparator}state.json');
    file.writeAsStringSync('{"old":true}');
    final logs = <String>[];
    final payload = {'huge': 'x' * (8 * 1024 * 1024)};
    final error = JsPluginProcess.persistState(file, payload, onLog: logs.add);
    expect(error, isNotNull);
    expect(error, contains('超过上限 8 MB'));
    expect(error, contains('state.json'));
    expect(logs, [error]);
    // 旧状态保持不变，避免半截/空状态破坏缓存。
    expect(file.readAsStringSync(), '{"old":true}');
  });

  test('按 UTF-8 字节数计算上限（中文不会被低估）', () {
    final file = File('${tmp.path}${Platform.pathSeparator}state.json');
    const maxBytes = 120;
    // 30 个中文字符 = 90 字节 + JSON 引号 2 字节 = 92 字节；加其他字段控制在 120 内。
    expect(JsPluginProcess.persistState(file, {'x': '中' * 20}, maxBytes: maxBytes),
        isNull);
    // 45 个中文字符 = 135 字节 > 120，即使 String.length 仅 45+8 也应拒绝。
    final err = JsPluginProcess.persistState(file, {'x': '中' * 45},
        maxBytes: maxBytes);
    expect(err, contains('超过上限'));
  });
}