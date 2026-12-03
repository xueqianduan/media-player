// -------------------------------------------------------------------------
// 功能：发现页
//
// 主要内容：
// - 直播 / 图集 / 分享 / 磁力 四段胶囊
// - 直播内嵌原有 B 站工作台，分享内嵌文件传输，图集内嵌漫画与相册
// -------------------------------------------------------------------------

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/ui_kit.dart';
import '../../gallery/presentation/gallery_page.dart';
import '../../magnet/presentation/magnet_page.dart';
import '../../network/presentation/network_page.dart';
import '../../settings/application/settings_controller.dart';
import '../../settings/domain/app_settings.dart';
import '../../transfer/presentation/transfer_home_page.dart';

/// 发现页。
class DiscoverPage extends ConsumerStatefulWidget {
  const DiscoverPage({super.key, this.active = true});

  final bool active;

  @override
  ConsumerState<DiscoverPage> createState() => _DiscoverPageState();
}

class _DiscoverPageState extends ConsumerState<DiscoverPage> {
  int _segment = 0;

  @override
  Widget build(BuildContext context) {
    final bool showMagnet = ref.watch(
      settingsControllerProvider.select(
        (AppSettings value) => value.showMagnetEntry,
      ),
    );
    final List<({String label, IconData icon, Widget page})> segments =
        <({String label, IconData icon, Widget page})>[
          (
            label: '直播',
            icon: Icons.sensors_rounded,
            page: const NetworkPage(embedded: true),
          ),
          (
            label: '图集',
            icon: Icons.photo_library_outlined,
            page: const GalleryPage(),
          ),
          (
            label: '分享',
            icon: Icons.swap_horiz_rounded,
            page: const TransferHomePage(embedded: true),
          ),
          if (showMagnet)
            (
              label: '磁力',
              icon: Icons.link_rounded,
              page: MagnetPage(
                embedded: true,
                active: widget.active && _segment == 3,
              ),
            ),
        ];
    // 磁力入口被隐藏时回到第一个可见分段，避免停在已不存在的页。
    final int segment = _segment >= segments.length ? 0 : _segment;

    return SafeArea(
      bottom: false,
      child: Column(
        children: <Widget>[
          PageHeader(
            title: '发现',
            padding: const EdgeInsets.fromLTRB(16, 6, 10, 6),
            actions: segment == 0
                ? const <Widget>[BiliAccountCapsule()]
                : const <Widget>[],
          ),
          _buildSegmentBar(segments, segment),
          Expanded(
            child: IndexedStack(
              index: segment,
              children: <Widget>[
                for (final ({String label, IconData icon, Widget page}) item
                    in segments)
                  item.page,
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSegmentBar(
    List<({String label, IconData icon, Widget page})> segments,
    int segment,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Container(
        height: 38,
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: context.cardColor,
          borderRadius: BorderRadius.circular(11),
          border: Border.all(color: context.dividerColor, width: 0.8),
        ),
        child: Row(
          children: <Widget>[
            for (int i = 0; i < segments.length; i++)
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => setState(() => _segment = i),
                  child: Container(
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: segment == i
                          ? context.softPrimary
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: <Widget>[
                        Icon(
                          segments[i].icon,
                          size: 14,
                          color: segment == i
                              ? AppColors.primary
                              : context.textSecondary,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          segments[i].label,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: segment == i
                                ? FontWeight.w600
                                : FontWeight.w400,
                            color: segment == i
                                ? AppColors.primary
                                : context.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
