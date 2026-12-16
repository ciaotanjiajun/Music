/// 本地曲库批量多选纯规则自检（续86，纯 Dart）。
///
/// 用法（在 src 目录）：`dart run tool\verify_local_selection.dart`
library;

import 'package:music/src/library/local_selection.dart';
import 'package:music/src/library/local_track.dart';

int _pass = 0;
int _fail = 0;

void _check(String name, bool ok, [String detail = '']) {
  if (ok) {
    _pass++;
    print('PASS $name');
  } else {
    _fail++;
    print('FAIL $name${detail.isEmpty ? '' : ' :: $detail'}');
  }
}

LocalTrack _t(String path, {String? title}) =>
    LocalTrack(path: path, title: title ?? path.split(RegExp(r'[\\/]')).last);

bool _eqKeys(Set<String> a, Set<String> b) =>
    a.length == b.length && a.every(b.contains);

bool _eqList<T>(List<T> a, List<T> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (!identical(a[i], b[i]) && a[i] != b[i]) return false;
  }
  return true;
}

void main() {
  final a = _t(r'C:\Music\A.mp3', title: 'A');
  final b = _t(r'C:\Music\B.flac', title: 'B');
  final c = _t(r'D:\夜航\C.m4a', title: 'C');
  final d = _t(r'D:\夜航\D.wav', title: 'D');
  final all = [a, b, c, d];

  // ------------------------------------------------------------ 路径键归一化
  _check('键：统一小写', localSelectionKeyOf(a.path) == r'c:\music\a.mp3');
  _check('键：保留反斜杠与空格', localSelectionKeyOf(r'C:\My Music\A B.MP3') ==
      r'c:\my music\a b.mp3');
  _check('键：空串仍为空', localSelectionKeyOf('').isEmpty);
  _check('键：与 LocalTrack.key 口径一致', a.key == localSelectionKeyOf(a.path));

  _check('normalize 空列表', normalizeLocalSelectionKeys(const []).isEmpty);
  _check(
      'normalize 跳过空串',
      _eqList(normalizeLocalSelectionKeys(const ['', 'C:\\A.mp3', '']),
          const ['c:\\a.mp3']));
  _check(
      'normalize 不 trim（路径里的空格保留）',
      _eqList(normalizeLocalSelectionKeys(const [' C:\\A B.mp3 ']),
          const [' c:\\a b.mp3 ']));
  _check(
      'normalize 小写并保序去重',
      _eqList(
          normalizeLocalSelectionKeys(
              const ['C:\\A.mp3', 'd:\\b.flac', 'c:\\a.MP3', 'D:\\B.FLAC']),
          const ['c:\\a.mp3', 'd:\\b.flac']));
  final rawKeys = ['C:\\A.mp3', 'c:\\a.mp3', ''];
  final normKeys = normalizeLocalSelectionKeys(rawKeys);
  _check('normalize 不修改入参',
      rawKeys.length == 3 && rawKeys[0] == 'C:\\A.mp3');
  _check('normalize 返回新列表', normKeys.length == 1 && normKeys.first == 'c:\\a.mp3');

  // ------------------------------------------------------------ 状态基础
  _check('idle 非活跃', !LocalSelection.idle.active);
  _check('idle 无选中', LocalSelection.idle.keys.isEmpty);
  final entered = LocalSelection.idle.enter();
  _check('enter 进入活跃且不预选', entered.active && entered.keys.isEmpty);
  _check('enter 对已活跃返回自身', identical(entered.enter(), entered));
  _check('exit 回到 idle', entered.exit() == LocalSelection.idle);
  _check('clearSelected 在 idle 仍为 idle',
      LocalSelection.idle.clearSelected() == LocalSelection.idle);
  final withA = LocalSelection.idle.toggle(a);
  _check('clearSelected 保留多选模式',
      withA.clearSelected().active && withA.clearSelected().keys.isEmpty);
  _check('clearSelected 已空时返回自身',
      identical(withA.clearSelected().clearSelected(), withA.clearSelected()));

  // ------------------------------------------------------------ toggle / isSelected
  _check('从 idle toggle 自动进入多选', withA.active);
  _check('toggle 选中第一首', withA.isSelected(a));
  _check('toggle 不影响未选曲目', !withA.isSelected(b));
  final withAB = withA.toggle(b);
  _check('toggle 累加第二首', withAB.isSelected(a) && withAB.isSelected(b));
  final withBOnly = withAB.toggle(a);
  _check('toggle 再点取消选中', withBOnly.active && !withBOnly.isSelected(a));
  _check('toggle 取消后保留另一首', withBOnly.isSelected(b));
  final caseVariant = _t(r'c:\MUSIC\a.MP3', title: 'A');
  _check('toggle 忽略路径大小写差异', withAB.toggle(caseVariant).isSelected(b) &&
      !withAB.toggle(caseVariant).isSelected(a));
  _check('isSelected 忽略路径大小写差异', withA.isSelected(caseVariant));
  final emptyPath = _t('');
  _check('toggle 忽略空路径', withA.toggle(emptyPath) == withA);
  final immutableBefore = withA.keys.toList();
  withA.toggle(b);
  _check('toggle 不修改旧状态集合',
      _eqKeys(withA.keys, immutableBefore.toSet()));
  _check('toggle 返回的集合不可修改', () {
    try {
      withAB.keys.add('x');
      return false;
    } on UnsupportedError {
      return true;
    }
  }());
  _check('toggle 内部去重（大小写）', withA.toggle(a).keys.isEmpty);

  // ------------------------------------------------------------ countIn / allSelected
  _check('countIn 空选择为 0', LocalSelection.idle.countIn(all) == 0);
  _check('countIn 统计可见命中', withAB.countIn(all) == 2);
  _check('countIn 忽略不可见键', withAB.countIn([c, d]) == 0);
  _check('countIn 部分可见只计可见', withAB.countIn([a, c]) == 1);
  _check('countIn 空可见列表为 0', withAB.countIn(const []) == 0);
  _check('countIn 对重复曲目去重', withAB.countIn([a, a, b, b]) == 2);
  _check('allSelected 空可见列表为 false', !withAB.allSelected(const []));
  _check('allSelected 空选择为 false', !entered.allSelected(all));
  _check('allSelected 部分选中为 false', !withAB.allSelected(all));
  _check('allSelected 全选中为 true', withAB.selectAll(all).allSelected(all));
  _check('allSelected 忽略额外不可见键',
      withAB.selectAll(all).allSelected([a, b]));
  _check('allSelected 重复可见项仍为 true',
      withAB.selectAll(all).allSelected([a, a, b, b]));
  _check('allSelected 按大小写比较',
      withAB.selectAll(all).allSelected([caseVariant, b]));

  // ------------------------------------------------------------ selectAll / toggleAll
  final selectedAll = LocalSelection.idle.selectAll(all);
  _check('selectAll 自动进入多选', selectedAll.active);
  _check('selectAll 选中所有可见项', selectedAll.countIn(all) == 4);
  _check('selectAll 选中全部后 allSelected',
      selectedAll.allSelected(all));
  _check('selectAll 幂等返回自身',
      identical(selectedAll.selectAll(all), selectedAll));
  final extra = LocalSelection.idle.toggle(_t(r'X:\gone.mp3'));
  final keepExtra = extra.selectAll([a, b]);
  _check('selectAll 保留旧键但只统计可见',
      keepExtra.keys.length == 3 && keepExtra.countIn([a, b]) == 2);
  final emptyVisibleToggle = LocalSelection.idle.toggleAll(const []);
  _check('toggleAll 空可见从 idle 进入多选',
      emptyVisibleToggle.active && emptyVisibleToggle.keys.isEmpty);
  _check('toggleAll 空可见活跃态返回自身',
      identical(entered.toggleAll(const []), entered));
  final partial = withA.toggleAll(all);
  _check('toggleAll 部分选中 → 补齐全部', partial.countIn(all) == 4);
  final unAll = selectedAll.toggleAll(all);
  _check('toggleAll 全选 → 取消当前可见', unAll.active && unAll.keys.isEmpty);
  final withExtraAll = extra.selectAll([a, b]).toggleAll([a, b]);
  _check('toggleAll 取消全选保留不可见键',
      withExtraAll.active && withExtraAll.keys.length == 1 &&
          withExtraAll.keys.contains(r'x:\gone.mp3'));
  _check('toggleAll 再次切换恢复全选',
      unAll.toggleAll(all).countIn(all) == 4);
  _check('toggleAll 大小写变体也识别为全选',
      LocalSelection.idle.toggle(caseVariant).toggle(b).toggleAll([a, b]).keys.isEmpty);

  // ------------------------------------------------------------ resolve
  _check('resolve 空选择返回空', LocalSelection.idle.resolve(all).isEmpty);
  final reversePicked = LocalSelection.idle.toggle(d).toggle(a).toggle(c);
  final resolved = reversePicked.resolve(all);
  _check('resolve 按可见顺序而非选择顺序',
      _eqList(resolved, [a, c, d]));
  _check('resolve 忽略不可见键',
      _eqList(withAB.resolve([b, c]), [b]));
  _check('resolve 对重复可见项去重',
      _eqList(withAB.resolve([a, b, a, b]), [a, b]));
  _check('resolve 空可见返回空', withAB.resolve(const []).isEmpty);
  final emptyTrack = _t('');
  _check('resolve 忽略空路径曲目',
      _eqList(LocalSelection.idle.toggle(a).resolve([emptyTrack, a]), [a]));
  _check('resolve 不返回原列表引用', !identical(resolved, all));

  // ------------------------------------------------------------ retainOnly
  _check('retainOnly idle 原样',
      identical(LocalSelection.idle.retainOnly(all), LocalSelection.idle));
  _check('retainOnly 活跃空选原样', identical(entered.retainOnly(all), entered));
  final stale = LocalSelection.idle.toggle(a).toggle(_t(r'X:\gone.mp3'));
  final retained = stale.retainOnly([a, b]);
  _check('retainOnly 丢弃已不可见的路径',
      _eqKeys(retained.keys, {a.key}));
  _check('retainOnly 保留活跃状态', retained.active && retained.countIn([a]) == 1);
  _check('retainOnly 无变化返回自身', identical(withAB.retainOnly(all), withAB));
  _check('retainOnly 结果不可修改', () {
    try {
      retained.keys.add('x');
      return false;
    } on UnsupportedError {
      return true;
    }
  }());

  // ------------------------------------------------------------ 相等 / 哈希 / toString
  final s1 = LocalSelection.idle.toggle(a).toggle(b);
  final s2 = LocalSelection.idle.toggle(b).toggle(a);
  _check('选择集合相等不看插入顺序', s1 == s2);
  _check('相等状态哈希一致', s1.hashCode == s2.hashCode);
  _check('活跃与空闲不相等',
      s1 != const LocalSelection(active: true));
  _check('不同键不相等', s1 != LocalSelection.idle.toggle(a));
  _check('toString 带活跃与数量',
      s1.toString().contains('active: true') && s1.toString().contains('2'));
  final origSet = <String>{a.key};
  final copy = LocalSelection(active: true, keys: origSet);
  origSet.add(b.key);
  _check('构造不复制入参集合（调用方负责传不可变集合）', copy.keys.length == 2);

  // ------------------------------------------------------------ 真实路径混合
  final win1 = _t(r'D:\Music\夜航 精选\01 林火.flac');
  final win2 = _t(r'd:\music\夜航 精选\02 远方.mp3');
  final win3 = _t(r'D:\Music\夜航 精选\03 归途.m4a');
  final mix = LocalSelection.idle
      .toggle(win1)
      .toggle(win2)
      .toggle(win3);
  _check('真实混合路径可全选', mix.allSelected([win1, win2, win3]));
  _check('真实混合路径选中数', mix.countIn([win1, win2, win3]) == 3);
  _check('真实混合路径取消一首',
      mix.toggle(_t(r'D:\MUSIC\夜航 精选\02 远方.MP3')).countIn([win1, win2, win3]) ==
          2);
  _check('真实混合路径解析顺序',
      _eqList(mix.resolve([win3, win1, win2]), [win3, win1, win2]));
  _check('真实混合路径全不选后仍活跃',
      mix.toggleAll([win1, win2, win3]).active &&
          mix.toggleAll([win1, win2, win3]).keys.isEmpty);

  print('----');
  print('PASS=$_pass FAIL=$_fail');
  if (_fail > 0) throw StateError('$_fail checks failed');
}