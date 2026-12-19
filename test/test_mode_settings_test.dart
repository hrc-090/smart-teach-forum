import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_teach_client/core/services/app_state.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test('功能测试开关默认全部关闭', () async {
    final settings = SettingsState();
    await settings.load();
    expect(settings.testHome, isFalse);
    expect(settings.testUserProfile, isFalse);
    expect(settings.testPostDetail, isFalse);
    expect(settings.testNotifications, isFalse);
    expect(settings.testTags, isFalse);
  });

  test('记录阅读楼层开关默认开启并持久化', () async {
    final settings = SettingsState();
    await settings.load();
    expect(settings.rememberReadFloor, isTrue);

    await settings.setRememberReadFloor(false);
    final restored = SettingsState();
    await restored.load();
    expect(restored.rememberReadFloor, isFalse);
  });

  test('功能测试开关写入后重新加载仍保持', () async {
    final settings = SettingsState();
    await settings.load();
    await settings.setTestHome(true);
    await settings.setTestUserProfile(true);
    await settings.setTestPostDetail(true);
    await settings.setTestNotifications(true);
    await settings.setTestTags(true);

    final restored = SettingsState();
    await restored.load();
    expect(restored.testHome, isTrue);
    expect(restored.testUserProfile, isTrue);
    expect(restored.testPostDetail, isTrue);
    expect(restored.testNotifications, isTrue);
    expect(restored.testTags, isTrue);

    await restored.setTestHome(false);
    final closed = SettingsState();
    await closed.load();
    expect(closed.testHome, isFalse);
    expect(closed.testUserProfile, isTrue);
  });
}
