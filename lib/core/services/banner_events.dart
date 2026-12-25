import 'package:flutter/foundation.dart';

/// 首页横幅刷新事件：通知已读、切回首页等时机触发，让横幅重新读取
/// 签到状态、未读通知数与每日一言。
class BannerEvents {
  static final ValueNotifier<int> refresh = ValueNotifier<int>(0);

  static void triggerRefresh() {
    refresh.value++;
  }
}

/// 主框架 Tab 切换入口：横幅等子组件可直接切到指定 Tab，避免依赖
/// BuildContext 向上查找主框架。
class AppTabController {
  static void Function(int index)? selectTab;

  static void open(int index) {
    selectTab?.call(index);
  }
}
