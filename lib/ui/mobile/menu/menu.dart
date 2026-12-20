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
import 'dart:io';

import 'package:date_format/date_format.dart';
import 'package:flutter/material.dart';
import 'package:proxypin/l10n/app_localizations.dart';
import 'package:flutter_toastr/flutter_toastr.dart';
import 'package:proxypin/native/root_capture.dart';
import 'package:proxypin/native/vpn.dart';
import 'package:proxypin/network/bin/server.dart';
import 'package:proxypin/ui/configuration.dart';
import 'package:proxypin/ui/launch/launch.dart';
import 'package:proxypin/ui/mobile/widgets/root_capture_sheet.dart';
import 'package:proxypin/utils/ip.dart';
import 'package:proxypin/utils/lang.dart';
import 'package:proxypin/ui/mobile/mobile.dart';
import 'package:proxypin/ui/mobile/setting/app_filter.dart';
import 'package:proxypin/ui/mobile/setting/report_servers.dart';
import 'package:proxypin/ui/mobile/setting/ssl.dart';
import 'package:proxypin/ui/mobile/widgets/highlight.dart';
import 'package:proxypin/ui/mobile/widgets/remote_device.dart';

/// +号菜单
class MoreMenu extends StatelessWidget {
  static bool sortDesc = true;

  final ProxyServer proxyServer;
  final ValueNotifier<RemoteModel> remoteDevice;

  const MoreMenu({super.key, required this.proxyServer, required this.remoteDevice});

