import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'webview_tuning.dart';
import '../logger.dart';

/// WebView 的深浅色适配。
///
/// WebView 的原生底色默认是白的：页面还没绘制出来（或者首屏本来就是白底站点）
/// 时，深色模式下会先闪一块刺眼的白。这里分两步处理：
/// 1. 创建 WebView 时通过原生通道把**控件自身**的底色改成深色，消掉白闪；
/// 2. 页面加载完成后注入一小段 CSS，把**网页自己**的底色也压成深色
///    （只对确认过结构的站点开启，避免把任意网页改成黑底黑字）。
class WebViewTheme {
  WebViewTheme._();

  /// 深色模式下的页面底色，与 App 深色 surface 接近，切换时不突兀。
  static const Color darkBackground = Color(0xFF16181B);
  static const String darkHex = '#16181B';

  static bool isDark(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark;

  /// 网易云外链播放器：页面把白底、深色文字全写死在 CSS 里，只能逐条覆盖。
  /// 图标是雪碧图，反色后再把色相转回来，红色 logo 才不会被染成青色。
  static const String neteasePlayerCss = '''
html,body{background:#16181B !important;}
.player{background:#1e1f23 !important;box-shadow:0 0 10px rgba(0,0,0,.55) !important;}
h2 .title{color:#e8e8e8 !important;}
h2 .title .sub{color:#9aa0a6 !important;}
.oprBox .time{color:#9aa0a6 !important;}
.bar{background:#3a3c42 !important;}
.play,.pause,.prev,.next,.logo,.bar .thumb,.open{filter:invert(1) hue-rotate(180deg);}
''';

  /// 创建 WebView 时调用：把原生底色设成当前主题的底色。
  ///
  /// 和 mixedContent 共用一次原生调用，省得遍历两遍视图树。
  static Future<void> applyBackground(BuildContext context) {
    final dark = isDark(context);
    return WebViewTuning.allowMixedContent(
      backgroundColor: dark ? darkBackground : Colors.white,
    );
  }

  /// 页面加载完成后调用：深色模式下给网页补一层深色底。
  ///
  /// [extraCss] 只传经过实测的站点样式（网易云播放器），别拿它硬改任意网页。
  static Future<void> paintDarkPage(
    WebViewController? controller, {
    required bool dark,
    String extraCss = '',
  }) async {
    if (!dark || controller == null) return;
    final style = 'html,body{background:$darkHex !important;}\n'
        '$extraCss';
    final js = '''
(function(){
  try{
    var id='st-webview-theme';
    var el=document.getElementById(id);
    if(!el){
      el=document.createElement('style');
      el.id=id;
      (document.head||document.documentElement).appendChild(el);
    }
    el.textContent=${jsonEncode(style)};
  }catch(e){}
})();
''';
    try {
      await controller.runJavaScript(js);
    } catch (e, s) {
      AppLogger.instance.swallow('webview_theme', 'unknown', e, s);
      // 页面已跳走 / WebView 已销毁，忽略。
    }
  }
}
