import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:provider/provider.dart';

import 'core/services/app_state.dart';
import 'core/theme_presets.dart';
import 'features/shell/main_shell.dart';

class SmartTeachApp extends StatelessWidget {
  const SmartTeachApp({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsState>();

    return DynamicColorBuilder(
      builder: (lightDynamic, darkDynamic) {
        return MaterialApp(
          title: '智教联盟论坛',
          debugShowCheckedModeBanner: false,
          locale: const Locale('zh', 'CN'),
          supportedLocales: const [Locale('zh', 'CN'), Locale('en', 'US')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          themeMode: settings.themeMode,
          theme: _buildTheme(Brightness.light, settings, lightDynamic),
          darkTheme: _buildTheme(Brightness.dark, settings, darkDynamic),
          home: const MainShell(),
        );
      },
    );
  }

  ThemeData _buildTheme(
    Brightness brightness,
    SettingsState settings,
    ColorScheme? dynamicScheme,
  ) {
    final isDark = brightness == Brightness.dark;
    final preset = settings.themePreset;

    final ColorScheme scheme;
    if (settings.dynamicColor && dynamicScheme != null) {
      scheme = dynamicScheme;
    } else {
      scheme = ColorScheme.fromSeed(
        seedColor: preset.primary,
        brightness: brightness,
      ).copyWith(
        primary: preset.primary,
        onPrimary: _onColor(preset.primary),
        secondary: preset.secondary,
        onSecondary: _onColor(preset.secondary),
        tertiary: preset.tertiary,
        onTertiary: _onColor(preset.tertiary),
      );
    }

    // 明度分级沿用原版：中性灰背景 + 略亮的卡片 + 更亮一层。
    // 之前改成带绿味的 #141614 / #F6F8F6，换主题时和主色不协调，
    // 整屏偏绿。回到原版的中性色，主题色只由 ColorScheme 提供。
    final surface = isDark ? const Color(0xFF121212) : const Color(0xFFF7F8FA);
    final cardColor = isDark ? const Color(0xFF1E1E1E) : Colors.white;
    final elevated = isDark ? const Color(0xFF262626) : Colors.white;
    final borderColor = isDark ? Colors.white12 : Colors.black12;

    final baseText = Typography.material2021(platform: TargetPlatform.android)
        .black
        .apply(bodyColor: scheme.onSurface, displayColor: scheme.onSurface);

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: surface,
      pageTransitionsTheme: _transitions(
        settings.pageTransition,
        settings.predictiveBack,
      ),
      tabBarTheme: TabBarThemeData(
        // 选中标签与指示条都用主题色，换预设/取色时一起变。
        labelColor: scheme.primary,
        unselectedLabelColor: scheme.onSurfaceVariant,
        // TabBarTheme 在 3.0.5 没有 indicatorColor 字段，只能给 Decoration。
        // 默认 borderSide 就是 width 2 / insets zero，与原版下划线一致。
        indicator: UnderlineTabIndicator(
          borderSide: BorderSide(color: scheme.primary, width: 2),
        ),
        labelStyle: const TextStyle(fontWeight: FontWeight.w600),
      ),
      appBarTheme: AppBarTheme(
        // 顶栏回原版：深色 1E1E1E（和卡片同一层明度）、浅色纯白。
        backgroundColor: isDark ? const Color(0xFF1E1E1E) : Colors.white,
        foregroundColor: scheme.onSurface,
        elevation: 0,
        centerTitle: false,
        scrolledUnderElevation: 0,
        titleTextStyle: (baseText.titleMedium ?? const TextStyle()).copyWith(
          fontWeight: FontWeight.w700,
          fontSize: 17,
          color: scheme.onSurface,
        ),
        systemOverlayStyle: isDark
            ? SystemUiOverlayStyle.light.copyWith(
                statusBarColor: Colors.transparent,
                statusBarIconBrightness: Brightness.light,
                systemNavigationBarColor: Colors.transparent,
                systemNavigationBarIconBrightness: Brightness.light,
              )
            : SystemUiOverlayStyle.dark.copyWith(
                statusBarColor: Colors.transparent,
                statusBarIconBrightness: Brightness.dark,
                systemNavigationBarColor: Colors.transparent,
                systemNavigationBarIconBrightness: Brightness.dark,
              ),
      ),
      cardTheme: CardThemeData(
        color: cardColor,
        elevation: 0,
        // 原版外观：圆角 12、无描边。描边会把卡片画成一圈线框，
        // 浅色下比背景还重，整页看着像表格。间距统一交给列表的 padding。
        margin: const EdgeInsets.symmetric(vertical: 6),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
        ),
      ),
      dividerTheme: DividerThemeData(
        color: borderColor,
        thickness: 0.6,
      ),
      snackBarTheme: const SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        // 底部提示条的左右边距：默认是 15，这里统一收成 10，跟个人主页
        // 标签栏的左右留白对齐。insetPadding 只在 floating 模式下生效。
        insetPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      ),
      bottomNavigationBarTheme: BottomNavigationBarThemeData(
        backgroundColor: elevated,
        selectedItemColor: scheme.primary,
        unselectedItemColor: scheme.onSurfaceVariant,
      ),
      // 字体恢复原版：直接用 Material 默认字族与字号，不再叠加衬线/字距。
      textTheme: baseText,
    );
  }

  /// 根据颜色亮度返回对比度足够的文字色（深色配白字，浅色配黑字）。
  Color _onColor(Color color) {
    return ThemeData.estimateBrightnessForColor(color) == Brightness.dark
        ? Colors.white
        : Colors.black;
  }

  PageTransitionsTheme _transitions(
    PageTransitionType type,
    bool predictiveBack,
  ) {
    PageTransitionsBuilder builder;
    switch (type) {
      case PageTransitionType.fadeUpwards:
        builder = const FadeUpwardsPageTransitionsBuilder();
        break;
      case PageTransitionType.openUpwards:
        builder = const OpenUpwardsPageTransitionsBuilder();
        break;
      case PageTransitionType.zoom:
        builder = const ZoomPageTransitionsBuilder();
        break;
      case PageTransitionType.slide:
        // Flutter 3.47 移除了 material 里的 CupertinoPageTransitionsBuilder
        // （iOS 转场改由 CupertinoPageRoute 自己处理）。这里用 Zoom 曲线
        // 近似原来的横向推入观感，避免整条分支无法编译。
        builder = const ZoomPageTransitionsBuilder();
        break;
      case PageTransitionType.fade:
        builder = const _FadePageTransitionsBuilder();
        break;
    }

    // 预测性返回：Android 14+ 从屏幕边缘侧滑时，当前页跟随手指缩放并露出
    // 下层，松手才真正返回。这个预览必须由 Flutter 自己绘制，清单里的
    // enableOnBackInvokedCallback 只负责把返回事件交给系统，不够。
    //
    // 只挂 Android：其它平台没有这套手势，挂上去只会覆盖各自的原生转场。
    // 旧系统上 Flutter 会自行退回普通返回手势，不需要额外做版本判断。
    //
    // 注意：这个 builder 会接管「所有」页面切换动画，用户在设置里选的
    // 淡入/缩放/上滑会失效。所以它是可关的——低端机上预览本身也要绘制
    // 缩放帧，关掉后就是纯普通返回。开关在 设置 → 外观。
    if (predictiveBack) {
      return PageTransitionsTheme(builders: {
        for (final platform in TargetPlatform.values)
          platform: platform == TargetPlatform.android
              ? const _SmoothPredictiveBackBuilder()
              : builder,
      });
    }

    return PageTransitionsTheme(builders: {
      for (final platform in TargetPlatform.values) platform: builder,
    });
  }
}

