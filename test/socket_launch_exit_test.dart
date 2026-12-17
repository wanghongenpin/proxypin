import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proxypin/l10n/app_localizations.dart';
import 'package:proxypin/network/bin/configuration.dart';
import 'package:proxypin/network/bin/server.dart';
import 'package:proxypin/network/channel/network.dart';
import 'package:proxypin/ui/launch/launch.dart';
import 'package:window_manager/window_manager.dart';

class _ExitTestBinding extends AutomatedTestWidgetsFlutterBinding {
  final exits = <(AppExitType, int)>[];

  @override
  Future<AppExitResponse> exitApplication(AppExitType exitType, [int exitCode = 0]) async {
    exits.add((exitType, exitCode));
    return AppExitResponse.exit;
  }
}

class _ExitTestServer extends ProxyServer {
  _ExitTestServer() : super(Configuration.fromJson({'enableSystemProxy': false}));

  int attempts = 0;
  Future<Server?> Function() restore = () async => null;

  @override
  String get systemProxyBackupPath => '/isolated/profile/.proxypin/system_proxy_backup.json';

  @override
  Future<Server?> stop() {
    attempts++;
    return restore();
  }
}

Future<String> _requestAppExit(WidgetTester tester) async {
  const codec = JSONMethodCodec();
  final result = await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    SystemChannels.platform.name,
    codec.encodeMethodCall(const MethodCall('System.requestAppExit')),
    (_) {},
  );
  return (codec.decodeEnvelope(result!) as Map)['response'] as String;
}

Future<List<String>> _mountLaunch(WidgetTester tester, ProxyServer server) async {
  const windowChannel = MethodChannel('window_manager');
  const trayChannel = MethodChannel('tray_manager');
  const proxyChannel = MethodChannel('com.proxypin/windows_proxy');
  final messenger = tester.binding.defaultBinaryMessenger;
  final proxyCalls = <String>[];
  messenger.setMockMethodCallHandler(windowChannel, (_) async => true);
  messenger.setMockMethodCallHandler(trayChannel, (_) async => true);
  messenger.setMockMethodCallHandler(proxyChannel, (call) async {
    proxyCalls.add(call.method);
    return null;
  });
  addTearDown(() {
    messenger.setMockMethodCallHandler(windowChannel, null);
    messenger.setMockMethodCallHandler(trayChannel, null);
    messenger.setMockMethodCallHandler(proxyChannel, null);
  });

  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: SocketLaunch(proxyServer: server, startup: false)),
    ),
  );
  await tester.pumpAndSettle();
  return proxyCalls;
}

void main() {
  final binding = _ExitTestBinding();

  testWidgets('window close requests native exit only after cleaning up', (tester) async {
    final cleanup = Completer<Server?>();
    final server = _ExitTestServer()..restore = () => cleanup.future;
    await _mountLaunch(tester, server);
    final localizations = AppLocalizations.of(tester.element(find.byType(SocketLaunch)))!;
    addTearDown(binding.exits.clear);

    final state = tester.state(find.byType(SocketLaunch)) as WindowListener;
    state.onWindowClose();
    await tester.pumpAndSettle();
    await tester.tap(find.text(localizations.trayCloseExitAnyway));
    await tester.pumpAndSettle();
    expect(server.attempts, 1);
    expect(binding.exits, isEmpty);

    cleanup.complete(null);
    await tester.pumpAndSettle();
    expect(binding.exits.single, (AppExitType.required, 0));
  }, skip: !Platform.isLinux && !Platform.isMacOS);

  testWidgets('platform exit waits for cleanup and shares it across requests', (tester) async {
    final cleanup = Completer<Server?>();
    final server = _ExitTestServer()..restore = () => cleanup.future;
    await _mountLaunch(tester, server);

    String? decision;
    final first = _requestAppExit(tester).then((value) => decision = value);
    final second = _requestAppExit(tester);
    await tester.pumpAndSettle();
    expect(server.attempts, 1);
    expect(decision, isNull);

    cleanup.complete(null);
    await tester.pumpAndSettle();
    expect(await first, 'exit');
    expect(await second, 'exit');
  });

  for (final retrySucceeds in [true, false]) {
    testWidgets('platform exit after restore failure, retry succeeds=$retrySucceeds', (tester) async {
      final server = _ExitTestServer()..restore = () async => throw StateError('settings locked');
      final proxyCalls = await _mountLaunch(tester, server);
      final localizations = AppLocalizations.of(tester.element(find.byType(SocketLaunch)))!;

      final first = _requestAppExit(tester);
      await tester.pumpAndSettle();
      expect(find.textContaining(server.systemProxyBackupPath), findsOneWidget);
      await tester.tap(find.text(localizations.cancel));
      await tester.pumpAndSettle();
      expect(await first, 'cancel');
      expect(server.attempts, 1);

      if (retrySucceeds) server.restore = () async => null;
      final second = _requestAppExit(tester);
      await tester.pumpAndSettle();
      if (!retrySucceeds) {
        expect(find.textContaining(server.systemProxyBackupPath), findsOneWidget);
        await tester.tap(find.text(localizations.trayCloseExitAnyway));
        await tester.pumpAndSettle();
        // 恢复失败仍确认退出时，Windows 必须由原生侧兜底清掉系统代理；其它平台无此通道。
        expect(proxyCalls, Platform.isWindows ? ['clearProxy'] : isEmpty);
      } else {
        expect(proxyCalls, isEmpty);
      }
      expect(await second, 'exit');
      expect(server.attempts, 2);
    });
  }
}
