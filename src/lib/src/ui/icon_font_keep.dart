// ignore: deprecated_member_use
import 'package:flutter/material.dart';

/// Material 组件在运行期可能隐式使用的图标码位。
///
/// 这里只保留常量列表，不参与界面绘制；导入后 Flutter 的图标树摇会把这些
/// 码位收进随包 MaterialIcons 子集，避免 Android 发布包缺码位时界面出现空白。
const List<IconData> kMaterialImplicitIconData = <IconData>[
  Icons.notifications_active_rounded,
  Icons.arrow_back,
  Icons.arrow_back_ios_new_rounded,
  Icons.arrow_back_ios,
  Icons.arrow_back_rounded,
  Icons.arrow_forward,
  Icons.arrow_forward_ios,
  Icons.arrow_drop_down,
  Icons.arrow_drop_up,
  Icons.more_vert,
  Icons.more_horiz,
  Icons.more_vert_rounded,
  Icons.more_horiz_rounded,
  Icons.close,
  Icons.menu,
  Icons.done,
  Icons.check,
  Icons.cancel,
  Icons.clear,
  Icons.expand_more,
  Icons.chevron_left,
  Icons.chevron_right,
  Icons.drag_handle,
  Icons.edit,
  Icons.favorite,
  Icons.search,
  Icons.share,
  Icons.ios_share,
  Icons.add_circle,
  Icons.person,
  Icons.question_mark,
  Icons.support,
  Icons.keyboard_outlined,
  Icons.skip_next,
  Icons.skip_previous,
  Icons.delete,
  Icons.refresh,
  Icons.error_rounded,
];