/// 断点续播模型与 Rust 规则适配层。
/// 判据、队列校验、排序、序列化兼容与文件读写由 Rust `library` 唯一实现。
library;

import '../services/business_core.dart';
import 'play_stats.dart' show relativePlayedAt;

const int kResumeSchema = 3;
const int kResumePointSchema = 2;
const int kMaxResumeCandidates = 5;
const int kResumeMinPosMs = 2000;
const int kResumeTailMs = 3000;

Map<String, dynamic> _call(String action, Map<String, dynamic> payload) {
  final env = BusinessCore.instance.command('library', action, payload);
  if (env['ok'] != true) {
    throw StateError('library.$action 失败：${env['error']}');
  }
  return Map<String, dynamic>.from(env['result'] as Map);
}

class ResumePoint {
  const ResumePoint({
    required this.path,
    required this.posMs,
    this.durMs = 0,
    this.title = '',
    this.artist = '',
    this.savedAtMs = 0,
    this.queuePaths = const <String>[],
    this.queueIndex = 0,
  });

  final String path;
  final int posMs;
  final int durMs;
  final String title;
  final String artist;
  final int savedAtMs;
  final List<String> queuePaths;
  final int queueIndex;

  int get queueLength => queuePaths.isEmpty ? 1 : queuePaths.length;

  String get queueText =>
      _call('resumeQueueText', {'point': _pointMap(this)})['text']
          .toString();

  String get clock =>
      _call('resumeClock', {'point': _pointMap(this)})['text'].toString();

  String get label =>
      _call('resumeLabel', {'point': _pointMap(this)})['text'].toString();

  Map<String, Object?> toJson() => resumeToJson(this);
}

ResumePoint? _pointOf(Object? raw) {
  if (raw is! Map) return null;
  final q = raw['queuePaths'];
  return ResumePoint(
    path: raw['path'].toString(),
    posMs: (raw['posMs'] as num?)?.toInt() ?? 0,
    durMs: (raw['durMs'] as num?)?.toInt() ?? 0,
    title: raw['title']?.toString() ?? '',
    artist: raw['artist']?.toString() ?? '',
    savedAtMs: (raw['savedAtMs'] as num?)?.toInt() ?? 0,
    queuePaths: List<String>.unmodifiable(
        [for (final e in (q as List? ?? const [])) e.toString()]),
    queueIndex: (raw['queueIndex'] as num?)?.toInt() ?? 0,
  );
}

int clampPos(int posMs, int durMs) =>
    (_call('resumeClamp', {'posMs': posMs, 'durMs': durMs})['pos'] as num)
        .toInt();

bool worthResuming(
  ResumePoint p, {
  int minPosMs = kResumeMinPosMs,
  int tailMs = kResumeTailMs,
}) =>
    _call('resumeWorth', {
      'point': _pointMap(p),
      'minPosMs': minPosMs,
      'tailMs': tailMs,
    })['worth'] == true;

ResumePoint? makeResumePoint({
  required String path,
  required int posMs,
  int durMs = 0,
  String title = '',
  String artist = '',
  int savedAtMs = 0,
  List<String> queuePaths = const <String>[],
  int queueIndex = 0,
}) =>
    _pointOf(_call('resumeMake', {
      'path': path,
      'posMs': posMs,
      'durMs': durMs,
      'title': title,
      'artist': artist,
      'savedAtMs': savedAtMs,
      'queuePaths': queuePaths,
      'queueIndex': queueIndex,
    })['point']);

({List<String> paths, int index})? resumableQueue(
  ResumePoint p, {
  bool Function(String path)? exists,
}) {
  final action = exists == null ? 'resumableQueue' : 'resumeQueueShape';
  final q = _call(action, {'point': _pointMap(p)})['queue'];
  if (q is! Map) return null;
  final paths = List<String>.unmodifiable(
      [for (final e in (q['paths'] as List? ?? const [])) e.toString()]);
  if (exists != null && paths.any((e) => !exists(e))) return null;
  return (paths: paths, index: (q['index'] as num?)?.toInt() ?? 0);
}

Map<String, Object?> _pointMap(ResumePoint p) => {
      'path': p.path,
      'posMs': p.posMs,
      'durMs': p.durMs,
      'title': p.title,
      'artist': p.artist,
      'savedAtMs': p.savedAtMs,
      'queuePaths': p.queuePaths,
      'queueIndex': p.queueIndex,
    };

Map<String, Object?> resumeToJson(ResumePoint p) => Map<String, Object?>.from(
    _call('resumeToJson', {'point': _pointMap(p)})['json'] as Map);

ResumePoint? resumeFromJson(Object? raw) =>
    _pointOf(_call('resumeFromJson', {'raw': raw})['point']);

String candidateKey(ResumePoint p) =>
    _call('resumeCandidateKey', {'point': _pointMap(p)})['key'].toString();

List<ResumePoint> _points(List raw) =>
    List<ResumePoint>.unmodifiable([for (final e in raw) _pointOf(e)!]);

List<ResumePoint> upsertCandidate(
  List<ResumePoint> list,
  ResumePoint p, {
  int max = kMaxResumeCandidates,
}) =>
    _points(_call('resumeUpsert', {
      'list': [for (final e in list) _pointMap(e)],
      'point': _pointMap(p),
      'max': max,
    })['list'] as List);

List<ResumePoint> removeCandidate(List<ResumePoint> list, ResumePoint p) =>
    _points(_call('resumeRemove', {
      'list': [for (final e in list) _pointMap(e)],
      'point': _pointMap(p),
    })['list'] as List);

String resumeSavedLabel(int savedAtMs, {int nowMs = 0}) {
  if (savedAtMs <= 0) return '';
  return relativePlayedAt(savedAtMs, nowMs: nowMs);
}

List<ResumePoint> resumableCandidates(
  List<ResumePoint> list, {
  int minPosMs = kResumeMinPosMs,
  int tailMs = kResumeTailMs,
  bool Function(String path)? exists,
}) {
  final points = _points(_call('resumableCandidates', {
    'list': [for (final e in list) _pointMap(e)],
    'minPosMs': minPosMs,
    'tailMs': tailMs,
    'skipExists': exists != null,
  })['points'] as List);
  if (exists == null) return points;
  return List<ResumePoint>.unmodifiable(
      points.where((p) => exists(p.path)));
}

Map<String, Object?> resumeListToJson(List<ResumePoint> list) =>
    Map<String, Object?>.from(_call('resumeListToJson', {
      'points': [for (final e in list) _pointMap(e)],
    })['json'] as Map);

List<ResumePoint> resumeListFromJson(Object? raw) =>
    _points(_call('resumeListFromJson', {'raw': raw})['points'] as List);

/// 从数据目录的 `last_session.json` 读取候选，由 Rust 完成文件读取与兼容解析。
List<ResumePoint> loadResumePointsFile(String dir) =>
    _points(_call('resumeLoadFile', {'dir': dir})['points'] as List);

/// 原子写入候选文件；空列表等价于删除文件。
bool saveResumePointsFile(String dir, List<ResumePoint> points) =>
    _call('resumeSaveFile', {
      'dir': dir,
      'points': [for (final e in points) _pointMap(e)],
    })['saved'] == true;
