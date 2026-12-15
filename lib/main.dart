import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import 'app.dart';
import 'core/logger.dart';
import 'core/services/app_state.dart';
import 'core/services/image_cache.dart';
import 'core/config.dart';

Future<void> main() async {
  // Dart 2.17 没有 PlatformDispatcher.onError，用 zone 兜住异步错误。
  runZonedGuarded(_bootstrap, (error, stack) {
    // 日志此时可能尚未初始化，best-effort 记录即可。
    AppLogger.instance.e('async', error.toString(), error: error, stack: stack);
  });
}

Future<void> _bootstrap() async {
  WidgetsFlutterBinding.ensureInitialized();

  // 先启日志，后面所有初始化异常都能被记下来。
  await AppLogger.instance.init();
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    AppLogger.instance.e(
      'flutter',
      details.exceptionAsString(),
      error: details.exception,
      stack: details.stack,
    );
  };
  AppLogger.instance.i(
    'app',
    '启动',
    detail: 'Flutter ${WidgetsBinding.instance.runtimeType} '
        'version=${AppConfig.appVersion}',
  );

  // 解码图片的内存缓存从默认 100 MB 收到 64 MB，避免浏览长帖时吃太多内存。
  AppImageCache.configureMemory();

  // 沉浸式：状态栏与系统导航栏透明，内容延伸（edge-to-edge）。
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);

  final auth = AuthState();
  final settings = SettingsState();
  await Future.wait([auth.load(), settings.load()]);

  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: auth),
        ChangeNotifierProvider.value(value: settings),
      ],
      child: const SmartTeachApp(),
    ),
  );

  // 不阻塞首屏：后台检查旧缓存是否超过 80 MB，超了就清掉。
  AppImageCache.trimIfNeeded();
}
