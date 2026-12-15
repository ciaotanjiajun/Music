/// 「下一首预告」自检（纯 Dart，`dart run tool/verify_next_preview.dart`）。
///
/// 这段规则错了不会出声音问题，只会**说错话**：界面写着「下一首：A」，
/// 按下去跳到 B。用户不会报「预告函数错了」，只会觉得这播放器不可信。
/// 所以把每种模式的每一种边界都摆出来——尤其是「队列到头」这处，
/// **自动接续停在末尾、手动切歌绕回第一首**，两者必须分开。
library;

import 'dart:io';

import 'package:music/src/library/play_mode.dart';
import 'package:music/src/library/next_preview.dart';

int _pass = 0;
int _fail = 0;

void check(String name, bool ok, [String extra = '']) {
  if (ok) {
    _pass++;
    stdout.writeln('PASS  $name${extra.isEmpty ? '' : '  ($extra)'}');
  } else {
    _fail++;
    stdout.writeln('FAIL  $name${extra.isEmpty ? '' : '  ($extra)'}');
  }
}

void main() {
  // ------------------------------------------------ 没有队列 / 下标不合法
  check('none.emptyQueue',
      previewNext(index: 0, queueLength: 0, mode: PlayMode.sequence).kind ==
          NextKind.none);
  check('none.negIndex',
      previewNext(index: -1, queueLength: 3, mode: PlayMode.sequence).kind ==
          NextKind.none);
  check('none.indexOutOfRange',
      previewNext(index: 3, queueLength: 3, mode: PlayMode.sequence).kind ==
          NextKind.none);
  check('none.emptyQueue.noIndex',
      !previewNext(index: 0, queueLength: 0, mode: PlayMode.sequence).hasIndex);

  // ------------------------------------------------ 只有一首
  {
    final seq = previewNext(index: 0, queueLength: 1, mode: PlayMode.sequence);
    check('single.sequence.none', seq.kind == NextKind.none);
    final loop = previewNext(index: 0, queueLength: 1, mode: PlayMode.loopOne);
    check('single.loopOne.repeat', loop.kind == NextKind.repeatCurrent);
    check('single.loopOne.index', loop.index == 0);
    check('single.loopOne.tappable', loop.tappable);
    final sh = previewNext(index: 0, queueLength: 1, mode: PlayMode.shuffle);
    check('single.shuffle.none', sh.kind == NextKind.none, '随机小队列不许预告');
  }

  // ------------------------------------------------ 顺序模式
  {
    final a = previewNext(index: 0, queueLength: 3, mode: PlayMode.sequence);
    check('seq.mid.track', a.kind == NextKind.track);
    check('seq.mid.index', a.index == 1);
    check('seq.mid.hasIndex', a.hasIndex);
    final b = previewNext(index: 1, queueLength: 3, mode: PlayMode.sequence);
    check('seq.second.index', b.index == 2);
    // 自动接续：放到末位就停。
    final c = previewNext(index: 2, queueLength: 3, mode: PlayMode.sequence);
    check('seq.last.auto.end', c.kind == NextKind.endOfQueue);
    check('seq.last.auto.noIndex', !c.hasIndex);
    // 手动切歌：绕回第一首——这是按钮的真实行为，不能显示「已是最后一首」。
    final d = previewNext(
        index: 2, queueLength: 3, mode: PlayMode.sequence, auto: false);
    check('seq.last.manual.track0', d.kind == NextKind.track);
    check('seq.last.manual.index', d.index == 0);
    check('seq.last.manual.tappable', d.tappable);
  }

  // ------------------------------------------------ 单曲循环（任意位置都是自己）
  {
    for (final i in [0, 1, 2]) {
      final p = previewNext(index: i, queueLength: 3, mode: PlayMode.loopOne);
      check('loopOne.index$i', p.kind == NextKind.repeatCurrent && p.index == i,
          '$p');
    }
    check('loopOne.notTrack',
        previewNext(index: 1, queueLength: 3, mode: PlayMode.loopOne).kind !=
            NextKind.track);
  }

  // ------------------------------------------------ 随机模式
  {
    final unknown =
        previewNext(index: 0, queueLength: 3, mode: PlayMode.shuffle);
    check('shuffle.noRedo.unknown', unknown.kind == NextKind.unknown);
    check('shuffle.noRedo.noIndex', !unknown.hasIndex);
    check('shuffle.noRedo.tappable', unknown.tappable, '可点：按下去真的会抽一首');

    final redo = previewNext(
        index: 0, queueLength: 3, mode: PlayMode.shuffle, redoIndex: 2);
    check('shuffle.redo.track', redo.kind == NextKind.track);
    check('shuffle.redo.index', redo.index == 2);

    // 非法 redo：等于当前曲 / 越界 / 负数 → 当作不知道。
    check(
        'shuffle.redoSelf.unknown',
        previewNext(
                index: 1, queueLength: 3, mode: PlayMode.shuffle, redoIndex: 1)
            .kind ==
            NextKind.unknown);
    check(
        'shuffle.redoOutOfRange.unknown',
        previewNext(
                index: 0, queueLength: 3, mode: PlayMode.shuffle, redoIndex: 9)
            .kind ==
            NextKind.unknown);
    check(
        'shuffle.redoNegative.unknown',
        previewNext(
                index: 0, queueLength: 3, mode: PlayMode.shuffle, redoIndex: -1)
            .kind ==
            NextKind.unknown);
    // 顺序模式的 redo 参数不该被理会（只有随机走这条）。
    check(
        'seq.ignoresRedo',
        previewNext(
                index: 0, queueLength: 3, mode: PlayMode.sequence, redoIndex: 2)
            .index ==
            1);
  }

  // ------------------------------------------------ 各 kind 的可点性 / hasIndex
  {
    const kinds = {
      NextKind.none: false,
      NextKind.track: true,
      NextKind.repeatCurrent: true,
      NextKind.unknown: true,
      NextKind.endOfQueue: false,
    };
    for (final e in kinds.entries) {
      final made = NextPreview(
          e.key, e.key == NextKind.track ? 1 : -1);
      check('tappable.${e.key.name}', made.tappable == e.value);
    }
    check('hasIndex.track', const NextPreview(NextKind.track, 1).hasIndex);
    check('hasIndex.none', !const NextPreview(NextKind.none).hasIndex);
    check('hasIndex.endOfQueue', !const NextPreview(NextKind.endOfQueue).hasIndex);
    check('defaultIndex', const NextPreview(NextKind.none).index == -1);
  }

  // ------------------------------------------------ 与「真的按下一首」对齐
  {
    // 顺序模式按下 next() 的实际目标 = index+1（非末位）。
    for (var i = 0; i < 4; i++) {
      final p = previewNext(index: i, queueLength: 5, mode: PlayMode.sequence);
      check('align.seq.$i', p.index == i + 1, '$p');
    }
    // 末位手动按下 next() 的实际目标 = 0（`_nextIndex(auto:false)` 的绕回）。
    check(
        'align.seq.lastManual',
        previewNext(
                index: 4, queueLength: 5, mode: PlayMode.sequence, auto: false)
            .index ==
            0);
  }

  // ------------------------------------------------ 预告不消费随机历史
  {
    // 只拿 redoIndex 这一个 int 进来，函数本身不持有 PlayHistory ——
    // 连续调用两次必须给出同样的答案（不存在「看一眼就把答案吃掉」的可能）。
    final a = previewNext(
        index: 1, queueLength: 4, mode: PlayMode.shuffle, redoIndex: 3);
    final b = previewNext(
        index: 1, queueLength: 4, mode: PlayMode.shuffle, redoIndex: 3);
    check('pure.sameTwice', a.index == b.index && a.kind == b.kind);
    check('pure.noSideEffect', identical(a.kind, b.kind));
  }

  // ------------------------------------------------ 大队列 / 边界长度
  {
    final big = previewNext(index: 998, queueLength: 1000, mode: PlayMode.sequence);
    check('big.track', big.kind == NextKind.track && big.index == 999, '$big');
    final bigLast = previewNext(index: 999, queueLength: 1000, mode: PlayMode.sequence);
    check('big.lastEnd', bigLast.kind == NextKind.endOfQueue);
    check('big.lastTappableFalse', !bigLast.tappable);
  }

  stdout.writeln('');
  stdout.writeln('TOTAL $_pass PASS / $_fail FAIL');
  if (_fail > 0) exitCode = 1;
}
