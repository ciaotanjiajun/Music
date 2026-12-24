import 'dart:async';

import 'package:flutter/material.dart';

/// 页面级下拉刷新互斥锁：同一个页面同时只跑一个刷新任务。
///
/// 重复下拉直接复用正在进行的 Future，既不会发重复请求，也不会让
/// RefreshIndicator 提前收起——它拿到的是真实完成数据的那个 Future。
class RefreshGate {
  Future<void>? _active;

  bool get isRefreshing => _active != null;

  Future<void> run(Future<void> Function() task) {
    final active = _active;
    if (active != null) return active;
    final future = Future<void>.sync(task);
    _active = future;
    return future.whenComplete(() {
      if (identical(_active, future)) _active = null;
    });
  }
}

/// 单个页面/子页签的下拉刷新回调槽位。
class RefreshSlot {
  Future<void> Function()? _callback;

  void bind(Future<void> Function() callback) {
    _callback = callback;
  }

  void unbind(Future<void> Function() callback) {
    final current = _callback;
    if (current != null && current == callback) _callback = null;
  }

  Future<void> trigger() => _callback?.call() ?? Future<void>.value();
}

/// 把子页面的刷新回调注册给外层容器（例如插件页刷新当前子页当前标签）。
class RefreshScope extends InheritedWidget {
  const RefreshScope({
    super.key,
    required this.slot,
    required super.child,
  });

  final RefreshSlot slot;

  static RefreshSlot? maybeSlotOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<RefreshScope>()?.slot;

  @override
  bool updateShouldNotify(RefreshScope oldWidget) =>
      !identical(slot, oldWidget.slot);
}

/// 自动把当前 State 的 [onPullRefresh] 注册给最近一层 [RefreshScope]。
mixin RefreshScopeBinding<T extends StatefulWidget> on State<T> {
  RefreshSlot? _refreshSlot;
  Future<void> Function()? _refreshCallback;

  Future<void> onPullRefresh();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final slot = RefreshScope.maybeSlotOf(context);
    if (identical(slot, _refreshSlot)) return;
    final oldSlot = _refreshSlot;
    final oldCallback = _refreshCallback;
    if (oldSlot != null && oldCallback != null) oldSlot.unbind(oldCallback);
    _refreshSlot = slot;
    _refreshCallback = onPullRefresh;
    slot?.bind(onPullRefresh);
  }

  @override
  void dispose() {
    final slot = _refreshSlot;
    final callback = _refreshCallback;
    if (slot != null && callback != null) slot.unbind(callback);
    super.dispose();
  }
}

/// 顶层下拉刷新容器：统包 RefreshIndicator + AlwaysScrollableScrollPhysics
/// 的 CustomScrollView，内容用 sliver 传入（空态 / 错误态用
/// [RefreshableStateView] 的 SliverFillRemaining 也可直接放进来）。
class RefreshableScrollView extends StatelessWidget {
  const RefreshableScrollView({
    super.key,
    required this.onRefresh,
    required this.slivers,
    this.controller,
    this.refreshKey,
    this.notificationPredicate,
  });

  final Future<void> Function() onRefresh;
  final List<Widget> slivers;
  final ScrollController? controller;
  final Key? refreshKey;
  final bool Function(ScrollNotification)? notificationPredicate;

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      key: refreshKey,
      onRefresh: onRefresh,
      notificationPredicate:
          notificationPredicate ?? defaultScrollNotificationPredicate,
      child: CustomScrollView(
        controller: controller,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: slivers,
      ),
    );
  }
}

/// 内容区（加载中 / 空态 / 错误态 / 短内容）的可下拉容器：
/// CustomScrollView + AlwaysScrollableScrollPhysics + SliverFillRemaining，
/// 即使只有一行文字或整页空态也能拉出刷新。
class RefreshableStateView extends StatelessWidget {
  const RefreshableStateView({
    super.key,
    required this.onRefresh,
    required this.child,
    this.refreshKey,
    this.padding,
  });

  final Future<void> Function() onRefresh;
  final Widget child;
  final Key? refreshKey;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      key: refreshKey,
      onRefresh: onRefresh,
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: padding == null
                  ? child
                  : Padding(padding: padding!, child: child),
            ),
          ),
        ],
      ),
    );
  }
}

/// 在刷新失败时保留旧数据并提示错误，供各页面统一复用。
void showRefreshFailure(BuildContext context, String message) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text(message),
      behavior: SnackBarBehavior.floating,
      duration: const Duration(seconds: 3),
    ));
}
