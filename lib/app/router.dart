// -------------------------------------------------------------------------
// 功能：路由表
//
// 主要内容：
// - 所有页面路径与参数解析
// - 播放器/网络页的 extra 参数处理
// - 缺失参数与缺失页面的兜底 UI
// -------------------------------------------------------------------------

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../core/theme/app_theme.dart';
import '../features/category/presentation/categories_page.dart';
import '../features/category/presentation/category_detail_page.dart';
import '../features/favorites/presentation/favorites_page.dart';
import '../features/history/presentation/recent_page.dart';
import '../features/library/presentation/all_videos_page.dart';
import '../features/library/presentation/folder_page.dart';
import '../features/library/presentation/search_page.dart';
import '../features/library/presentation/video_actions.dart';
import '../features/network/domain/live_models.dart';
import '../features/network/presentation/live_player_page.dart';
import '../features/network/presentation/live_search_page.dart';
import '../features/network/presentation/network_video_page.dart';
import '../features/player/presentation/player_page.dart';
import '../features/playlist/presentation/playlist_detail_page.dart';
import '../features/playlist/presentation/playlists_page.dart';
import '../features/settings/presentation/info_pages.dart';
import '../features/settings/presentation/library_settings_pages.dart';
import '../features/settings/presentation/settings_pages.dart';
import '../features/shell/presentation/home_shell.dart';
import '../features/comics/presentation/comic_chapter_page.dart';
import '../features/comics/presentation/comic_detail_page.dart';
import '../features/music/presentation/music_player_page.dart';
import '../features/music/presentation/music_playlist_page.dart';
import '../features/comics/presentation/comic_manage_page.dart';
import '../features/comics/presentation/comic_reader_page.dart';
import '../features/transfer/domain/transfer_models.dart';
import '../features/transfer/presentation/select_files_page.dart';
import '../features/transfer/presentation/transfer_receive_page.dart';
import '../features/transfer/presentation/transfer_records_page.dart';
import '../features/transfer/presentation/transfer_scan_page.dart';
import '../features/transfer/presentation/transfer_task_page.dart';

