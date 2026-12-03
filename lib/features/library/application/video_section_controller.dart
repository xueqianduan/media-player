// -------------------------------------------------------------------------
// 功能：视频页分区状态
//
// 主要内容：
// - 本机 / 云库分段，供全局「查看云库」快捷动作切换
// -------------------------------------------------------------------------

import 'package:flutter_riverpod/flutter_riverpod.dart';

final NotifierProvider<VideoSectionController, int> videoSectionProvider =
    NotifierProvider<VideoSectionController, int>(VideoSectionController.new);

/// 0 = 本机，1 = 云库。
class VideoSectionController extends Notifier<int> {
  @override
  int build() => 0;

  void select(int value) {
    final int next = value.clamp(0, 1);
    if (state == next) return;
    state = next;
  }
}
