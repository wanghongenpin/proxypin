import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proxypin/l10n/app_localizations.dart';
import 'package:proxypin/network/bin/configuration.dart';
import 'package:proxypin/network/bin/server.dart';
import 'package:proxypin/network/util/file_read.dart';
import 'package:proxypin/ui/mobile/setting/app_filter.dart';
import 'package:proxypin/utils/task.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const installedAppsChannel = MethodChannel('com.proxy/installedApps');

  // 不返回 icon：图标位走 getAppInfo 兜底并显示进度圈，测试聚焦开关状态，避免图片解码差异。
  final fakeApps = <Map<String, dynamic>>[
    {'name': 'ON App', 'packageName': 'com.example.on', 'versionName': '1.0'},
    {'name': 'OFF App', 'packageName': 'com.example.off', 'versionName': '1.0'},
  ];

  late Directory tempHome;

  setUpAll(() {
    // dispose 时页面可能 flushConfig；重定向到临时目录，绝不触碰真实 ~/.proxypin/config.cnf。
    tempHome = Directory.systemTemp.createTempSync('proxypin_app_filter_test_');
    FileRead.userHome = tempHome.path;

    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(installedAppsChannel, (MethodCall call) async {
      switch (call.method) {
        case 'getInstalledApps':
          return fakeApps;
        case 'getAppInfo':
          final packageName = call.arguments['packageName'] as String;
          return fakeApps.firstWhere(
            (app) => app['packageName'] == packageName,
            orElse: () => {'name': 'Unknown app', 'packageName': packageName},
          );
        default:
          return null;
      }
    });
  });

  tearDownAll(() async {
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(installedAppsChannel, null);
    FileRead.userHome = null;
    DelayedTask().cancelAll();
    // 等待 fire-and-forget 写盘结束后再删目录
    await Future<void>.delayed(const Duration(milliseconds: 200));
    if (tempHome.existsSync()) {
      tempHome.deleteSync(recursive: true);
    }
  });

  // l10n deferred 加载 + 进度圈/光标动画，不能用 pumpAndSettle；推进固定时长即可。
  Future<void> settleFrames(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 200));
  }

  // 卸载页面会安排 60s 的图标缓存延迟清理 Timer，测试结束前显式移除并取消，避免 pending timer 报错。
  Future<void> disposePage(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    DelayedTask().cancelAll();
  }

  Widget wrap(Widget child) {
    return MaterialApp(
      locale: const Locale('zh'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: child,
    );
  }

  Finder appTile(String appName) => find.widgetWithText(SwitchListTile, appName);

  Finder appSwitch(String appName) =>
      find.descendant(of: appTile(appName), matching: find.byType(Switch));

  testWidgets('whitelist page toggles each app into/out of appWhitelist', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final configuration = Configuration.fromJson(const {
      'appWhitelist': ['com.example.on'],
    });

    await tester.pumpWidget(wrap(AppWhitelist(proxyServer: ProxyServer(configuration))));
    await settleFrames(tester);

    expect(appTile('ON App'), findsOneWidget);
    expect(appTile('OFF App'), findsOneWidget);

    // 已在白名单的应用开关为开，其余为关
    expect(tester.widget<Switch>(appSwitch('ON App')).value, isTrue);
    expect(tester.widget<Switch>(appSwitch('OFF App')).value, isFalse);

    // 打开 OFF App -> 加入白名单
    await tester.tap(appSwitch('OFF App'));
    await tester.pump();
    expect(configuration.appWhitelist, containsAll(['com.example.on', 'com.example.off']));
    expect(tester.widget<Switch>(appSwitch('OFF App')).value, isTrue);

    // 关闭 ON App -> 移出白名单
    await tester.tap(appSwitch('ON App'));
    await tester.pump();
    expect(configuration.appWhitelist, ['com.example.off']);
    expect(tester.widget<Switch>(appSwitch('ON App')).value, isFalse);

    // 显式落盘校验持久化内容（真实文件 IO 必须在 runAsync 中）
    final configFile =
        File('${tempHome.path}${Platform.pathSeparator}.proxypin${Platform.pathSeparator}config.cnf');
    await tester.runAsync(() async {
      await configuration.flushConfig();
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(await configFile.exists(), isTrue);
      final contents = await configFile.readAsString();
      expect(contents, contains('com.example.off'));
      expect(contents, isNot(contains('com.example.on')));
    });

    expect(tester.takeException(), isNull);
    await disposePage(tester);
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('blacklist page toggles each app into appBlacklist', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final configuration = Configuration.fromJson(const {});
    expect(configuration.appBlacklist, isNull);

    await tester.pumpWidget(wrap(AppBlacklist(proxyServer: ProxyServer(configuration))));
    await settleFrames(tester);

    expect(appTile('OFF App'), findsOneWidget);
    expect(tester.widget<Switch>(appSwitch('OFF App')).value, isFalse);

    await tester.tap(appSwitch('OFF App'));
    await tester.pump();

    expect(configuration.appBlacklist, ['com.example.off']);
    expect(tester.widget<Switch>(appSwitch('OFF App')).value, isTrue);
    expect(tester.takeException(), isNull);
    await disposePage(tester);
  }, timeout: const Timeout(Duration(seconds: 60)));
}