/// 纯淡入淡出过渡。
class _FadePageTransitionsBuilder extends PageTransitionsBuilder {
  const _FadePageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    return FadeTransition(opacity: animation, child: child);
  }
}

/// 预测性返回期间持续预约帧的包装。
///
/// 官方 [PredictiveBackPageTransitionsBuilder] 的转场本身没问题，卡顿出在
/// 帧调度上：手指拖动时路由控制器不运行动画，静止的页面要等平台通道把
/// 新的手势进度推上来才请求绘制，于是被调度成隔帧出图——进度回调接近
/// 120 Hz，实际只画 60 FPS，观感就是拖不动、发滞。
///
/// 这里在拖动期间用 [Ticker] 持续预约下一帧，让绘制节奏跟上手势；提交、
/// 取消或页面销毁时立刻停掉，不留空转。
class _SmoothPredictiveBackBuilder extends PageTransitionsBuilder {
  const _SmoothPredictiveBackBuilder();

  @override
  Duration get transitionDuration =>
      const PredictiveBackPageTransitionsBuilder().transitionDuration;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    return _PredictiveBackFramePump(
      route: route,
      child: const PredictiveBackPageTransitionsBuilder().buildTransitions(
        route,
        context,
        animation,
        secondaryAnimation,
        child,
      ),
    );
  }
}

class _PredictiveBackFramePump extends StatefulWidget {
  const _PredictiveBackFramePump({required this.route, required this.child});

  final PageRoute<dynamic> route;
  final Widget child;

  @override
  State<_PredictiveBackFramePump> createState() =>
      _PredictiveBackFramePumpState();
}

class _PredictiveBackFramePumpState extends State<_PredictiveBackFramePump>
    with TickerProviderStateMixin {
  Ticker? _ticker;

  @override
  void didUpdateWidget(_PredictiveBackFramePump oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  @override
  void initState() {
    super.initState();
    _sync();
  }

  /// 手势进行中就开续约，结束就收。
  void _sync() {
    final active = widget.route.popGestureInProgress;
    if (active && _ticker == null) {
      final ticker = createTicker((_) {});
      _ticker = ticker;
      ticker.start();
    } else if (!active && _ticker != null) {
      _ticker!.dispose();
      _ticker = null;
    }
  }

  @override
  void dispose() {
    _ticker?.dispose();
    _ticker = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 转场每帧都会重建这一层，借这个时机同步续约状态。
    _sync();
    return widget.child;
  }
}