/// 构建应用路由。测试中也可以调用它获得独立实例。
GoRouter buildRouter({String initialLocation = '/'}) {
  return GoRouter(
    initialLocation: initialLocation,
    routes: <RouteBase>[
      GoRoute(path: '/', builder: (_, _) => const HomeShell()),
      GoRoute(
        path: '/transfer/select',
        builder: (BuildContext context, GoRouterState state) {
          final TransferSendRequest request = _sendRequestFrom(state.extra);
          return SelectFilesPage(
            initialFiles: request.files,
            fromPlayer: request.fromPlayer,
          );
        },
      ),
      GoRoute(
        path: '/transfer/receive',
        builder: (_, _) => const TransferReceivePage(),
      ),
      GoRoute(
        path: '/transfer/scan',
        builder: (BuildContext context, GoRouterState state) =>
            TransferScanPage(request: _sendRequestFrom(state.extra)),
      ),
      GoRoute(
        path: '/transfer/task',
        builder: (BuildContext context, GoRouterState state) =>
            TransferTaskPage(fromPlayer: state.extra == true),
      ),
      GoRoute(
        path: '/transfer/records',
        builder: (_, _) => const TransferRecordsPage(),
      ),
      GoRoute(
        path: '/music/player',
        builder: (BuildContext context, GoRouterState state) =>
            const MusicPlayerPage(),
      ),
      GoRoute(
        path: '/music/playlists/:id',
        builder: (BuildContext context, GoRouterState state) =>
            MusicPlaylistPage(playlistId: state.pathParameters['id']!),
      ),
      GoRoute(
        path: '/comics/:id',
        builder: (BuildContext context, GoRouterState state) =>
            ComicDetailPage(bookId: state.pathParameters['id']!),
      ),
      GoRoute(
        path: '/comics/:id/manage',
        builder: (BuildContext context, GoRouterState state) =>
            ComicManagePage(bookId: state.pathParameters['id']!),
      ),
      GoRoute(
        path: '/comics/:id/chapter/:chapterId',
        builder: (BuildContext context, GoRouterState state) =>
            ComicChapterPage(
              bookId: state.pathParameters['id']!,
              chapterId: state.pathParameters['chapterId']!,
            ),
      ),
      GoRoute(
        path: '/comics/:id/read',
        builder: (BuildContext context, GoRouterState state) => ComicReaderPage(
          bookId: state.pathParameters['id']!,
          chapterId: state.uri.queryParameters['chapter'],
        ),
      ),
      GoRoute(
        path: '/folder/:id',
        builder: (BuildContext context, GoRouterState state) =>
            FolderPage(folderId: state.pathParameters['id']!),
      ),
      GoRoute(path: '/videos', builder: (_, _) => const AllVideosPage()),
      GoRoute(
        path: '/search',
        builder: (BuildContext context, GoRouterState state) =>
            SearchPage(folderId: state.uri.queryParameters['folder']),
      ),
      GoRoute(path: '/favorites', builder: (_, _) => const FavoritesPage()),
      GoRoute(path: '/categories', builder: (_, _) => const CategoriesPage()),
      GoRoute(
        path: '/categories/:id',
        builder: (BuildContext context, GoRouterState state) =>
            CategoryDetailPage(categoryId: state.pathParameters['id']!),
      ),
      GoRoute(path: '/playlists', builder: (_, _) => const PlaylistsPage()),
      GoRoute(
        path: '/playlists/:id',
        builder: (BuildContext context, GoRouterState state) =>
            PlaylistDetailPage(playlistId: state.pathParameters['id']!),
      ),
      GoRoute(path: '/recent', builder: (_, _) => const RecentPage()),
      GoRoute(
        path: '/network/search',
        builder: (BuildContext context, GoRouterState state) => LiveSearchPage(
          target: (state.extra as LiveSourceSlot?) ?? LiveSourceSlot.picture,
        ),
      ),
      GoRoute(
        path: '/network/live',
        builder: (BuildContext context, GoRouterState state) {
          final LivePlayArgs? args = state.extra as LivePlayArgs?;
          if (args == null) return const _MissingRouteArgs();
          return LivePlayerPage(args: args);
        },
      ),
      GoRoute(
        path: '/network/video',
        builder: (BuildContext context, GoRouterState state) {
          final NetworkVideo? video = state.extra as NetworkVideo?;
          if (video == null) return const _MissingRouteArgs();
          return NetworkVideoPage(video: video);
        },
      ),
      GoRoute(
        path: '/hidden-folders',
        builder: (_, _) => const HiddenFoldersPage(),
      ),
      GoRoute(
        path: '/settings/media',
        builder: (_, _) => const MediaScanPage(),
      ),
      GoRoute(
        path: '/settings/playback',
        builder: (_, _) => const PlaybackSettingsPage(),
      ),
      GoRoute(
        path: '/settings/appearance',
        builder: (_, _) => const AppearancePage(),
      ),
      GoRoute(
        path: '/settings/storage',
        builder: (_, _) => const StoragePage(),
      ),
      GoRoute(path: '/about', builder: (_, _) => const AboutPage()),
      GoRoute(path: '/privacy', builder: (_, _) => const PrivacyPage()),
      GoRoute(path: '/help', builder: (_, _) => const HelpPage()),
      GoRoute(
        path: '/player',
        builder: (BuildContext context, GoRouterState state) {
          final Object? extra = state.extra;
          if (extra is PlayerArgs) return PlayerPage(args: extra);
          return const _MissingPlayerPage();
        },
      ),
    ],
    errorBuilder: (BuildContext context, GoRouterState state) {
      return Scaffold(
        backgroundColor: context.appBackground,
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const Icon(
                Icons.explore_off_rounded,
                size: 40,
                color: AppColors.primary,
              ),
              const SizedBox(height: 12),
              Text(
                '页面不存在',
                style: TextStyle(fontSize: 14, color: context.textPrimary),
              ),
              const SizedBox(height: 12),
              TextButton(
                onPressed: () => context.go('/'),
                child: const Text('回到首页'),
              ),
            ],
          ),
        ),
      );
    },
  );
}

/// 应用级单例路由。
final GoRouter appRouter = buildRouter();

class _MissingPlayerPage extends StatelessWidget {
  const _MissingPlayerPage();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const Icon(
              Icons.play_disabled_rounded,
              color: Colors.white54,
              size: 40,
            ),
            const SizedBox(height: 12),
            const Text('没有可播放的视频', style: TextStyle(color: Colors.white70)),
            const SizedBox(height: 16),
            TextButton(
              onPressed: () =>
                  context.canPop() ? context.pop() : context.go('/'),
              child: const Text('返回'),
            ),
          ],
        ),
      ),
    );
  }
}

/// 深链或进程恢复后 extra 丢失时的兜底页。
class _MissingRouteArgs extends StatelessWidget {
  const _MissingRouteArgs();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.appBackground,
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              '播放参数已失效，请返回重新选择',
              style: TextStyle(fontSize: 13, color: context.textSecondary),
            ),
            const SizedBox(height: 14),
            TextButton(
              onPressed: () => context.go('/'),
              child: const Text('返回首页'),
            ),
          ],
        ),
      ),
    );
  }
}

/// 兼容旧的「直接传文件列表」调用，统一成发送请求。
TransferSendRequest _sendRequestFrom(Object? extra) {
  if (extra is TransferSendRequest) return extra;
  return TransferSendRequest(
    files: extra is List<TransferFile> ? extra : const <TransferFile>[],
  );
}