  @override
  Widget build(BuildContext context) {
    AppLocalizations localizations = AppLocalizations.of(context)!;

    return PopupMenuButton(
      offset: const Offset(0, 30),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      elevation: 8,
      color: Theme.of(context).colorScheme.surface,
      child: const SizedBox(height: 38, width: 38, child: Icon(Icons.more_vert, size: 26)),
      itemBuilder: (BuildContext context) {
        return <PopupMenuEntry>[
          PopupMenuItem(
              height: 32,
              child: ListTile(
                  dense: true,
                  title: Text(localizations.httpsProxy),
                  leading:
                      proxyServer.enableSsl ? Icon(Icons.lock_open) : Icon(Icons.https_outlined, color: Colors.red),
                  onTap: () {
                    navigator(context, MobileSslWidget(proxyServer: proxyServer));
                  })),
          if (Platform.isAndroid && AppConfiguration.current != null)
            PopupMenuItem(
                height: 32,
                child: ListTile(
                    dense: true,
                    title: Text(AppConfiguration.current!.captureMode == 'root'
                        ? 'Mode: Root → Switch to VPN'
                        : 'Mode: VPN → Switch to Root'),
                    leading: Icon(
                      AppConfiguration.current!.captureMode == 'root' ? Icons.security : Icons.vpn_lock,
                      color: AppConfiguration.current!.captureMode == 'root' ? Colors.teal : null,
                    ),
                    onTap: () async {
                      final parentCtx = Navigator.of(context).context;
                      await Navigator.maybePop(context);
                      final cfg = AppConfiguration.current!;
                      final next = cfg.captureMode == 'root' ? 'vpn' : 'root';
                      cfg.captureMode = next;
                      final running = Vpn.isVpnStarted || RootCapture.isActive.value;
                      if (!running) {
                        if (parentCtx.mounted) {
                          FlutterToastr.show(next == 'root' ? 'Capture mode: Root (No VPN)' : 'Capture mode: VPN', parentCtx);
                        }
                        return;
                      }
                      if (next == 'root') {
                        Vpn.stopVpn();
                        if (!proxyServer.isRunning) await proxyServer.start();
                        final res = await RootCapture.start(
                          port: proxyServer.port,
                          configuration: proxyServer.configuration,
                          blockQuic: cfg.rootBlockQuic,
                          blockIpv6: cfg.rootBlockIpv6,
                          captureLan: cfg.rootCaptureLan,
                          enableSystemProxyFallback: cfg.rootHttpProxyFallback,
                        );
                        SocketLaunch.startStatus.value = ValueWrap.of(res.success);
                        if (parentCtx.mounted) FlutterToastr.show(res.message, parentCtx);
                      } else {
                        await RootCapture.stop();
                        if (!proxyServer.isRunning) await proxyServer.start();
                        final host = await localIp(readCache: false);
                        Vpn.startVpn(host, proxyServer.port, proxyServer.configuration);
                        SocketLaunch.startStatus.value = ValueWrap.of(true);
                        if (parentCtx.mounted) FlutterToastr.show('Switched to live VPN capture', parentCtx);
                      }
                    })),
          if (Platform.isAndroid)
            PopupMenuItem(
                height: 32,
                child: ListTile(
                    dense: true,
                    title: const Text('Root Options & Diagnostics'),
                    leading: const Icon(Icons.tune),
                    onTap: () async {
                      final parentCtx = Navigator.of(context).context;
                      await Navigator.maybePop(context);
                      if (parentCtx.mounted) RootCaptureSheet.show(parentCtx, proxyServer);
                    })),
          if (Platform.isAndroid)
            PopupMenuItem(
                height: 32,
                child: ListTile(
                    dense: true,
                    title: Text(localizations.appWhitelist),
                    leading: const Icon(Icons.android_rounded),
                    onTap: () {
                      navigator(context, AppWhitelist(proxyServer: proxyServer));
                    })),
          PopupMenuItem(
              height: 32,
              child: ListTile(
                dense: true,
                leading: const Icon(Icons.devices),
                title: Text(localizations.remoteDevice),
                onTap: () {
                  Navigator.maybePop(context);
                  navigator(context, RemoteDevicePage(proxyServer: proxyServer, remoteDevice: remoteDevice));
                },
              )),
          PopupMenuItem(
              height: 32,
              child: ListTile(
                dense: true,
                leading: const Icon(Icons.cloud_upload_outlined),
                title: Text(localizations.reportServers),
                onTap: () {
                  Navigator.maybePop(context);
                  navigator(context, const ReportServersPageMobile());
                },
              )),
          const PopupMenuDivider(height: 0),
          // 收藏/历史入口已移到「配置」页顶部卡片，此处不再重复
          PopupMenuItem(
              height: 32,
              child: ListTile(
                dense: true,
                leading: const Icon(Icons.search),
                title: Text(localizations.search),
                onTap: () async {
                  await Navigator.maybePop(context);

                  MobileApp.searchStateKey.currentState?.showSearch();
                },
              )),
          PopupMenuItem(
              height: 32,
              child: ListTile(
                dense: true,
                leading: const Icon(Icons.highlight_outlined),
                title: Text('${localizations.keyword}${localizations.highlight}'),
                onTap: () {
                  navigator(context, const KeywordHighlight());
                },
              )),
          PopupMenuItem(
              height: 32,
              child: ListTile(
                dense: true,
                leading: const Icon(Icons.share_outlined),
                title: Text(localizations.viewExport),
                onTap: () async {
                  Navigator.maybePop(context);
                  var name = formatDate(DateTime.now(), [m, '-', d, ' ', HH, ':', nn, ':', ss]);
                  MobileApp.requestStateKey.currentState?.export(context, 'ProxyPin$name');
                },
              )),
          PopupMenuItem(
              height: 32,
              child: ListTile(
                dense: true,
                leading: const Icon(Icons.checklist_rtl_outlined),
                title: Text(localizations.select),
                onTap: () async {
                  await Navigator.maybePop(context);
                  MobileApp.multiSelectController.toggleSelectionMode();
                },
              )),
          PopupMenuItem(
              height: 32,
              child: ListTile(
                dense: true,
                leading: const Icon(Icons.sort, size: 16),
                title: Text(sortDesc ? localizations.timeAsc : localizations.timeDesc),
                onTap: () async {
                  await Navigator.maybePop(context);

                  sortDesc = !sortDesc;
                  MobileApp.requestStateKey.currentState?.sort(sortDesc);
                },
              )),
        ];
      },
    );
  }

  void navigator(BuildContext context, Widget widget) async {
    await Navigator.maybePop(context);
    if (context.mounted) {
      Navigator.of(context).push(
        MaterialPageRoute(builder: (BuildContext context) => widget),
      );
    }
  }
}
