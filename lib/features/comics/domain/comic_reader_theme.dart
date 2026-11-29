// -------------------------------------------------------------------------
// 功能：漫画阅读器主题
//
// 四套阅读配色，只作用于漫画阅读器（画布、控制栏、目录、跳页和阅读设置），
// 与应用整体的浅色/深色设置独立。
// -------------------------------------------------------------------------

import 'package:flutter/material.dart';

enum ComicReaderTheme { cloudWhite, iceBlue, warmPaper, softSlate }

class ComicReaderPalette {
  const ComicReaderPalette({
    required this.canvas,
    required this.bar,
    required this.panel,
    required this.button,
    required this.textPrimary,
    required this.textSecondary,
    required this.accent,
    required this.accentText,
  });

  /// 阅读画布留白。
  final Color canvas;

  /// 竖屏底栏。
  final Color bar;

  /// 横屏右栏与弹层。
  final Color panel;

  /// 普通按钮底色。
  final Color button;

  final Color textPrimary;
  final Color textSecondary;

  /// 「目录」等强调按钮底色。
  final Color accent;
  final Color accentText;

  bool get isDark => canvas.computeLuminance() < 0.3;

  Color get disabledText => textSecondary.withValues(alpha: 0.38);
  Color get disabledButton => button.withValues(alpha: 0.55);
  Color get divider => textSecondary.withValues(alpha: 0.16);

  /// 弹层里用于强调当前项的可读色（区别于按钮底色）。
  Color get highlight {
    if (isDark) return const Color(0xFF9DB0FF);
    return accent.computeLuminance() > 0.5 ? accentText : accent;
  }

  /// 透明顶栏上的文字与控件。
  Color get overlayText => Colors.white;
  Color get overlayButton => Colors.black.withValues(alpha: 0.28);
  Color get badgeBackground => const Color(0xCC0B0D14);
  Color get badgeText => Colors.white;
}

extension ComicReaderThemeX on ComicReaderTheme {
  String get label {
    switch (this) {
      case ComicReaderTheme.cloudWhite:
        return '清爽云白';
      case ComicReaderTheme.iceBlue:
        return '冰晶浅蓝';
      case ComicReaderTheme.warmPaper:
        return '纸书暖白';
      case ComicReaderTheme.softSlate:
        return '柔和岩灰';
    }
  }

  ComicReaderPalette get palette {
    switch (this) {
      case ComicReaderTheme.cloudWhite:
        return const ComicReaderPalette(
          canvas: Color(0xFFE5E9F0),
          bar: Color(0xFFF4F6FA),
          panel: Color(0xFFF6F7FB),
          button: Color(0xFFFFFFFF),
          textPrimary: Color(0xFF172437),
          textSecondary: Color(0xFF53627B),
          accent: Color(0xFFE8EDFF),
          accentText: Color(0xFF3448A9),
        );
      case ComicReaderTheme.iceBlue:
        return const ComicReaderPalette(
          canvas: Color(0xFFDFE6F2),
          bar: Color(0xFFEEF3FB),
          panel: Color(0xFFEEF3FB),
          button: Color(0xFFFFFFFF),
          textPrimary: Color(0xFF172437),
          textSecondary: Color(0xFF4A6079),
          accent: Color(0xFF405BE0),
          accentText: Color(0xFFFFFFFF),
        );
      case ComicReaderTheme.warmPaper:
        return const ComicReaderPalette(
          canvas: Color(0xFFE7E2D8),
          bar: Color(0xFFF5F2EB),
          panel: Color(0xFFF6F3EC),
          button: Color(0xFFFDFCF9),
          textPrimary: Color(0xFF302B25),
          textSecondary: Color(0xFF62574B),
          accent: Color(0xFF2F3E4E),
          accentText: Color(0xFFFFFFFF),
        );
      case ComicReaderTheme.softSlate:
        return const ComicReaderPalette(
          canvas: Color(0xFF1E232E),
          bar: Color(0xFF282E3D),
          panel: Color(0xFF2B3242),
          button: Color(0xFF363F54),
          textPrimary: Color(0xFFF4F6FA),
          textSecondary: Color(0xFFB7C3D6),
          accent: Color(0xFF4563DE),
          accentText: Color(0xFFFFFFFF),
        );
    }
  }

  Color get swatch => palette.canvas;

  static ComicReaderTheme parse(String? value) {
    for (final ComicReaderTheme theme in ComicReaderTheme.values) {
      if (theme.name == value) return theme;
    }
    return ComicReaderTheme.cloudWhite;
  }
}
