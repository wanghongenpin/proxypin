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

import 'dart:collection';

import 'package:date_format/date_format.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_toastr/flutter_toastr.dart';
import 'package:proxypin/l10n/app_localizations.dart';
import 'package:proxypin/network/bin/configuration.dart';
import 'package:proxypin/network/bin/server.dart';
import 'package:proxypin/network/channel/host_port.dart';
import 'package:proxypin/network/components/host_filter.dart';
import 'package:proxypin/network/http/http.dart';
import 'package:proxypin/network/http/http_client.dart';
import 'package:proxypin/network/util/process_info.dart';
import 'package:proxypin/ui/component/model/search_model.dart';
import 'package:proxypin/ui/component/multi_select_controller.dart';
import 'package:proxypin/ui/component/utils.dart';
import 'package:proxypin/ui/component/widgets.dart';
import 'package:proxypin/ui/configuration.dart';
import 'package:proxypin/ui/mobile/request/request_sequence.dart';
import 'package:proxypin/utils/export_request.dart';
import 'package:proxypin/utils/lang.dart';
import 'package:proxypin/utils/listenable_list.dart';

///域名列表
///@author wanghongen
class DomainList extends StatefulWidget {
  final ListenableList<HttpRequest> list;
  final ProxyServer proxyServer;
  final Function(List<HttpRequest>)? onRemove;
  final VoidCallback? onInitialized; // 初始化完成回调

  const DomainList({super.key, required this.list, required this.proxyServer, this.onRemove, this.onInitialized});

  @override
  State<StatefulWidget> createState() {
    return DomainListState();
  }
}

class DomainListState extends State<DomainList> with AutomaticKeepAliveClientMixin {
  final ScrollController _scrollController = ScrollController();
  final Map<String, Future<Uint8List>> _iconFutures = {};

  GlobalKey<RequestSequenceState> requestSequenceKey = GlobalKey<RequestSequenceState>();
  late Configuration configuration;

  //域名和对应请求列表的映射
  Map<HostAndPort, List<HttpRequest>> containerMap = {};

  //域名列表 为了维护插入顺序
  LinkedHashSet<HostAndPort> domainList = LinkedHashSet<HostAndPort>();

  //显示的域名 最新的在顶部
  List<HostAndPort> view = [];

  HostAndPort? showHostAndPort;

  //域名匹配函数；为 null 表示当前没有搜索条件
  bool Function(String)? _domainMatcher;

  bool changing = false;

  bool sortDesc = true;

  AppLocalizations get localizations => AppLocalizations.of(context)!;

  @override
  initState() {
    super.initState();
    configuration = widget.proxyServer.configuration;
    initFromContainer();

    // 通知父组件初始化完成
    WidgetsBinding.instance.addPostFrameCallback((_) {
      widget.onInitialized?.call();
    });
  }

  void initFromContainer() {
    for (var request in widget.list) {
      var hostAndPort = request.hostAndPort;
      if (hostAndPort == null) continue;
      domainList.add(hostAndPort);
      var list = containerMap[hostAndPort] ??= [];
      list.add(request);
    }

    view = domainList.toList().reversed.toList();
  }

  void add(HttpRequest request) {
    var hostAndPort = request.hostAndPort;
    if (hostAndPort == null) return;
    domainList.remove(hostAndPort);
    domainList.add(hostAndPort);

    var list = containerMap[hostAndPort] ??= [];
    list.add(request);
    if (showHostAndPort == hostAndPort) {
      requestSequenceKey.currentState?.add(request);
    }

    if (!filter(hostAndPort)) {
      return;
    }

    view = [...domainList.where(filter)].reversed.toList();
    changeState();
  }

  void addResponse(HttpResponse response) {
    HostAndPort? hostAndPort = response.request?.hostAndPort;
    if (response.isWebSocket) {
      add(response.request!);
    }

    if (showHostAndPort == hostAndPort) {
      requestSequenceKey.currentState?.addResponse(response);
    }
  }

  void clean() {
    setState(() {
      view.clear();
      domainList.clear();
      containerMap.clear();

      initFromContainer();
    });
  }

  void remove(List<HttpRequest> list) {
    for (var request in list) {
      containerMap[request.hostAndPort]?.remove(request);
      if (containerMap[request.hostAndPort]?.isEmpty ?? false) {
        domainList.remove(request.hostAndPort);
        view.remove(request.hostAndPort);
      }
    }

    setState(() {});
  }

  ///搜索域名
  void search(SearchModel? searchModel) {
    final keyword = searchModel?.keyword?.trim();
    if (searchModel == null || keyword == null || keyword.isEmpty) {
      _domainMatcher = null;
      setState(() {
        view = List.of(domainList.toList().reversed);
      });
      return;
    }

    _domainMatcher = searchModel.buildMatcher();
    view = List.of(domainList.where(filter).toList().reversed);
    changeState();
  }

