import 'dart:async';
import 'dart:io';

import 'package:proxypin/network/util/logger.dart';
import 'package:proxypin/utils/window_gateway.dart';
import 'package:tray_manager/tray_manager.dart';

class DesktopTrayManager with TrayListener {
  static final DesktopTrayManager instance = DesktopTrayManager._();

  DesktopTrayManager._();

  Future<void>? _initializing;
  Future<void> Function()? _quitHandler;

  void setQuitHandler(Future<void> Function()? handler) {
    _quitHandler = handler;
  }

  String _text(String zh, String en) => Platform.localeName.startsWith('zh') ? zh : en;

  Future<void> ensureInitialized() => _initializing ??= _initialize();

  Future<void> _initialize() async {
    try {
      trayManager.addListener(this);
      await trayManager.setIcon(Platform.isLinux ? 'assets/icon.png' : 'assets/icon.ico');
      await trayManager.setToolTip('ProxyPin');
      await trayManager.setContextMenu(
        Menu(
          items: [
            MenuItem(
              key: 'show_window',
              label: _text('显示窗口', 'Show window'),
            ),
            MenuItem.separator(),
            MenuItem(
              key: 'quit_app',
              label: _text('退出', 'Quit'),
            ),
          ],
        ),
      );
    } catch (error) {
      // 初始化中途失败：移除监听并销毁原生图标，允许下次重新初始化
      await exitApp();
      rethrow;
    }
  }

  Future<void> showToTray() async {
    if (Platform.isLinux && !await _hasStatusNotifierHost()) {
      throw StateError('No StatusNotifier host is available');
    }
    await ensureInitialized();
    await windowGateway.hide();
  }

  Future<bool> _hasStatusNotifierHost() async {
    for (final watcher in const ['org.kde.StatusNotifierWatcher', 'com.canonical.StatusNotifierWatcher']) {
      try {
        final result = await Process.run('gdbus', [
          'call',
          '--session',
          '--timeout',
          '1',
          '--dest',
          watcher,
          '--object-path',
          '/StatusNotifierWatcher',
          '--method',
          'org.freedesktop.DBus.Properties.Get',
          watcher,
          'IsStatusNotifierHostRegistered',
        ]);
        if (result.exitCode == 0 && result.stdout.toString().trim() == '(<true>,)') return true;
      } on ProcessException catch (error) {
        logger.w('Cannot check the Linux tray host: $error');
        break;
      }
    }
    return false;
  }

  Future<void> restoreWindow() async {
    await windowGateway.show();
    await windowGateway.focus();
  }

  Future<void> exitApp() async {
    try {
      trayManager.removeListener(this);
      await trayManager.destroy();
    } catch (_) {
      // ignore tray cleanup errors during app shutdown
    } finally {
      _initializing = null;
    }
  }

  @override
  void onTrayIconMouseDown() {
    unawaited(restoreWindow());
  }

  @override
  void onTrayIconRightMouseDown() {
    unawaited(trayManager.popUpContextMenu());
  }

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    switch (menuItem.key) {
      case 'show_window':
        unawaited(restoreWindow());
        break;
      case 'quit_app':
        unawaited(_quitHandler?.call() ?? exitApp());
        break;
    }
  }
}
