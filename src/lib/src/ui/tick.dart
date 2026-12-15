/// 定时重建的小壳子：专门伺候「刚刚 / 3 分钟前 / 今天 21:02」这类相对时间。
///
/// 为什么需要它：相对时间不是纯展示——`relativePlayedAt()` 读的是 `DateTime.now()`，
/// 页面不重建它就永远不会变。最典型的是「最近」页签：用户停在那儿不动，
/// 五分钟前显示「刚刚」的条目五分钟还是「刚刚」，看起来像卡死了。
///
/// 为什么不做成全局时钟：一个 `Timer` 驱动整棵树会让整个列表每 30 秒重建一次；
/// 这里只包住真正含相对时间的那一小块，其余部分（封面、行、菜单）不重建。
///
/// 为什么是 30 秒：`relativePlayedAt` 的分档最小粒度是「分钟」，
/// 30 秒能保证跨分钟时最多晚半拍，而每秒 tick 是无谓的 setState。
library;

import 'dart:async';

import 'package:flutter/widgets.dart';

class PeriodicRebuild extends StatefulWidget {
  const PeriodicRebuild({
    super.key,
    this.period = const Duration(seconds: 30),
    required this.builder,
  });

  final Duration period;
  final WidgetBuilder builder;

  @override
  State<PeriodicRebuild> createState() => _PeriodicRebuildState();
}

class _PeriodicRebuildState extends State<PeriodicRebuild> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(widget.period, (_) {
      // 页面切走/热重载时可能已经 unmount，setState 会抛。
      if (mounted) setState(() {});
    });
  }

  @override
  void didUpdateWidget(PeriodicRebuild old) {
    super.didUpdateWidget(old);
    if (old.period != widget.period) {
      _timer?.cancel();
      _timer = Timer.periodic(widget.period, (_) {
        if (mounted) setState(() {});
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context);
}