  ///排序
  void sort(bool desc) {
    sortDesc = desc;
  }

  bool filter(HostAndPort hostAndPort) {
    final matcher = _domainMatcher;
    if (matcher == null) {
      return true;
    }
    return matcher(hostAndPort.domain);
  }

  void changeState() {
    //防止频繁刷新
    if (!changing) {
      changing = true;
      Future.delayed(const Duration(milliseconds: 350), () {
        if (!mounted) return;
        setState(() {
          changing = false;
        });
      });
    }
  }

  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);

    return Scrollbar(
      controller: _scrollController,
      child: ListView.separated(
        controller: _scrollController,
        padding: const EdgeInsets.only(bottom: 76),
        separatorBuilder: (context, index) =>
            Divider(thickness: 0.2, height: 0.5, color: Theme.of(context).dividerColor),
        itemCount: view.length,
        itemBuilder: (ctx, index) => title(index),
      ),
    );
  }

  Widget title(int index) {
    final hostAndPort = view.elementAt(index);
    final value = containerMap[hostAndPort];
    final use12h = AppConfiguration.current?.use12HourFormat == true;
    final time = value == null
        ? ''
        : formatDate(
            value.last.requestTime,
            use12h ? [m, '/', d, ' ', hh, ':', nn, ':', ss, ' ', am] : [m, '/', d, ' ', HH, ':', nn, ':', ss],
          );

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final colorScheme = theme.colorScheme;
    final mutedColor = isDark ? DarkPalette.text3 : colorScheme.onSurfaceVariant.withValues(alpha: 0.72);
    final secondaryTextColor = isDark ? DarkPalette.text2 : colorScheme.onSurfaceVariant;
    final primaryTextColor = isDark ? DarkPalette.text1 : colorScheme.onSurface;
    final neutralBadgeBg = isDark ? DarkPalette.countBg : colorScheme.surfaceContainerHighest;
    final firstRequest = value?.cast<HttpRequest?>().firstWhere(
          (r) => r?.processInfo != null,
          orElse: () => value.isEmpty ? null : value.first,
        );

    return Dismissible(
      key: ValueKey('domain_${hostAndPort.domain}'),
      direction: DismissDirection.horizontal,
      background: Container(
        color: Colors.red.shade600,
        alignment: Alignment.centerLeft,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        child: const Icon(Icons.delete, color: Colors.white),
      ),
      secondaryBackground: Container(
        color: Colors.red.shade600,
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        child: const Icon(Icons.delete, color: Colors.white),
      ),
      onDismissed: (_) {
        setState(() {
          var requests = containerMap.remove(hostAndPort);
          domainList.remove(hostAndPort);
          view.remove(hostAndPort);
          if (requests != null) {
            widget.onRemove?.call(requests);
          }
        });
      },
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: InkWell(
        onLongPress: () => menu(index),
        onTap: () {
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (context) {
                showHostAndPort = hostAndPort;
                var list = containerMap[hostAndPort];

                return Scaffold(
                  appBar: AppBar(title: Text(hostAndPort.domain, style: const TextStyle(fontSize: 16))),
                  body: RequestSequence(
                    key: requestSequenceKey,
                    displayDomain: false,
                    container: ListenableList(sortDesc ? list : list?.reversed.toList()),
                    sortDesc: sortDesc,
                    onRemove: (requests) {
                      widget.onRemove?.call(requests);
                      remove(requests);
                    },
                    proxyServer: widget.proxyServer,
                    selectionController: MultiSelectController(),
                  ),
                );
              },
            ),
          );
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              _buildAppBadge(firstRequest?.processInfo, neutralBadgeBg, mutedColor),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      hostAndPort.domain,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        fontFamily: 'monospace',
                        color: primaryTextColor,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      localizations.domainListSubtitle(value?.length ?? '', time),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 10.5, color: secondaryTextColor),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Icon(Icons.chevron_right, size: 18, color: mutedColor),
            ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAppBadge(ProcessInfo? processInfo, Color neutralBadgeBg, Color mutedColor) {
    if (processInfo == null) {
      return _fallbackBadge(neutralBadgeBg, mutedColor, Icons.public);
    }

    final cachedIcon = processInfo.cacheIcon;
    if (cachedIcon != null && cachedIcon.isNotEmpty) {
      return _appIconImage(cachedIcon);
    }

    final iconFuture = _iconFutures.putIfAbsent(processInfo.id, processInfo.getIcon);
    return FutureBuilder<Uint8List>(
      future: iconFuture,
      builder: (context, snapshot) {
        final icon = snapshot.data;
        if (icon != null && icon.isNotEmpty) {
          return _appIconImage(icon);
        }
        return _fallbackBadge(neutralBadgeBg, mutedColor, Icons.apps_rounded);
      },
    );
  }

  Widget _appIconImage(Uint8List icon) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: Image.memory(icon, width: 27, height: 27, fit: BoxFit.cover, gaplessPlayback: true),
    );
  }

  Widget _fallbackBadge(Color neutralBadgeBg, Color mutedColor, IconData icon) {
    return Container(
      width: 27,
      height: 27,
      decoration: BoxDecoration(color: neutralBadgeBg, borderRadius: BorderRadius.circular(6)),
      alignment: Alignment.center,
      child: Icon(icon, size: 14, color: mutedColor),
    );
  }

  void scrollToTop() {
    _scrollController.animateTo(0, duration: const Duration(milliseconds: 300), curve: Curves.easeInOut);
  }

  ///菜单
  void menu(int index) {
    var hostAndPort = view.elementAt(index);

    showModalBottomSheet(
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(10))),
      context: context,
      enableDrag: true,
      builder: (ctx) {
        return Wrap(
          alignment: WrapAlignment.center,
          children: [
            BottomSheetItem(
              text: localizations.copyHost,
              onPressed: () {
                Clipboard.setData(ClipboardData(text: hostAndPort.host));
                FlutterToastr.show(localizations.copied, context);
              },
            ),
            const Divider(thickness: 0.5, height: 5),
            BottomSheetItem(
              text: localizations.addBlacklist,
              onPressed: () {
                HostFilter.blacklist.add(hostAndPort.host);
                configuration.flushConfig();
                FlutterToastr.show(localizations.addSuccess, context);
              },
            ),
            const Divider(thickness: 0.5, height: 5),
            BottomSheetItem(
              text: localizations.addWhitelist,
              onPressed: () {
                HostFilter.whitelist.add(hostAndPort.host);
                configuration.flushConfig();
                FlutterToastr.show(localizations.addSuccess, context);
              },
            ),
            const Divider(thickness: 0.5, height: 5),
            BottomSheetItem(
              text: localizations.deleteWhitelist,
              onPressed: () {
                HostFilter.whitelist.remove(hostAndPort.host);
                configuration.flushConfig();
                FlutterToastr.show(localizations.deleteSuccess, context);
              },
            ),
            const Divider(thickness: 0.5, height: 5),
            BottomSheetItem(
              text: localizations.repeatDomainRequests,
              onPressed: () {
                repeatDomainRequests(hostAndPort);
              },
            ),
            const Divider(thickness: 0.5, height: 5),
            BottomSheetItem(
              text: localizations.exportDomainHar,
              onPressed: () {
                exportDomainHar(hostAndPort);
              },
            ),
            const Divider(thickness: 0.5, height: 5),
            BottomSheetItem(
              text: localizations.delete,
              onPressed: () {
                setState(() {
                  var requests = containerMap.remove(hostAndPort);
                  domainList.remove(hostAndPort);
                  view.remove(hostAndPort);
                  if (requests != null) {
                    widget.onRemove?.call(requests);
                  }
                  FlutterToastr.show(localizations.deleteSuccess, context);
                });
              },
            ),
            Container(color: Theme.of(context).hoverColor, height: 8),
            TextButton(
              child: Container(
                height: 45,
                width: double.infinity,
                padding: const EdgeInsets.only(top: 10),
                child: Text(localizations.cancel, textAlign: TextAlign.center),
              ),
              onPressed: () {
                Navigator.of(ctx).pop();
              },
            ),
          ],
        );
      },
    );
  }

  //重复域名下请求
  void repeatDomainRequests(HostAndPort hostAndPort) async {
    var requests = containerMap[hostAndPort];
    if (requests == null) return;

    for (var httpRequest in requests.toList()) {
      var request = httpRequest.copy(uri: httpRequest.requestUrl);
      var proxyInfo = widget.proxyServer.isRunning ? ProxyInfo.of("127.0.0.1", widget.proxyServer.port) : null;
      try {
        await HttpClients.proxyRequest(request, proxyInfo: proxyInfo);
        if (mounted) FlutterToastr.show(localizations.reSendRequest, rootNavigator: true, context);
      } catch (e) {
        if (mounted) FlutterToastr.show('${localizations.fail}$e', rootNavigator: true, context);
      }
    }
  }

  Future<void> exportDomainHar(HostAndPort hostAndPort) async {
    var requests = containerMap[hostAndPort] ?? [];
    if (requests.isEmpty) {
      if (mounted) FlutterToastr.show(localizations.emptyData, context);
      return;
    }

    var folderName = _domainFileName(hostAndPort, '').replaceAll('.', '');
    showExportDialog(context, requests, folderName);
  }

  String _domainFileName(HostAndPort hostAndPort, String extension) {
    var suffix = (hostAndPort.port == 80 || hostAndPort.port == 443) ? '' : '_${hostAndPort.port}';
    var safeDomain = '${hostAndPort.host}$suffix'.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    if (safeDomain.isEmpty) {
      safeDomain = 'domain';
    }
    return 'proxypin_${safeDomain}_${DateTime.now().dateFormat()}.$extension';
  }
}
