// -------------------------------------------------------------------------
// 功能：我的页面
//
// 主要内容：
// - 全媒体资产概览与 5 TB 云库状态
// - 视频 / 音乐扫描管理
// - 磁力入口开关、播放/外观/存储设置
// -------------------------------------------------------------------------

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/ui_kit.dart';
import '../../comics/application/comics_controller.dart';
import '../../comics/domain/comic_models.dart';
import '../../library/application/library_controller.dart';
import '../../library/domain/models.dart';
import '../../music/application/music_controller.dart';
import '../../settings/application/settings_controller.dart';
import '../../settings/domain/app_settings.dart';

/// 我的页。
class ProfilePage extends ConsumerWidget {
  const ProfilePage({super.key});

  static const String version = '2.1.2';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final LibraryState library = ref.watch(libraryControllerProvider);
    final MusicState music = ref.watch(musicControllerProvider);
    final List<ComicBook> comics = ref.watch(comicsControllerProvider);
    final AppSettings settings = ref.watch(settingsControllerProvider);

    return SafeArea(
      bottom: false,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 28),
        children: <Widget>[
          const PageHeader(
            title: '我的',
            padding: EdgeInsets.fromLTRB(0, 8, 0, 14),
          ),
          AppCard(
            padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 6),
            child: Row(
              children: <Widget>[
                _AssetStat(
                  icon: Icons.movie_outlined,
                  label: '视频',
                  value: '${library.media.length}',
                ),
                _AssetStat(
                  icon: Icons.music_note_rounded,
                  label: '音乐',
                  value: '${music.tracks.length}',
                ),
                _AssetStat(
                  icon: Icons.auto_stories_outlined,
                  label: '图集',
                  value: '${comics.length}',
                ),
                const _AssetStat(
                  icon: Icons.cloud_outlined,
                  label: '云库',
                  value: '0',
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          AppCard(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
            child: Row(
              children: <Widget>[
                Container(
                  width: 44,
                  height: 44,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: context.softPrimary,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(
                    Icons.cloud_queue_rounded,
                    size: 22,
                    color: AppColors.primary,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Text(
                            '5 TB 云片库',
                            style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w700,
                              color: context.textPrimary,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: context.softPrimary,
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: const Text(
                              '未连接',
                              style: TextStyle(
                                fontSize: 9,
                                color: AppColors.primary,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Google Drive 接入位 · 接入后可串流云端片库',
                        style: TextStyle(
                          fontSize: 10.5,
                          color: context.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(
                  Icons.lock_outline_rounded,
                  size: 16,
                  color: context.textSecondary,
                ),
              ],
            ),
          ),
          const SectionHeader(title: '扫描管理'),
          AppCard(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Column(
              children: <Widget>[
                _ScanRow(
                  icon: Icons.video_library_outlined,
                  title: '视频与相册',
                  subtitle:
                      '${library.media.length} 个视频 · '
                      '${library.folders.length} 个文件夹 · '
                      '${formatBytes(library.totalSize)}',
                  busy: library.isScanning,
                  onTap: () =>
                      ref.read(libraryControllerProvider.notifier).scan(),
                ),
                Divider(height: 1, color: context.dividerColor),
                _ScanRow(
                  icon: Icons.library_music_outlined,
                  title: '音乐与 MP4',
                  subtitle: music.isScanning
                      ? (music.scanMessage ?? '正在扫描…')
                      : '${music.tracks.length} 首曲目 · '
                            '${music.playlists.length} 个播放列表',
                  busy: music.isScanning,
                  onTap: () =>
                      ref.read(musicControllerProvider.notifier).scan(),
                ),
                Divider(height: 1, color: context.dividerColor),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 10, 4),
                  child: Row(
                    children: <Widget>[
                      Icon(
                        Icons.movie_filter_outlined,
                        size: 20,
                        color: context.textSecondary,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Text(
                              'MP4 听歌',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: context.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '把视频库里的 MP4 也纳入音乐列表',
                              style: TextStyle(
                                fontSize: 10.5,
                                color: context.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Switch(
                        value: settings.musicScanMp4,
                        onChanged: (bool value) => ref
                            .read(settingsControllerProvider.notifier)
                            .setMusicScanMp4(value),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          AppCard(
            padding: const EdgeInsets.fromLTRB(16, 6, 10, 6),
            child: Row(
              children: <Widget>[
                Icon(
                  Icons.link_rounded,
                  size: 20,
                  color: context.textSecondary,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        '显示磁力入口',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: context.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '在「发现」中显示磁力分段',
                        style: TextStyle(
                          fontSize: 10.5,
                          color: context.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                Switch(
                  value: settings.showMagnetEntry,
                  onChanged: (bool value) => ref
                      .read(settingsControllerProvider.notifier)
                      .setShowMagnetEntry(value),
                ),
              ],
            ),
          ),
          const SectionHeader(title: '设置'),
          AppCard(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Column(
              children: <Widget>[
                _SettingsRow(
                  icon: Icons.play_circle_outline_rounded,
                  label: '播放设置',
                  onTap: () => context.push('/settings/playback'),
                ),
                Divider(height: 1, indent: 52, color: context.dividerColor),
                _SettingsRow(
                  icon: Icons.palette_outlined,
                  label: '外观与主题',
                  onTap: () => context.push('/settings/appearance'),
                ),
                Divider(height: 1, indent: 52, color: context.dividerColor),
                _SettingsRow(
                  icon: Icons.perm_media_outlined,
                  label: '媒体扫描管理',
                  onTap: () => context.push('/settings/media'),
                ),
                Divider(height: 1, indent: 52, color: context.dividerColor),
                _SettingsRow(
                  icon: Icons.sd_storage_outlined,
                  label: '存储与缓存',
                  onTap: () => context.push('/settings/storage'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          AppCard(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Column(
              children: <Widget>[
                _SettingsRow(
                  icon: Icons.info_outline_rounded,
                  label: '关于 LumiPlayer',
                  trailing: Text(
                    'V$version',
                    style: TextStyle(
                      fontSize: 11,
                      color: context.textSecondary,
                    ),
                  ),
                  onTap: () => context.push('/about'),
                ),
                Divider(height: 1, indent: 52, color: context.dividerColor),
                _SettingsRow(
                  icon: Icons.help_outline_rounded,
                  label: '帮助与反馈',
                  onTap: () => context.push('/help'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          Center(
            child: Text(
              'LumiPlayer · 本地优先的媒体播放器',
              style: TextStyle(
                fontSize: 10,
                color: context.textSecondary.withValues(alpha: 0.8),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AssetStat extends StatelessWidget {
  const _AssetStat({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: 19, color: AppColors.primary),
          const SizedBox(height: 6),
          Text(
            value,
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w700,
              color: context.textPrimary,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            style: TextStyle(fontSize: 10.5, color: context.textSecondary),
          ),
        ],
      ),
    );
  }
}

class _ScanRow extends StatelessWidget {
  const _ScanRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.busy,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final bool busy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: busy ? null : onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
        child: Row(
          children: <Widget>[
            Icon(icon, size: 20, color: context.textSecondary),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: context.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    subtitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10.5,
                      height: 1.4,
                      color: context.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            busy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon(
                    Icons.refresh_rounded,
                    size: 19,
                    color: AppColors.primary,
                  ),
          ],
        ),
      ),
    );
  }
}

class _SettingsRow extends StatelessWidget {
  const _SettingsRow({
    required this.icon,
    required this.label,
    required this.onTap,
    this.trailing,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 13, 12, 13),
        child: Row(
          children: <Widget>[
            Icon(icon, size: 20, color: context.textSecondary),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                label,
                style: TextStyle(fontSize: 13.5, color: context.textPrimary),
              ),
            ),
            ?trailing,
            const SizedBox(width: 4),
            Icon(
              Icons.chevron_right_rounded,
              size: 19,
              color: context.textSecondary,
            ),
          ],
        ),
      ),
    );
  }
}
