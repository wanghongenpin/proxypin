/*
 * Copyright 2023 Hongen Wang
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *      https://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */
import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_toastr/flutter_toastr.dart';
import 'package:proxypin/l10n/app_localizations.dart';
import 'package:proxypin/native/vpn.dart';
import 'package:proxypin/network/bin/server.dart';
import 'package:proxypin/network/util/logger.dart';
import 'package:proxypin/ui/component/svg_icon.dart';
import 'package:proxypin/ui/component/utils.dart';
import 'package:proxypin/ui/desktop/ssl/pc_cert.dart';
import 'package:proxypin/ui/configuration.dart';
import 'package:proxypin/utils/lang.dart';
import 'package:proxypin/utils/desktop_tray.dart';
import 'package:proxypin/utils/platform.dart';
import 'package:window_manager/window_manager.dart';

import '../mobile/setting/ssl.dart';

///启动按钮
///@author wanghongen
///2023/10/8
class SocketLaunch extends StatefulWidget {
  static ValueNotifier<ValueWrap<bool>> startStatus = ValueNotifier(ValueWrap());

  final ProxyServer proxyServer;
  final int size;
  final bool startup; //默认是否启动
  final Function? onStart;
  final Function? onStop;

  final bool serverLaunch; //是否启动代理服务器

  const SocketLaunch({
    super.key,
    required this.proxyServer,
    this.size = 25,
    this.onStart,
    this.onStop,
    this.startup = true,
    this.serverLaunch = true,
  });

  @override
  State<StatefulWidget> createState() => _SocketLaunchState();
}

class _SocketLaunchState extends State<SocketLaunch> with WindowListener, WidgetsBindingObserver {
  AppLocalizations get localizations => AppLocalizations.of(context)!;
  bool started = false;

  Future<AppExitResponse>? _exitRequest;
  bool _handlingWindowClose = false;

  @override
  void initState() {
    super.initState();
    if (Platforms.isDesktop()) {
      windowManager.addListener(this);
      windowManager.setPreventClose(true);
      DesktopTrayManager.instance.setQuitHandler(appExit);

      /// 桌面端启动时就注册托盘图标：上游只在“关闭时最小化到托盘”那一刻才初始化，
      /// 正常启动后右上角没有任何图标，用户找不到入口（也看不到“退出”菜单）。
      unawaited(
        DesktopTrayManager.instance.ensureInitialized().catchError((Object error, StackTrace stack) {
          logger.w('cannot initialize tray', error: error, stackTrace: stack);
        }),
      );
    }

    WidgetsBinding.instance.addObserver(this);

    //启动代理服务器
    if (widget.startup) {
      start();
    }

    SocketLaunch.startStatus.addListener(_onStartStatusChanged);
  }

  void _onStartStatusChanged() {
    final value = SocketLaunch.startStatus.value.get();
    if (value != null && started != value) setState(() => started = value);
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    WidgetsBinding.instance.removeObserver(this);
    SocketLaunch.startStatus.removeListener(_onStartStatusChanged);
    if (Platforms.isDesktop()) {
      DesktopTrayManager.instance.setQuitHandler(null);
    }
    super.dispose();
  }

  @override
  void onWindowClose() async {
    if (_handlingWindowClose || _exitRequest != null) return;
    _handlingWindowClose = true;
    try {
      await _handleWindowClose();
    } finally {
      _handlingWindowClose = false;
    }
  }

  Future<void> _handleWindowClose() async {
    final appConfiguration = AppConfiguration.current;
    final desktop = Platforms.isDesktop();
    final minimizeToTray = appConfiguration?.minimizeToTray;

    // 只有“桌面端 + 用户确实选了最小化到托盘”才隐藏窗口。
    if (desktop && (minimizeToTray == null || minimizeToTray)) {
      var minimize = minimizeToTray;
      if (minimize == null) {
        minimize = await _showTrayClosePrompt();
        if (!mounted) {
          return;
        }

        appConfiguration?.minimizeToTray = minimize;
        await appConfiguration?.flushConfig();
      }

      if (_exitRequest != null) return;
      if (minimize) {
        try {
          await DesktopTrayManager.instance.showToTray();
          return;
        } catch (e) {
          logger.e('show to tray failed, fallback to exit', error: e);
        }
      }
    }

    await appExit();
  }

