import 'package:flex_seed_scheme/flex_seed_scheme.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/haptics.dart';
import '../../core/services/app_state.dart';
import '../../core/theme_presets.dart';

/// 「选择应用主题」页：主题模式、调色板风格、动态取色和种子色圆盘。
class ThemeSelectPage extends StatefulWidget {
  const ThemeSelectPage({Key? key}) : super(key: key);

  @override
  State<ThemeSelectPage> createState() => _ThemeSelectPageState();
}

class _ThemeSelectPageState extends State<ThemeSelectPage> {
  /// 色盘预览的 ColorScheme 缓存，避免每次重建都重复生成 19 套配色。
  final Map<String, ColorScheme> _schemeCache = {};

  ColorScheme _schemeFor(Color seed, FlexSchemeVariant variant, Brightness b) {
    final key = '${seed.value}-${variant.name}-${b.name}';
    return _schemeCache.putIfAbsent(
      key,
      () => SeedColorScheme.fromSeeds(
        brightness: b,
        primaryKey: seed,
        variant: variant,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsState>();
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final disabled = scheme.onSurface.withOpacity(0.38);

    void haptic() => Haptics.play(
        enabled: settings.hapticsEnabled, level: settings.hapticsLevel);

    return Scaffold(
      appBar: AppBar(title: const Text('选择应用主题')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          ListTile(
            leading: const Icon(Icons.brightness_6_outlined),
            title: const Text('主题模式'),
            subtitle: Text('当前模式：${_modeLabel(settings.themeMode)}'),
            onTap: () => _pickThemeMode(settings),
          ),
          const Divider(height: 1),
          PopupMenuButton<FlexSchemeVariant>(
            enabled: !settings.dynamicColor,
            initialValue: settings.themeVariant,
            tooltip: '',
            onSelected: (v) {
              settings.setThemeVariant(v);
              haptic();
            },
            itemBuilder: (_) => [
              for (final v in FlexSchemeVariant.values)
                PopupMenuItem<FlexSchemeVariant>(
                  value: v,
                  child: Text(v.variantName),
                ),
            ],
            child: ListTile(
              leading: Icon(
                Icons.palette_outlined,
                color: settings.dynamicColor ? disabled : null,
              ),
              title: Text(
                '调色板风格',
                style: settings.dynamicColor ? TextStyle(color: disabled) : null,
              ),
              subtitle: Text(
                settings.themeVariant.variantName,
                style: settings.dynamicColor ? TextStyle(color: disabled) : null,
              ),
              trailing: Icon(
                Icons.arrow_drop_down,
                color: settings.dynamicColor ? disabled : null,
              ),
            ),
          ),
          const Divider(height: 1),
          ListTile(
            leading: Checkbox(
              value: settings.dynamicColor,
              onChanged: (v) {
                if (v != null) {
                  settings.setDynamicColor(v);
                  haptic();
                }
              },
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              visualDensity:
                  const VisualDensity(horizontal: -4, vertical: -4),
            ),
            title: const Text('动态取色'),
            onTap: () {
              settings.setDynamicColor(!settings.dynamicColor);
              haptic();
            },
          ),
          if (!settings.dynamicColor)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 14, 12, 12),
              child: Wrap(
                spacing: 28,
                runSpacing: 18,
                alignment: WrapAlignment.center,
                children: [
                  for (var i = 0; i < kThemePresets.length; i++)
                    _buildSwatch(context, settings, i, theme, scheme),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildSwatch(
    BuildContext context,
    SettingsState settings,
    int index,
    ThemeData theme,
    ColorScheme scheme,
  ) {
    final preset = kThemePresets[index];
    final selected = settings.themePresetIndex == index;
    final preview = _schemeFor(
      preset.color,
      settings.themeVariant,
      theme.brightness,
    );
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        settings.setThemePreset(index);
        Haptics.play(
            enabled: settings.hapticsEnabled, level: settings.hapticsLevel);
      },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 56,
            height: 56,
            padding: const EdgeInsets.all(7),
            decoration: BoxDecoration(
              color: scheme.onInverseSurface,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Stack(
              alignment: Alignment.center,
              children: [
                ClipOval(
                  child: Column(
                    children: [
                      Expanded(
                        child: ColoredBox(
                          color: preview.primary,
                          child: const SizedBox.expand(),
                        ),
                      ),
                      Expanded(
                        child: Row(
                          children: [
                            Expanded(
                              child: ColoredBox(
                                color: preview.tertiary,
                                child: const SizedBox.expand(),
                              ),
                            ),
                            Expanded(
                              child: ColoredBox(
                                color: preview.primaryContainer,
                                child: const SizedBox.expand(),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                if (selected)
                  Container(
                    width: 23,
                    height: 23,
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainer,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      Icons.check_rounded,
                      color: preview.primary,
                      size: 12,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          Text(
            preset.name,
            style: TextStyle(
              fontSize: 12,
              color: selected ? scheme.primary : scheme.onSurfaceVariant,
              fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
            ),
          ),
        ],
      ),
    );
  }

  String _modeLabel(ThemeMode mode) {
    switch (mode) {
      case ThemeMode.system:
        return '跟随系统';
      case ThemeMode.light:
        return '浅色';
      case ThemeMode.dark:
        return '深色';
    }
  }

  Future<void> _pickThemeMode(SettingsState settings) async {
    final picked = await showDialog<ThemeMode>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('主题模式'),
        children: [
          for (final mode in const [
            ThemeMode.system,
            ThemeMode.light,
            ThemeMode.dark,
          ])
            SimpleDialogOption(
              onPressed: () => Navigator.of(ctx).pop(mode),
              child: Row(
                children: [
                  Icon(
                    settings.themeMode == mode
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                    size: 20,
                  ),
                  const SizedBox(width: 12),
                  Text(_modeLabel(mode)),
                ],
              ),
            ),
        ],
      ),
    );
    if (picked != null) {
      await settings.setThemeMode(picked);
      if (mounted) {
        Haptics.play(
            enabled: settings.hapticsEnabled, level: settings.hapticsLevel);
      }
    }
  }
}
