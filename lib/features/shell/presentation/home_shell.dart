// -------------------------------------------------------------------------
// 功能：底部导航壳
//
// 主要内容：
// - 五个 tab 的切换与索引状态
// - 自定义底部导航栏样式
// -------------------------------------------------------------------------

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/providers.dart';
import '../../../core/theme/app_theme.dart';
import '../../library/application/library_controller.dart';
import '../../library/application/video_section_controller.dart';
import '../../library/data/media_scanner.dart';
import '../../library/domain/models.dart';
import '../../discover/presentation/discover_page.dart';
import '../../library/presentation/local_page.dart';
import '../../music/presentation/music_page.dart';
import '../../magnet/data/magnet_api.dart';
import '../../magnet/presentation/magnet_page.dart';
import '../../magnet/presentation/magnet_task_sheet.dart';
import '../../profile/presentation/profile_page.dart';
import '../../settings/application/settings_controller.dart';

/// 应用外壳：四个底部导航入口。
class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key});

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell>
    with WidgetsBindingObserver {
  bool _magnetOpen = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    magnetChannel.setMethodCallHandler((MethodCall call) async {
      if (call.method == 'linkAvailable') await _inspectMagnet();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_maybeScan());
      unawaited(_inspectMagnet());
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    magnetChannel.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_inspectMagnet());
  }

  Future<void> _inspectMagnet() async {
    if (!mounted || _magnetOpen || ModalRoute.of(context)?.isCurrent == false) {
      return;
    }
    _magnetOpen = true;
    try {
      String? incoming;
      try {
        incoming = await magnetChannel.invokeMethod<String>('takeLink');
      } on MissingPluginException {
        // External intents are supplied by the Android host.
      }
      if (!mounted) return;
      if (incoming == null &&
          ref.read(settingsControllerProvider).showMagnetEntry) {
        // 从后台切回时窗口可能还没拿到焦点，短暂延迟再读剪贴板。
        await Future<void>.delayed(const Duration(milliseconds: 200));
        if (!mounted) return;
        final ClipboardData? clipboard = await Clipboard.getData(
          Clipboard.kTextPlain,
        );
        incoming = magnetIn(clipboard?.text);
        if (incoming != null && !await markMagnetClipboard(incoming)) return;
      } else if (incoming != null) {
        await markMagnetClipboard(incoming);
      }
      if (!mounted || incoming == null) return;
      final MagnetJson? job = await showMagnetTaskSheet(
        context,
        magnet: incoming,
      );
      if (!mounted || job == null) return;
      if (Platform.isAndroid && job['destination'] == 'phone') {
        await magnetChannel.invokeMethod<void>('trackJob', <String, String>{
          'id': job['id'] as String,
        });
        if (!mounted) return;
      }
      final bool drive = job['destination'] != 'phone';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            drive ? '已加入云端离线任务，完成后可在「视频 · 云库」观看' : '已加入离线队列，完成后自动保存到本机',
          ),
          action: drive
              ? SnackBarAction(
                  label: '查看',
                  onPressed: () {
                    ref.read(navTabProvider.notifier).select(0);
                    ref.read(videoSectionProvider.notifier).select(1);
                  },
                )
              : null,
        ),
      );
    } on PlatformException {
      // The user can paste manually if the platform denies clipboard access.
    } finally {
      _magnetOpen = false;
    }
  }

  Future<void> _maybeScan() async {
    final LibraryState state = ref.read(libraryControllerProvider);
    if (state.isScanning) return;
    final MediaScanner scanner = ref.read(mediaScannerProvider);

    // 当前平台不支持自动扫描：只更新提示，不涉及权限弹窗。
    if (!scanner.isSupported) {
      await ref.read(libraryControllerProvider.notifier).scan();
      return;
    }
    // 已授权且视频库为空（例如清空索引后）时自动重建列表；
    // 首次启动先展示权限说明，由用户点击「授权访问」后再申请，避免启动即弹系统框。
    if (state.permission.canRead && state.media.isEmpty) {
      await ref.read(libraryControllerProvider.notifier).scan();
    }
  }

  @override
  Widget build(BuildContext context) {
    final int index = ref.watch(navTabProvider);

    return Scaffold(
      backgroundColor: context.appBackground,
      body: IndexedStack(
        index: index,
        children: <Widget>[
          const VideoPage(),
          const MusicPage(),
          DiscoverPage(active: index == 2),
          const ProfilePage(),
        ],
      ),
      bottomNavigationBar: Container(
        decoration: BoxDecoration(
          color: context.cardColor,
          border: Border(
            top: BorderSide(color: context.dividerColor, width: 0.8),
          ),
        ),
        child: SafeArea(
          top: false,
          child: SizedBox(
            height: 58,
            child: Row(
              children: <Widget>[
                _NavItem(
                  icon: Icons.movie_outlined,
                  activeIcon: Icons.movie_rounded,
                  label: '视频',
                  selected: index == 0,
                  onTap: () => ref.read(navTabProvider.notifier).select(0),
                ),
                _NavItem(
                  icon: Icons.music_note_outlined,
                  activeIcon: Icons.music_note_rounded,
                  label: '音乐',
                  selected: index == 1,
                  onTap: () => ref.read(navTabProvider.notifier).select(1),
                ),
                _NavItem(
                  icon: Icons.explore_outlined,
                  activeIcon: Icons.explore_rounded,
                  label: '发现',
                  selected: index == 2,
                  onTap: () => ref.read(navTabProvider.notifier).select(2),
                ),
                _NavItem(
                  icon: Icons.person_outline_rounded,
                  activeIcon: Icons.person_rounded,
                  label: '我的',
                  selected: index == 3,
                  onTap: () => ref.read(navTabProvider.notifier).select(3),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.icon,
    required this.activeIcon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final IconData activeIcon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final Color color = selected ? AppColors.primary : context.textSecondary;
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 4),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOut,
            decoration: BoxDecoration(
              color: selected ? context.softPrimary : Colors.transparent,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                Icon(selected ? activeIcon : icon, size: 20, color: color),
                const SizedBox(height: 2),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 9.5,
                    color: color,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
