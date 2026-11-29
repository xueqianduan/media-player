// -------------------------------------------------------------------------
// 功能：漫画图片导入确认
//
// 按文件名自然排序展示缩略图，可倒序、拖动调整，确认后返回最终页序。
// -------------------------------------------------------------------------

import 'dart:io';

import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/ui_kit.dart';
import '../data/comic_storage.dart';
import '../domain/comic_models.dart';

class ComicImportConfirmPage extends StatefulWidget {
  const ComicImportConfirmPage({
    super.key,
    required this.files,
    required this.title,
  });

  final List<ComicImportFile> files;
  final String title;

  @override
  State<ComicImportConfirmPage> createState() => _ComicImportConfirmPageState();
}

class _ComicImportConfirmPageState extends State<ComicImportConfirmPage> {
  late List<ComicImportFile> _files;

  @override
  void initState() {
    super.initState();
    _files = List<ComicImportFile>.of(widget.files)
      ..sort(
        (ComicImportFile a, ComicImportFile b) =>
            compareNaturalName(a.name, b.name),
      );
  }

  void _reverse() {
    setState(() => _files = _files.reversed.toList());
  }

  void _reorder(int oldIndex, int newIndex) {
    setState(() {
      int target = newIndex;
      if (target > oldIndex) target -= 1;
      final ComicImportFile moved = _files.removeAt(oldIndex);
      _files.insert(target, moved);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.appBackground,
      appBar: AppBar(
        backgroundColor: context.appBackground,
        elevation: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const Text('确认页序'),
            Text(
              widget.title,
              style: TextStyle(fontSize: 11, color: context.textSecondary),
            ),
          ],
        ),
        actions: <Widget>[
          TextButton(onPressed: _reverse, child: const Text('倒序')),
        ],
      ),
      body: _files.isEmpty
          ? const EmptyState(
              icon: Icons.image_outlined,
              title: '没有可导入的图片',
              message: '请返回重新选择。',
            )
          : Column(
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
                  child: Row(
                    children: <Widget>[
                      Icon(
                        Icons.info_outline_rounded,
                        size: 14,
                        color: context.textSecondary,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '已按文件名自然排序，可拖动调整；加入后会追加到这一话末尾。',
                          style: TextStyle(
                            fontSize: 11,
                            height: 1.5,
                            color: context.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: ReorderableListView.builder(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                    itemCount: _files.length,
                    // ignore: deprecated_member_use
                    onReorder: _reorder,
                    itemBuilder: (BuildContext context, int index) {
                      final ComicImportFile file = _files[index];
                      return _ImportTile(
                        key: ValueKey<String>('${file.path}_$index'),
                        file: file,
                        index: index,
                      );
                    },
                  ),
                ),
                Container(
                  decoration: BoxDecoration(
                    color: context.cardColor,
                    border: Border(
                      top: BorderSide(color: context.dividerColor, width: 0.8),
                    ),
                  ),
                  child: SafeArea(
                    top: false,
                    minimum: const EdgeInsets.only(bottom: 6),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                      child: Row(
                        children: <Widget>[
                          Expanded(
                            child: OutlinedButton(
                              onPressed: () => Navigator.of(
                                context,
                              ).pop(<ComicImportFile>[]),
                              child: const Text('取消'),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            flex: 2,
                            child: FilledButton(
                              onPressed: () =>
                                  Navigator.of(context).pop(_files),
                              child: Text('加入（${_files.length} 张）'),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}

class _ImportTile extends StatelessWidget {
  const _ImportTile({super.key, required this.file, required this.index});

  final ComicImportFile file;
  final int index;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Container(
        decoration: BoxDecoration(
          color: context.cardColor,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: context.dividerColor, width: 0.7),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        child: Row(
          children: <Widget>[
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: SizedBox(
                width: 44,
                height: 58,
                child: Image.file(
                  File(file.path),
                  fit: BoxFit.cover,
                  cacheWidth: 132,
                  errorBuilder: (_, _, _) => ColoredBox(
                    color: context.softPrimary,
                    child: const Icon(
                      Icons.broken_image_outlined,
                      size: 18,
                      color: AppColors.primary,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '第 ${index + 1} 页',
                    style: TextStyle(
                      fontSize: 11,
                      color: context.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    file.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: context.textPrimary,
                    ),
                  ),
                ],
              ),
            ),
            ReorderableDragStartListener(
              index: index,
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Icon(
                  Icons.drag_handle_rounded,
                  size: 20,
                  color: context.textSecondary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
