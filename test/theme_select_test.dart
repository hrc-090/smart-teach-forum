import 'package:flex_seed_scheme/flex_seed_scheme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_teach_client/core/config.dart';
import 'package:smart_teach_client/core/services/app_state.dart';
import 'package:smart_teach_client/core/theme_presets.dart';
import 'package:smart_teach_client/features/profile/theme_select_page.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test('主题种子色与调色板风格会持久化', () async {
    final settings = SettingsState();
    await settings.load();
    expect(settings.themePresetIndex, 0);
    expect(settings.themeVariant, FlexSchemeVariant.material3Legacy);
    expect(settings.dynamicColor, isTrue);

    await settings.setThemePreset(2);
    await settings.setThemeVariant(FlexSchemeVariant.content);
    await settings.setDynamicColor(false);

    final restored = SettingsState();
    await restored.load();
    expect(restored.themePresetIndex, 2);
    expect(restored.themeVariant, FlexSchemeVariant.content);
    expect(restored.dynamicColor, isFalse);
  });

  test('旧版配色预设下标会迁移到新的种子色', () async {
    SharedPreferences.setMockInitialValues({'theme_preset': 1});
    final settings = SettingsState();
    await settings.load();
    expect(settings.themePresetIndex, kLegacyThemePresetToSeed[1]);
    expect(settings.themePreset.name, '蓝色');
  });

  testWidgets('主题选择页可切换色块、调色板风格与动态取色', (tester) async {
    SharedPreferences.setMockInitialValues({AppConfig.kDynamicColor: false});
    final settings = SettingsState();
    await settings.load();
    await tester.pumpWidget(
      ChangeNotifierProvider<SettingsState>.value(
        value: settings,
        child: const MaterialApp(home: ThemeSelectPage()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('选择应用主题'), findsOneWidget);
    expect(find.text('主题模式'), findsOneWidget);
    expect(find.text('当前模式：跟随系统'), findsOneWidget);
    expect(find.text('调色板风格'), findsOneWidget);
    expect(find.text('动态取色'), findsOneWidget);
    expect(find.text('红色'), findsOneWidget);

    await tester.tap(find.text('红色'));
    await tester.pumpAndSettle();
    expect(settings.themePresetIndex, 2);

    await tester.tap(find.text('调色板风格'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Content'));
    await tester.tap(find.text('Content'));
    await tester.pumpAndSettle();
    expect(settings.themeVariant, FlexSchemeVariant.content);

    await tester.tap(find.text('动态取色'));
    await tester.pumpAndSettle();
    expect(settings.dynamicColor, isTrue);
    expect(find.text('红色'), findsNothing);

    await tester.tap(find.text('动态取色'));
    await tester.pumpAndSettle();
    expect(settings.dynamicColor, isFalse);
    expect(find.text('红色'), findsOneWidget);
  });
}