  Future<bool> _showTrayClosePrompt() async {
    return await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (ctx) {
            return AlertDialog(
              title: Text(localizations.minimizeToTrayTitle),
              content: SizedBox(width: 320, child: Text(maxLines: 3, localizations.trayClosePromptContent)),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop(false),
                  child: Text(localizations.trayCloseExitAnyway),
                ),
                FilledButton(
                  onPressed: () => Navigator.of(ctx).pop(true),
                  child: Text(localizations.trayCloseMinimizeToTray),
                ),
              ],
            );
          },
        ) ??
        false;
  }

  Future<void> appExit() async {
    if (await didRequestAppExit() != AppExitResponse.exit) return;
    if (Platform.isLinux || Platform.isMacOS) {
      await ServicesBinding.instance.exitApplication(AppExitType.required);
      return;
    }
    if (Platform.isWindows) {
      await windowManager.setPreventClose(false);
      await windowManager.destroy();
    }
    if (Platforms.isMobile()) {
      try {
        await SystemNavigator.pop(animated: true).timeout(const Duration(milliseconds: 150));
      } catch (_) {
        //
      }
    }

    exit(0);
  }

  @override
  Future<AppExitResponse> didRequestAppExit() => _exitRequest ??= _prepareExit().then((response) {
    if (response == AppExitResponse.cancel) _exitRequest = null;
    return response;
  });

  Future<AppExitResponse> _prepareExit() async {
    try {
      await widget.proxyServer.stop();
    } catch (error, stack) {
      final backup = widget.proxyServer.systemProxyBackupPath;
      logger.e(
        'proxy cleanup failed during exit${backup == null ? '' : '; backup at $backup'}',
        error: error,
        stackTrace: stack,
      );
      if (!await _confirmExitWithProxySettings(backup)) return AppExitResponse.cancel;

      // 用户仍要退出：给原生侧最后一次清理机会，避免系统代理残留在已死的回环端口上。
      if (Platform.isWindows) {
        try {
          await widget.proxyServer.clearSystemProxyNative();
        } catch (nativeError, nativeStack) {
          logger.w('native proxy cleanup failed during forced exit', error: nativeError, stackTrace: nativeStack);
        }
      }
    }

    started = false;
    if (Platforms.isDesktop()) await DesktopTrayManager.instance.exitApp();
    return AppExitResponse.exit;
  }

  Future<bool> _confirmExitWithProxySettings(String? backup) async {
    if (Platforms.isDesktop()) {
      try {
        await DesktopTrayManager.instance.restoreWindow();
      } catch (error) {
        logger.w('cannot show the window for exit confirmation', error: error);
      }
    }
    if (!mounted) return false;

    final chinese = localizations.localeName.startsWith('zh');
    final message = chinese
        ? '系统代理未能恢复。取消后可以重试，直接退出可能影响网络连接。'
        : 'The system proxy could not be restored. Cancel to retry, or exit anyway. Your connection may be affected.';
    return await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text(localizations.fail),
            content: SelectableText(backup == null ? message : '$message\n\n$backup'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: Text(localizations.cancel)),
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: Text(localizations.trayCloseExitAnyway),
              ),
            ],
          ),
        ) ??
        false;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (_exitRequest == null && widget.proxyServer.isRunning && started) {
        widget.proxyServer.retryBind(onlyIfRunning: true).catchError((e) {
          logger.e('retryBind failed on resumed', error: e);
        });
      }

      if (Platforms.isMobile() && started == false) {
        Vpn.isRunning().then((value) {
          Vpn.isVpnStarted = value;
          if (value && !widget.proxyServer.isRunning) {
            widget.proxyServer.start();
          }
          SocketLaunch.startStatus.value = ValueWrap.of(value);
        });
      }
    }

    if (state == AppLifecycleState.detached) {
      logger.d('AppLifecycleState.detached');
      widget.onStop?.call();
      if (_exitRequest == null) {
        unawaited(
          widget.proxyServer.stop().then<void>(
            (_) {},
            onError: (Object error, StackTrace stack) {
              logger.e('stop proxy server failed on detach', error: error, stackTrace: stack);
            },
          ),
        );
      }
      started = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (Platforms.isDesktop()) {
      return Tooltip(
        // 设计稿 title：状态 · 端口 · 操作提示（端口不进胶囊文案，避免启停时宽度变化推动右侧图标）
        message:
            '${started ? localizations.statusRunning : localizations.statusStopped} · :${widget.proxyServer.port} · ${started ? localizations.stop : localizations.start}',
        child: InkWell(borderRadius: BorderRadius.circular(8), onTap: onToggle, child: capsule()),
      );
    }
    // 移动端嵌在 FAB 里：图标恒白，状态色由 FAB 底色表达（运行绿 / 停止灰）
    return IconButton(
      tooltip: started ? localizations.stop : localizations.start,
      icon: Icon(started ? Icons.stop : Icons.play_arrow_sharp, color: Colors.white, size: widget.size.toDouble()),
      onPressed: onToggle,
    );
  }

  /// 更新启动状态并广播（FAB 底色、桌面状态栏等监听 startStatus）
  void _updateStarted(bool value) {
    setState(() {
      started = value;
    });
    SocketLaunch.startStatus.value = ValueWrap.of(value);
  }

  Future<void> onToggle() async {
    if (_exitRequest != null) return;
    if (started) {
      if (!widget.serverLaunch) {
        _updateStarted(false);
        await widget.onStop?.call();
        return;
      }

      widget.proxyServer
          .stop()
          .then((value) {
            widget.onStop?.call();
            if (mounted) {
              _updateStarted(false);
            }
          })
          .catchError((e) {
            logger.e("stop proxy server failed", error: e);
            if (mounted) {
              FlutterToastr.show(localizations.fail, context, duration: 3);
              _updateStarted(widget.proxyServer.isRunning);
            }
          });
    } else {
      start();
    }
  }

  /// 桌面端浅色胶囊（设计稿 .proxy-state）：电源图标 + 状态点 +「运行中 · :9099」
  Widget capsule() {
    var theme = Theme.of(context);
    final green = okColor(theme);
    var color = started ? green : theme.colorScheme.onSurfaceVariant;
    return Container(
      height: 30,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        // 运行中底色：浅色 #F0F8F2，暗黑 --proxy-bg（绿 13%）
        color: started
            ? (theme.brightness == Brightness.light ? const Color(0xFFF0F8F2) : DarkPalette.ok.withValues(alpha: 0.13))
            : theme.colorScheme.surface,
        border: Border.all(color: started ? green.withValues(alpha: 0.4) : theme.dividerColor.withValues(alpha: 0.8)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SvgIcon('power', size: 14, color: color),
          const SizedBox(width: 6),
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(shape: BoxShape.circle, color: color),
          ),
          const SizedBox(width: 6),
          // 不带端口：两种状态等宽（端口见 tooltip 与底部状态栏），胶囊宽度稳定，右侧图标不随启停移位
          Text(
            started ? localizations.statusRunning : localizations.statusStopped,
            style: TextStyle(fontSize: 12, color: theme.colorScheme.onSurface),
          ),
        ],
      ),
    );
  }

  ///启动代理服务器
  Future<void> start() async {
    try {
      if (!widget.serverLaunch) {
        await widget.onStart?.call();
        _updateStarted(true);
        return;
      }

      widget.proxyServer
          .start()
          .then((value) {
            if (mounted) {
              _updateStarted(true);
            }
            widget.onStart?.call();
          })
          .catchError((e) {
            logger.e("启动代理服务器失败", error: e);
            if (!mounted) return;
            String message = localizations.proxyPortRepeat(widget.proxyServer.port);
            FlutterToastr.show(message, context, duration: 3);
          });
    } finally {
      Future.delayed(const Duration(seconds: 5)).then((value) {
        if (!mounted) {
          return;
        }
        if (Platforms.isDesktop()) {
          PCCertChecker.check(context);
        } else if (Platform.isIOS) {
          IOSCertChecker.check(context);
        }
      });
    }
  }
}
