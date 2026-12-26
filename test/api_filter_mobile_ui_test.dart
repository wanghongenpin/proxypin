import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proxypin/l10n/app_localizations.dart';
import 'package:proxypin/network/bin/configuration.dart';
import 'package:proxypin/network/components/api_filter.dart';
import 'package:proxypin/network/util/file_read.dart';
import 'package:proxypin/network/util/url_pattern.dart';
import 'package:proxypin/ui/mobile/setting/filter.dart';

void main() {
  late Directory tempHome;

  setUpAll(() {
    // dispose 时 MobileFilterWidget 可能 flushConfig；重定向到临时目录，
    // 绝不触碰真实的 ~/.proxypin/config.cnf。
    tempHome = Directory.systemTemp.createTempSync('proxypin_api_filter_test_');
    FileRead.userHome = tempHome.path;
  });

  tearDownAll(() async {
    FileRead.userHome = null;
    // setUpAll/tearDownAll 运行在真实 async 区，等待 fire-and-forget 写盘结束后再删目录
    await Future<void>.delayed(const Duration(milliseconds: 200));
    if (tempHome.existsSync()) {
      tempHome.deleteSync(recursive: true);
    }
  });

  setUp(() {
    ApiFilter.whitelist
      ..enabled = false
      ..list.clear();
    ApiFilter.blacklist
      ..enabled = false
      ..list.clear();
  });

  // 对话框中的 TextField 获焦后光标持续闪烁，pumpAndSettle 会一直等不到静止帧；
  // 这里只推进固定时长，足够路由/开关/列表动画完成。
  Future<void> settleFrames(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  Widget buildPage({required bool whitelist, required Configuration configuration}) {
    return MaterialApp(
      locale: const Locale('zh'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Builder(
        builder: (context) {
          final l10n = AppLocalizations.of(context)!;
          return MobileFilterWidget(
            configuration: configuration,
            hostList: whitelist ? ApiFilter.whitelist : ApiFilter.blacklist,
            appBarTitle: l10n.apiFilter,
            title: whitelist ? l10n.apiWhitelist : l10n.apiBlacklist,
            subtitle: whitelist ? l10n.apiWhitelistDescribe : l10n.apiBlacklistDescribe,
            entryLabel: l10n.urlOrPath,
            entryHint: 'https://api.example.com/v1/*',
            listHeader: 'URL',
            exportFileName: 'api-filters.config',
            displayBuilder: UrlPattern.toWildcard,
            compiler: (value) => UrlPattern.toRegExp(value),
          );
        },
      ),
    );
  }

  testWidgets('API blacklist page renders customized labels and adds/toggles a rule', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final configuration = Configuration.fromJson(const {});

    await tester.pumpWidget(buildPage(whitelist: false, configuration: configuration));
    await settleFrames(tester);

    final l10n = AppLocalizations.of(tester.element(find.byType(MobileFilterWidget)))!;

    expect(find.text(l10n.apiFilter), findsOneWidget);
    expect(find.text(l10n.apiBlacklist), findsOneWidget);
    expect(find.text(l10n.apiBlacklistDescribe), findsOneWidget);
    expect(find.text('URL'), findsOneWidget);
    expect(find.byType(Switch), findsOneWidget);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);

    // 新增规则弹窗使用 URL/路径定制文案
    await tester.tap(find.text(l10n.add));
    await settleFrames(tester);
    expect(find.text(l10n.urlOrPath), findsOneWidget);
    expect(find.text('https://api.example.com/v1/*'), findsOneWidget);

    await tester.enterText(find.byType(TextFormField), '/v1/orders/*');
    await tester.pump();
    await tester.tap(find.text(l10n.save));
    await settleFrames(tester);

    expect(ApiFilter.blacklist.list, hasLength(1));
    expect(ApiFilter.blacklist.list.single.pattern, UrlPattern.toRegExpString('/v1/orders/*'));
    // 列表把正则 source 还原为用户书写的通配形式
    expect(find.text('/v1/orders/*'), findsOneWidget);

    // 启用开关写入静态名单状态
    await tester.tap(find.byType(Switch));
    await settleFrames(tester);
    expect(ApiFilter.blacklist.enabled, isTrue);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);

    // 真实文件 IO 必须放在 runAsync 中：testWidgets 主体运行在 fake-async 区，
    // 直接 await File.exists/readAsString 不会完成。
    final configFile = File('${tempHome.path}${Platform.pathSeparator}.proxypin${Platform.pathSeparator}config.cnf');
    await tester.runAsync(() async {
      await configuration.flushConfig();
      // flushConfig 内部的 writeAsString 未 await，给真实 IO 一点落盘时间
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(await configFile.exists(), isTrue);
      final contents = await configFile.readAsString();
      expect(contents, contains('apiBlacklist'));
      expect(contents, contains(UrlPattern.toRegExpString('/v1/orders/*')));
    });

    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('API whitelist page shows whitelist title and description', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final configuration = Configuration.fromJson(const {});

    await tester.pumpWidget(buildPage(whitelist: true, configuration: configuration));
    await settleFrames(tester);

    final l10n = AppLocalizations.of(tester.element(find.byType(MobileFilterWidget)))!;

    expect(find.text(l10n.apiFilter), findsOneWidget);
    expect(find.text(l10n.apiWhitelist), findsOneWidget);
    expect(find.text(l10n.apiWhitelistDescribe), findsOneWidget);
    expect(find.text('URL'), findsOneWidget);
    expect(find.byType(Switch), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(seconds: 60)));
}
