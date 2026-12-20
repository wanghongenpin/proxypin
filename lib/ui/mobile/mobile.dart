/*
 * Copyright 2023 Hongen Wang All rights reserved.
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
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:proxypin/l10n/app_localizations.dart';
import 'package:flutter_toastr/flutter_toastr.dart';
import 'package:proxypin/native/app_lifecycle.dart';
import 'package:proxypin/native/pip.dart';
import 'package:proxypin/native/root_capture.dart';
import 'package:proxypin/native/vpn.dart';
import 'package:proxypin/network/bin/configuration.dart';
import 'package:proxypin/network/bin/listener.dart';
import 'package:proxypin/network/bin/server.dart';
import 'package:proxypin/network/channel/channel.dart';
import 'package:proxypin/network/channel/channel_context.dart';
import 'package:proxypin/network/http/http.dart';
import 'package:proxypin/network/http/websocket.dart';
import 'package:proxypin/network/http/http_client.dart';
import 'package:proxypin/mcp/mcp_service.dart';
import 'package:proxypin/storage/histories.dart';
import 'package:proxypin/storage/traffic_db.dart';
import 'package:proxypin/ui/component/multi_select_controller.dart';
import 'package:proxypin/ui/component/utils.dart';
import 'package:proxypin/ui/configuration.dart';
import 'package:proxypin/ui/content/panel.dart';
import 'package:proxypin/ui/launch/launch.dart';
import 'package:proxypin/ui/mobile/menu/drawer.dart';
import 'package:proxypin/ui/mobile/menu/menu.dart';
import 'package:proxypin/ui/mobile/request/history.dart';
import 'package:proxypin/ui/mobile/request/list.dart';
import 'package:proxypin/ui/mobile/request/search.dart';
import 'package:proxypin/ui/mobile/widgets/pip.dart';
import 'package:proxypin/ui/mobile/widgets/remote_device.dart';
import 'package:proxypin/utils/ip.dart';
import 'package:proxypin/utils/lang.dart';
import 'package:proxypin/utils/listenable_list.dart';
import 'package:proxypin/utils/navigator.dart';

import '../app_update/app_update_repository.dart';
import 'package:proxypin/ui/component/multi_window.dart';
import 'package:proxypin/ui/mobile/debug/breakpoint_executor.dart';

///移动端首页
///@author wanghongen
class MobileHomePage extends StatefulWidget {
  final Configuration configuration;
  final AppConfiguration appConfiguration;

  const MobileHomePage(this.configuration, this.appConfiguration, {super.key});

  @override
  State<StatefulWidget> createState() {
    return MobileHomeState();
  }
}

class MobileApp {
  ///请求列表key
  static final GlobalKey<RequestListState> requestStateKey = GlobalKey<RequestListState>();

  ///搜索key
  static final GlobalKey<MobileSearchState> searchStateKey = GlobalKey<MobileSearchState>();

  ///请求列表容器
  static final container = ListenableList<HttpRequest>();

  static final multiSelectController = MultiSelectController();
}

class MobileHomeState extends State<MobileHomePage> implements EventListener, LifecycleListener {
  /// 选择索引
  final ValueNotifier<int> _selectIndex = ValueNotifier(0);

  StreamSubscription<HistoryItem>? _remoteHistorySubscription;

  Route<void>? _pictureInPictureRoute;

  late ProxyServer proxyServer;

  AppLocalizations get localizations => AppLocalizations.of(context)!;

  bool _isCaptureOrLocalRequest(Channel channel) {
    if (Vpn.isVpnStarted || RootCapture.isActive.value) return true;
    try {
      final host = channel.remoteSocketAddress.host;
      return host == '127.0.0.1' || host == '::1' || host == '::ffff:127.0.0.1' || host == 'localhost';
    } catch (_) {
      return false;
    }
  }

  @override
  void onRequest(Channel channel, HttpRequest request) {
    // Ignore stray external traffic after proxy capture is stopped (#1008, #993, #674)
    if (!_isCaptureOrLocalRequest(channel)) {
      return;
    }
    final listState = MobileApp.requestStateKey.currentState;
    if (listState != null) {
      listState.add(channel, request);
    } else {
      MobileApp.container.add(request);
    }
    PictureInPicture.addData(request.requestUrl);
    // Persist permanently in SQLite DB (never auto-deleted)
    unawaited(TrafficDb.instance.upsertRequest(request));
  }

  @override
  void onResponse(ChannelContext channelContext, HttpResponse response) {
    final clientChannel = channelContext.clientChannel;
    if (clientChannel != null && !_isCaptureOrLocalRequest(clientChannel)) {
      return;
    }
    MobileApp.requestStateKey.currentState?.addResponse(channelContext, response);
    NetworkTabController.current?.updateResponse(response);
    // Persist response permanently in SQLite DB
    unawaited(TrafficDb.instance.updateResponse(response));
  }

  @override
  void onMessage(Channel channel, HttpMessage message, WebSocketFrame frame) {
    var panel = NetworkTabController.current;
    if (panel?.request.get() == message || panel?.response.get() == message) {
      panel?.changeState();
    }
  }

  @override
  void initState() {
    super.initState();

    AppLifecycleBinding.instance.addListener(this);
    proxyServer = ProxyServer(widget.configuration);
    proxyServer.addListener(this);
    proxyServer.start();
    // Initialize persistent SQLite traffic DB & load saved traffic + pinned Compose items
    unawaited(_restoreTrafficFromDb());
    if (Platform.isAndroid) {
      unawaited(RootCapture.isRunning().then((running) {
        if (running) {
          SocketLaunch.startStatus.value = ValueWrap.of(true);
        }
      }));
    }
    // 启动历史记录任务（单例；原由 ConfigPage 触发，配置页移除后在这里保证初始化）
    HistoryTask.ensureInstance(widget.configuration, MobileApp.container);
    _remoteHistorySubscription = HistoryStorage.onRemoteImported.listen((item) => _openHistoryPage(item));

    // MCP 局域网服务：启用时随抓包一起启动，clear_session 同步清空界面列表
    McpService.instance.clearUiSession = () async {
      // Never wipe permanent SQLite DB from remote MCP call
      MobileApp.requestStateKey.currentState?.clean(clearDb: false);
    };
    if (widget.appConfiguration.mcpEnabled) {
      McpService.instance.attach(proxyServer, existing: MobileApp.container.source);
      unawaited(McpService.instance.start(widget.appConfiguration).catchError((e) {
        // 启动失败（如端口/绑定被拒）时持久化关闭，避免每次启动都重复失败
        widget.appConfiguration.mcpEnabled = false;
        widget.appConfiguration.flushConfig();
      }));
    }

    if (widget.appConfiguration.upgradeNoticeV42) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        showUpgradeNotice();
      });
    } else if (Platform.isAndroid) {
      AppUpdateRepository.checkUpdate(context);
    }

    // Handle breakpoint window on mobile
    MultiWindow.onOpenWindow = (widgetName, args) async {
      if (widgetName == 'BreakpointExecutor' && args != null) {
        if (!mounted) return;
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => BreakpointExecutor(
              requestId: args['requestId'],
              request: HttpRequest.fromJson(jsonDecode(jsonEncode(args['request']))),
              response:
                  args['response'] == null ? null : HttpResponse.fromJson(jsonDecode(jsonEncode(args['response']))),
              isResponse: args['type'] == 'response',
            ),
          ),
        );
      }
    };
  }

  @override
  void dispose() {
    AppLifecycleBinding.instance.removeListener(this);
    _remoteHistorySubscription?.cancel();
    super.dispose();
  }

  Future<void> _restoreTrafficFromDb() async {
    await TrafficDb.instance.init();
    final saved = await TrafficDb.instance.loadAllRequests();
    if (!mounted || saved.isEmpty) return;
    final existingIds = MobileApp.container.source.map((e) => e.requestId).toSet();
    final toInsert = saved.where((e) => !existingIds.contains(e.requestId)).toList();
    if (toInsert.isEmpty) return;
    MobileApp.container.source.insertAll(0, toInsert);
    MobileApp.requestStateKey.currentState?.reloadFromContainer();
  }

  void toRequestsView(HistoryItem item, HistoryStorage storage) {}

  void _openHistoryPage(HistoryItem item) {
    _selectIndex.value = 0;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }

      Navigator.of(context)
          .push(MaterialPageRoute(
              builder: (BuildContext context) => HistoryRecord(history: item, proxyServer: proxyServer)))
          .then((value) async {
        Future.delayed(const Duration(seconds: 60), () => item.requests = null);
      });
    });
  }

  int exitTime = 0;

  var requestPageNavigatorKey = GlobalKey<NavigatorState>();

  @override
  Widget build(BuildContext context) {
    var navigationView = [
      NavigatorPage(
          navigatorKey: requestPageNavigatorKey,
          child: RequestPage(proxyServer: proxyServer, appConfiguration: widget.appConfiguration)),
    ];

    // Bottom navigation bar removed; left side drawer is always enabled.
    widget.appConfiguration.bottomNavigation = false;
    _selectIndex.value = 0;

    return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, result) async {
          if (didPop) {
            return;
          }

          if (navigationView[_selectIndex.value].onPopInvoked()) {
            return;
          }

          if (await enterPictureInPicture()) {
            return;
          }

          if (DateTime.now().millisecondsSinceEpoch - exitTime > 1500) {
            exitTime = DateTime.now().millisecondsSinceEpoch;
            if (mounted) {
              FlutterToastr.show(localizations.appExitTips, this.context,
                  rootNavigator: true, duration: FlutterToastr.lengthLong);
            }
            return;
          }
          //退出程序
          SystemNavigator.pop();
        },
        child: ValueListenableBuilder<int>(
            valueListenable: _selectIndex,
            builder: (context, index, child) {
              return Scaffold(body: navigationView.first);
            }));
  }

  @override
  void onUserLeaveHint() {
    enterPictureInPicture();
  }

  Future<bool> enterPictureInPicture() async {
    if (Vpn.isVpnStarted) {
      if (!Platform.isAndroid || !(await (AppConfiguration.instance)).pipEnabled.value) {
        return false;
      }

      List<String>? appList =
          proxyServer.configuration.appWhitelistEnabled ? proxyServer.configuration.appWhitelist : [];
      List<String>? disallowApps;
      if (appList.isEmpty) {
        disallowApps = proxyServer.configuration.appBlacklist ?? [];
      }

      return PictureInPicture.enterPictureInPictureMode(
          Platform.isAndroid ? await localIp() : "127.0.0.1", proxyServer.port,
          appList: appList, disallowApps: disallowApps, setSystemProxy: proxyServer.configuration.enableSystemProxy);
    }
    return false;
  }

  @override
  void onPictureInPictureModeChanged(bool isInPictureInPictureMode) {
    if (isInPictureInPictureMode) {
      if (_pictureInPictureRoute?.isActive ?? false) return;

      final route = PageRouteBuilder<void>(
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          pageBuilder: (context, animation, secondaryAnimation) {
            return PictureInPictureWindow(MobileApp.container);
          });
      _pictureInPictureRoute = route;
      Navigator.of(context).push(route);
      return;
    }

    final route = _pictureInPictureRoute;
    _pictureInPictureRoute = null;
    if (route?.isActive ?? false) {
      // 系统退出画中画时直接移除对应路由，避免 maybePop 检查尚未初始化的 PopScope。
      Navigator.of(context).removeRoute(route!);
    }
    Vpn.isRunning().then((value) {
      Vpn.isVpnStarted = value;
      SocketLaunch.startStatus.value = ValueWrap.of(value);
    });
  }

  void showUpgradeNotice() {
    bool isCN = Localizations.localeOf(context) == const Locale.fromSubtags(languageCode: 'zh');

    String content = isCN
        ? '提示：默认不会开启HTTPS抓包，请安装证书后再开启HTTPS抓包。\n\n'
            '1. 搜索条件支持记忆，重启后自动恢复（可在设置中开启）；\n'
            '2. 移动端请求列表改为紧凑布局，方法、状态码和路径展示更清晰；\n'
            '3. 自定义 CA 支持 EC 私钥和多级证书链，新增 eMudhra 兼容签名链（默认关闭）；\n'
            '4. 优化 VPN 隧道与地址选择，远程脚本缓存支持持久化；\n'
            '5. 修复 HTTP 压缩图片的预览与导出、WebSocket 二进制导出，以及重写/重定向的 HTTP 方法匹配；\n'
            '6. 修复响应长时间等待、外部代理交接、代理重启及系统代理恢复问题；\n'
            '7. Windows 再次启动时激活已有窗口，修复桌面多选状态残留。\n'
        : 'Note: HTTPS capture is disabled by default — please install the certificate before enabling HTTPS capture.\n\n'
            '1. Remember search conditions and restore them after restart (optional in Settings);\n'
            '2. Compact mobile request list with clearer method, status and path details;\n'
            '3. Custom CA supports EC keys and certificate chains; added eMudhra signing chain (off by default);\n'
            '4. Improved VPN tunnels and address selection; persistent remote script cache;\n'
            '5. Fixed HTTP-compressed image preview/export, binary WebSocket export and method matching in rewrite/redirect;\n'
            '6. Fixed long response waits, external proxy handoff, proxy restart and system proxy restoration issues;\n'
            '7. Relaunching Windows now activates the existing window; fixed stale desktop multi-selection state.\n';
    showAlertDialog(isCN ? '更新内容V${AppConfiguration.version}' : "What's new in V${AppConfiguration.version}", content,
        () {
      widget.appConfiguration.upgradeNoticeV42 = false;
      widget.appConfiguration.flushConfig();
    });
  }

  void showAlertDialog(String title, String content, Function onClose) {
    showDialog(
        context: context,
        barrierDismissible: false,
        builder: (context) {
          return AlertDialog(
              scrollable: true,
              actions: [
                TextButton(
                    onPressed: () {
                      onClose.call();
                      Navigator.pop(context);
                    },
                    child: Text(localizations.close))
              ],
              title: Text(title, style: const TextStyle(fontSize: 18)),
              content: SelectableText(content));
        });
  }
}

class RequestPage extends StatefulWidget {
  final ProxyServer proxyServer;
  final AppConfiguration appConfiguration;

  const RequestPage({super.key, required this.proxyServer, required this.appConfiguration});

  @override
  State<RequestPage> createState() => RequestPageState();
}

class RequestPageState extends State<RequestPage> {
  /// 远程连接
  final ValueNotifier<RemoteModel> remoteDevice = ValueNotifier(RemoteModel(connect: false));

  late ProxyServer proxyServer;

  AppLocalizations get localizations => AppLocalizations.of(context)!;

  @override
  void initState() {
    super.initState();
    proxyServer = widget.proxyServer;

    //远程连接
    remoteDevice.addListener(() {
      if (remoteDevice.value.connect) {
        proxyServer.configuration.remoteHost = "http://${remoteDevice.value.host}:${remoteDevice.value.port}";
        checkConnectTask(context);
      } else {
        proxyServer.configuration.remoteHost = null;
      }
    });
  }

  @override
  void dispose() {
    remoteDevice.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(children: [
      Scaffold(
        appBar: _MobileAppBar(widget.appConfiguration, proxyServer, remoteDevice: remoteDevice),
        drawerEnableOpenDragGesture: true,
        drawerEdgeDragWidth: 40,
        drawer: DrawerWidget(proxyServer: proxyServer, container: MobileApp.container),
        body: ValueListenableBuilder(
            valueListenable: remoteDevice,
            builder: (context, value, _) {
              return Column(children: [
                value.connect ? remoteConnect(value) : const SizedBox(),
                Expanded(
                    child: RequestListWidget(
                        key: MobileApp.requestStateKey,
                        proxyServer: proxyServer,
                        list: MobileApp.container,
                        persistToDb: true,
                        selectionController: MobileApp.multiSelectController))
              ]);
            }),
      ),
      PictureInPictureIcon(proxyServer),
      // FAB 用 Stack 定位在右下（内层 Scaffold 的 floatingActionButton 会与底导航布局冲突）
      Positioned(right: 16, bottom: 16, child: _launchActionButton()),
    ]);
  }

  /// 主题色底，运行中 = 白 ⏹，已停止 = 白 ▶（图标白色由 SocketLaunch 移动端分支绘制）
  Widget _launchActionButton() {
    return ValueListenableBuilder<String>(
      valueListenable: widget.appConfiguration.captureModeNotifier,
      builder: (context, mode, _) {
        final isRootMode = Platform.isAndroid && mode == 'root';
        return ValueListenableBuilder<ValueWrap<bool>>(
          valueListenable: SocketLaunch.startStatus,
          builder: (context, status, _) {
            final theme = Theme.of(context);
            return Stack(
              clipBehavior: Clip.none,
              children: [
                SizedBox(
                  width: 48,
                  height: 48,
                  child: FloatingActionButton(
                    onPressed: null,
                    shape: const CircleBorder(),
                    backgroundColor: isRootMode ? Colors.teal.shade700 : theme.colorScheme.primary,
                    child: SocketLaunch(
                      proxyServer: proxyServer,
                      size: 22,
                      startup: proxyServer.configuration.startup,
                      serverLaunch: false,
                      onStart: () async {
                        if (isRootMode) {
                          if (!proxyServer.isRunning) {
                            await proxyServer.start();
                          }
                          if (Vpn.isVpnStarted) Vpn.stopVpn();
                          final res = await RootCapture.start(
                            port: proxyServer.port,
                            configuration: proxyServer.configuration,
                            blockQuic: widget.appConfiguration.rootBlockQuic,
                            blockIpv6: widget.appConfiguration.rootBlockIpv6,
                            captureLan: widget.appConfiguration.rootCaptureLan,
                            enableSystemProxyFallback: widget.appConfiguration.rootHttpProxyFallback,
                          );
                          if (!res.success) {
                            SocketLaunch.startStatus.value = ValueWrap.of(false);
                            if (context.mounted) {
                              FlutterToastr.show(res.message, context, duration: FlutterToastr.lengthLong);
                            }
                            throw Exception(res.message);
                          }
                          return;
                        }

                        if (RootCapture.isActive.value) {
                          await RootCapture.stop();
                        }
                        String host = Platform.isAndroid ? await localIp(readCache: false) : "127.0.0.1";
                        int port = proxyServer.port;
                        if (Platform.isIOS) {
                          await proxyServer.retryBind();
                        }
                        if (remoteDevice.value.ipProxy == true) {
                          host = remoteDevice.value.host!;
                          port = remoteDevice.value.port!;
                        }
                        Vpn.startVpn(host, port, proxyServer.configuration, ipProxy: remoteDevice.value.ipProxy);
                      },
                      onStop: () async {
                        if (RootCapture.isActive.value) {
                          await RootCapture.stop();
                        }
                        Vpn.stopVpn();
                        proxyServer.closeNonLoopbackConnections();
                      },
                    ),
                  ),
                ),
                if (isRootMode)
                  Positioned(
                    right: -2,
                    top: -2,
                    child: IgnorePointer(
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                        decoration: BoxDecoration(
                          color: Colors.black87,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: Colors.white, width: 1),
                        ),
                        child: const Text('ROOT', style: TextStyle(fontSize: 7, fontWeight: FontWeight.w800, color: Colors.white)),
                      ),
                    ),
                  ),
              ],
            );
          },
        );
      },
    );
  }

  /// 远程连接
  Widget remoteConnect(RemoteModel value) {
    return Container(
        margin: const EdgeInsets.only(top: 5, bottom: 5),
        height: 56,
        width: double.infinity,
        child: ElevatedButton(
          style: ButtonStyle(
              shape: WidgetStateProperty.all<RoundedRectangleBorder>(
                  RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)))),
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (BuildContext context) {
            return RemoteDevicePage(remoteDevice: remoteDevice, proxyServer: proxyServer);
          })),
          child: Text(localizations.remoteConnected(remoteDevice.value.os ?? ', ${remoteDevice.value.hostname}'),
              style: Theme.of(context).textTheme.titleMedium),
        ));
  }

  /// 检查远程连接
  Future<void> checkConnectTask(BuildContext context) async {
    int retry = 0;
    Timer.periodic(const Duration(milliseconds: 15000), (timer) async {
      if (remoteDevice.value.connect == false) {
        timer.cancel();
        return;
      }

      try {
        var response = await HttpClients.get("http://${remoteDevice.value.host}:${remoteDevice.value.port}/ping")
            .timeout(const Duration(seconds: 3));
        if (response.bodyAsString == "pong") {
          retry = 0;
          return;
        }
      } catch (e) {
        retry++;
      }

      if (retry > 3) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).removeCurrentSnackBar();

          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text(localizations.remoteConnectDisconnect),
              action: SnackBarAction(
                  label: localizations.disconnect,
                  onPressed: () {
                    timer.cancel();
                    remoteDevice.value = RemoteModel(connect: false);
                  })));
        }
      }
    });
  }
}

/// 移动端AppBar
class _MobileAppBar extends StatelessWidget implements PreferredSizeWidget {
  final AppConfiguration appConfiguration;
  final ProxyServer proxyServer;
  final ValueNotifier<RemoteModel> remoteDevice;

  const _MobileAppBar(this.appConfiguration, this.proxyServer, {required this.remoteDevice});

  Future<void> _onClear(BuildContext context, AppLocalizations localizations) async {
    if (!appConfiguration.clearConfirm) {
      MobileApp.requestStateKey.currentState?.clean(clearDb: true);
      return;
    }

    showConfirmDialog(context, title: localizations.clearConfirm, onConfirm: () {
      MobileApp.requestStateKey.currentState?.clean(clearDb: true);
    });
  }

  @override
  Size get preferredSize => const Size.fromHeight(42);

  @override
  Widget build(BuildContext context) {
    AppLocalizations localizations = AppLocalizations.of(context)!;
    return AppBar(
        leading: Builder(
          builder: (drawerContext) => IconButton(
            tooltip: 'Menu',
            icon: const Icon(Icons.menu),
            onPressed: () => Scaffold.of(drawerContext).openDrawer(),
          ),
        ),
        systemOverlayStyle: Platform.isAndroid
            ? SystemUiOverlayStyle(
                systemNavigationBarColor: ColorScheme.of(context).surface,
                systemNavigationBarIconBrightness:
                    Theme.of(context).brightness == Brightness.dark ? Brightness.light : Brightness.dark,
                statusBarColor: ColorScheme.of(context).surface,
                statusBarIconBrightness:
                    Theme.of(context).brightness == Brightness.dark ? Brightness.light : Brightness.dark,
              )
            : null,
        title: MobileSearch(
          key: MobileApp.searchStateKey,
          config: appConfiguration,
          onSearch: (val) => MobileApp.requestStateKey.currentState?.search(val),
        ),
        actions: [
          IconButton(
              tooltip: localizations.clear,
              icon: const Icon(Icons.delete_outline),
              onPressed: () => _onClear(context, localizations)),
          MoreMenu(proxyServer: proxyServer, remoteDevice: remoteDevice),
          const SizedBox(width: 4),
        ]);
  }
}
