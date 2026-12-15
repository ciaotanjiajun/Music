// 临时排查工具：在 app.so 里找字符串（UTF-8 与 UTF-16LE 两种编码）。
// 用法：dart run tool/find_in_so.dart <app.so> <字符串...>
import 'dart:convert';
import 'dart:io';

int indexOfBytes(List<int> hay, List<int> needle) {
  if (needle.isEmpty) return -1;
  final last = hay.length - needle.length;
  outer:
  for (var i = 0; i <= last; i++) {
    for (var j = 0; j < needle.length; j++) {
      if (hay[i + j] != needle[j]) continue outer;
    }
    return i;
  }
  return -1;
}

void main(List<String> args) {
  final bytes = File(args.first).readAsBytesSync();
  for (final s in args.skip(1)) {
    final u8 = indexOfBytes(bytes, utf8.encode(s));
    final u16 = indexOfBytes(bytes, _utf16le(s));
    final utf16At = u16 < 0 ? -1 : u16;
    stdout.writeln('${s.padRight(14)} utf8=$u8 utf16=$utf16At');
  }
}

List<int> _utf16le(String s) {
  final out = <int>[];
  for (final unit in s.codeUnits) {
    out.add(unit & 0xff);
    out.add((unit >> 8) & 0xff);
  }
  return out;
}
