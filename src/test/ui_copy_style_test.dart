import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 去掉插值表达式，避免把 `${foo(bar)}` 里的代码括号误判为用户文案。
String stripInterpolations(String line) {
  final out = StringBuffer();
  var i = 0;
  while (i < line.length) {
    if (line[i] == r'$' && i + 1 < line.length) {
      if (line[i + 1] == '{') {
        var depth = 0;
        i += 1;
        while (i < line.length) {
          if (line[i] == '{') depth++;
          if (line[i] == '}') {
            depth--;
            if (depth == 0) {
              i++;
              break;
            }
          }
          i++;
        }
        continue;
      }
      final id = RegExp(r'[A-Za-z_][A-Za-z0-9_]*');
      final m = id.matchAsPrefix(line, i + 1);
      if (m != null) {
        i = m.end;
        continue;
      }
    }
    out.write(line[i]);
    i++;
  }
  return out.toString();
}

/// 用户可见文案规范守卫：
/// - 不用圆括号（中英文），统一用直角引号「」或 `·` / `|` 分隔；
/// - 不写死单一平台（Windows / Android）或「共用一份脚本」这类实现描述。
void main() {
  final dirs = [
    'lib/src/ui',
    'lib/src/framework/plugin',
    'lib/src/framework/platform',
    'lib/src/services',
    'lib/src/state',
    'lib/src/library',
  ];

  final cjk = RegExp(r'[\u4e00-\u9fff]');
  final paren = RegExp(r'[（）()]');
  final platform = RegExp(r'Windows|Android|共用一份脚本|同一份脚本');
  final literal = RegExp(r'''(?:'(?:[^'\\\n]|\\.)*')|(?:"(?:[^"\\\n]|\\.)*")''');

  test('用户可见 Dart 字符串不含圆括号与平台实现描述', () {
    final violations = <String>[];
    for (final dir in dirs) {
      final d = Directory(dir);
      if (!d.existsSync()) continue;
      for (final entity in d.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final lines = entity.readAsLinesSync();
        for (var i = 0; i < lines.length; i++) {
          final trimmed = lines[i].trimLeft();
          if (trimmed.startsWith('//')) continue;
          final source = stripInterpolations(lines[i]);
          for (final m in literal.allMatches(source)) {
            final s = m.group(0)!;
            final value = s.substring(1, s.length - 1);
            if (!cjk.hasMatch(value)) continue;
            if (paren.hasMatch(value)) {
              violations.add('${entity.path}:${i + 1} 圆括号: $s');
            }
            if (platform.hasMatch(value)) {
              violations.add('${entity.path}:${i + 1} 平台描述: $s');
            }
          }
        }
      }
    }
    expect(violations, isEmpty, reason: violations.join('\n'));
  });
}