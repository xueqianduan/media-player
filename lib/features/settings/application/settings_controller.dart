// -------------------------------------------------------------------------
// 功能：设置状态控制器
//
// 主要内容：
// - AppSettings 的读写与落盘
// - 底部导航 tab 状态 NavTabController
// -------------------------------------------------------------------------

import 'dart:async';

import 'package:flutter/material.dart' hide RepeatMode;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/providers.dart';
import '../../library/domain/models.dart';
import '../data/settings_repository.dart';
import '../domain/app_settings.dart';

/// 设置控制器：所有设置项都会立即持久化。
class SettingsController extends Notifier<AppSettings> {
  @override
  AppSettings build() => ref.watch(initialSettingsProvider);

  SettingsRepository get _repository => ref.read(settingsRepositoryProvider);

  void setThemeMode(AppThemeMode mode) {
    _update(state.copyWith(themeMode: mode));
  }

  void setDefaultSpeed(double speed) {
    _update(state.copyWith(defaultSpeed: speed));
  }

  void setGesturesEnabled(bool enabled) {
    _update(state.copyWith(gesturesEnabled: enabled));
  }

  void setResumePrompt(bool enabled) {
    _update(state.copyWith(resumePrompt: enabled));
  }

  void setKeepScreenOn(bool enabled) {
    _update(state.copyWith(keepScreenOn: enabled));
  }

  void setSortOption(SortOption option) {
    _update(state.copyWith(sortOption: option));
  }

  void markScreenshotTipShown() {
    _update(state.copyWith(screenshotTipShown: true));
  }

  void setLongPressSpeed(double speed) {
    _update(state.copyWith(longPressSpeed: speed));
  }

  void setVideoScaleMode(VideoScaleMode mode) {
    _update(state.copyWith(videoScaleMode: mode));
  }

  void setSubtitleFontSize(SubtitleFontSize size) {
    if (state.subtitleFontSize == size) return;
    _update(state.copyWith(subtitleFontSize: size));
  }

  void setSubtitlePosition(SubtitlePosition position) {
    if (state.subtitlePosition == position) return;
    _update(state.copyWith(subtitlePosition: position));
  }

  void setPlaylistRepeatMode(RepeatMode mode) {
    _update(state.copyWith(playlistRepeatMode: mode));
  }

  void setViewMode(ViewMode mode) {
    _update(state.copyWith(viewMode: mode));
  }

  // ===== 直播飘屏弹幕 =====

  /// 漫画阅读器主题；未知值由阅读器回退为清爽云白。
  void setComicReaderTheme(String value) {
    if (state.comicReaderTheme == value) return;
    _update(state.copyWith(comicReaderTheme: value));
  }

  /// 显示/隐藏「发现 → 磁力」占位入口。
  void setShowMagnetEntry(bool value) {
    if (state.showMagnetEntry == value) return;
    _update(state.copyWith(showMagnetEntry: value));
  }

  /// 音乐扫描是否包含 MP4。
  void setMusicScanMp4(bool value) {
    if (state.musicScanMp4 == value) return;
    _update(state.copyWith(musicScanMp4: value));
  }

  void setDanmakuEnabled(bool enabled) {
    _update(state.copyWith(danmakuEnabled: enabled));
  }

  void setDanmakuArea(double area) {
    _update(state.copyWith(danmakuArea: area.clamp(0.1, 1.0)));
  }

  void setDanmakuOpacity(double opacity) {
    _update(state.copyWith(danmakuOpacity: opacity.clamp(0.2, 1.0)));
  }

  void setDanmakuFontScale(double scale) {
    _update(state.copyWith(danmakuFontScale: scale.clamp(0.5, 2.0)));
  }

  void setDanmakuSpeed(double speed) {
    _update(state.copyWith(danmakuSpeed: speed.clamp(0.5, 2.0)));
  }

  void resetDanmakuStyle() {
    _update(
      state.copyWith(
        danmakuArea: 0.5,
        danmakuOpacity: 0.8,
        danmakuFontScale: 1.0,
        danmakuSpeed: 1.0,
      ),
    );
  }

  void toggleViewMode() {
    setViewMode(
      state.viewMode == ViewMode.list ? ViewMode.grid : ViewMode.list,
    );
  }

  void _update(AppSettings next) {
    state = next;
    unawaited(_repository.save(next));
  }
}

final NotifierProvider<SettingsController, AppSettings>
settingsControllerProvider = NotifierProvider<SettingsController, AppSettings>(
  SettingsController.new,
);

/// 应用主题模式。
final Provider<ThemeMode> themeModeProvider = Provider<ThemeMode>((Ref ref) {
  final AppThemeMode mode = ref.watch(
    settingsControllerProvider.select(
      (AppSettings settings) => settings.themeMode,
    ),
  );
  switch (mode) {
    case AppThemeMode.system:
      return ThemeMode.system;
    case AppThemeMode.light:
      return ThemeMode.light;
    case AppThemeMode.dark:
      return ThemeMode.dark;
  }
});

/// 底部导航索引。
class NavTabController extends Notifier<int> {
  @override
  int build() => 0;

  void select(int index) {
    if (index == state) return;
    state = index;
  }
}

final NotifierProvider<NavTabController, int> navTabProvider =
    NotifierProvider<NavTabController, int>(NavTabController.new);
