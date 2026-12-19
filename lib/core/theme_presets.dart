import 'package:flutter/material.dart';

/// 主题种子色。
///
/// 完整 ColorScheme 由 `SeedColorScheme.fromSeeds` 按种子色和调色板风格
/// （`FlexSchemeVariant`）生成，这里只保存名称与种子色本身。
class ThemePreset {
  const ThemePreset({
    required this.name,
    required this.color,
  });

  final String name;
  final Color color;

  Color get primary => color;
}

/// 内置主题种子色，顺序、名称与「选择应用主题」页的圆盘网格一一对应。
const List<ThemePreset> kThemePresets = [
  ThemePreset(name: '默认绿', color: Color(0xFF26A03D)),
  ThemePreset(name: '粉红色', color: Color(0xFFFF7299)),
  ThemePreset(name: '红色', color: Color(0xFFF44336)),
  ThemePreset(name: '橙色', color: Color(0xFFFF9800)),
  ThemePreset(name: '琥珀色', color: Color(0xFFFFC107)),
  ThemePreset(name: '黄色', color: Color(0xFFFFEB3B)),
  ThemePreset(name: '酸橙色', color: Color(0xFFCDDC39)),
  ThemePreset(name: '浅绿色', color: Color(0xFF8BC34A)),
  ThemePreset(name: '绿色', color: Color(0xFF4CAF50)),
  ThemePreset(name: '青色', color: Color(0xFF009688)),
  ThemePreset(name: '蓝绿色', color: Color(0xFF00BCD4)),
  ThemePreset(name: '浅蓝色', color: Color(0xFF03A9F4)),
  ThemePreset(name: '蓝色', color: Color(0xFF2196F3)),
  ThemePreset(name: '靛蓝色', color: Color(0xFF3F51B5)),
  ThemePreset(name: '紫色', color: Color(0xFF9C27B0)),
  ThemePreset(name: '深紫色', color: Color(0xFF673AB7)),
  ThemePreset(name: '蓝灰色', color: Color(0xFF607D8B)),
  ThemePreset(name: '棕色', color: Color(0xFF795548)),
  ThemePreset(name: '灰色', color: Color(0xFF9E9E9E)),
];

/// 旧版主题预设下标 → 新版种子色下标。
///
/// 旧顺序：智教绿、海洋蓝、热情红、优雅紫、活力橙、静谧青。
const List<int> kLegacyThemePresetToSeed = [0, 12, 2, 14, 3, 9];

/// 页面过渡动画类型。
enum PageTransitionType {
  fadeUpwards,
  openUpwards,
  zoom,
  slide,
  fade,
}

extension PageTransitionTypeExt on PageTransitionType {
  String get label {
    switch (this) {
      case PageTransitionType.fadeUpwards:
        return '淡入上移';
      case PageTransitionType.openUpwards:
        return '向上展开';
      case PageTransitionType.zoom:
        return '缩放';
      case PageTransitionType.slide:
        return '左右滑动';
      case PageTransitionType.fade:
        return '淡入淡出';
    }
  }
}
