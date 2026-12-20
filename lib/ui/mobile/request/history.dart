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

import 'package:date_format/date_format.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:proxypin/l10n/app_localizations.dart';
import 'package:flutter_toastr/flutter_toastr.dart';
import 'package:get/get.dart';
import 'package:proxypin/network/bin/configuration.dart';
import 'package:proxypin/network/bin/server.dart';
import 'package:proxypin/network/channel/host_port.dart';
import 'package:proxypin/network/http/http.dart';
import 'package:proxypin/network/http/http_client.dart';
import 'package:proxypin/network/util/logger.dart';
import 'package:proxypin/storage/histories.dart';
import 'package:proxypin/storage/traffic_db.dart';
import 'package:proxypin/ui/component/history_cache_time.dart';
import 'package:proxypin/ui/component/multi_select_controller.dart';
import 'package:proxypin/ui/component/selection_action_bar.dart';
import 'package:proxypin/ui/component/utils.dart';
import 'package:proxypin/ui/component/widgets.dart';
import 'package:proxypin/ui/mobile/request/list.dart';
import 'package:proxypin/ui/mobile/request/search.dart';
import 'package:proxypin/utils/listenable_list.dart';
import 'package:proxypin/utils/platform.dart';
import 'package:proxypin/utils/quick_share.dart';
import 'package:share_plus/share_plus.dart';

import '../../../utils/har.dart';

class MobileHistory extends StatefulWidget {
  final ProxyServer proxyServer;
  final HistoryTask historyTask;
  final ListenableList<HttpRequest> container;
  final String? autoOpenHistoryPath;

  const MobileHistory(
      {super.key,
      required this.proxyServer,
      required this.container,
      required this.historyTask,
      this.autoOpenHistoryPath});

  @override
  State<StatefulWidget> createState() {
    return _MobileHistoryState();
  }
}

///重发所有请求
void _repeatAllRequests(Iterable<HttpRequest> requests, ProxyServer proxyServer, {BuildContext? context}) async {
  var localizations = context == null ? null : AppLocalizations.of(context);

  for (var request in requests) {
    var httpRequest = request.copy(uri: request.requestUrl);
    var proxyInfo = proxyServer.isRunning ? ProxyInfo.of("127.0.0.1", proxyServer.port) : null;
    try {
      await HttpClients.proxyRequest(httpRequest, proxyInfo: proxyInfo, timeout: const Duration(seconds: 3));
      if (context != null && context.mounted) {
        FlutterToastr.show(localizations!.reSendRequest, rootNavigator: true, context);
      }
    } catch (e) {
      if (context != null && context.mounted) {
        FlutterToastr.show('${localizations!.fail} $e', rootNavigator: true, context);
      }
    }
  }
}

class _MobileHistoryState extends State<MobileHistory> {
  ///是否保存会话
  static bool _sessionSaved = false;
  late Configuration configuration;
  var storageInstance = HistoryStorage.instance;
  HistoryStorage? _storage;
  late final OnchangeListEvent<HistoryItem> _historyListener;
  late final MultiSelectListener<String> _selectionListener;
  final MultiSelectController selectionController = MultiSelectController();
  bool _autoOpened = false;

  @override
  void initState() {
    super.initState();
    configuration = widget.proxyServer.configuration;
    _historyListener = OnchangeListEvent<HistoryItem>(() {
      if (!mounted) {
        return;
      }
      //存储变动（定时清理、远程导入、删除）后剔除已不存在的选择
      final storage = _storage;
      if (storage != null) {
        selectionController.prune(storage.histories.map((item) => item.stableId.toString()));
      }
      setState(() {});
    });
    _selectionListener = MultiSelectListener<String>((_) {
      if (mounted) {
        setState(() {});
      }
    });
    selectionController.selectedIds.addListener(_selectionListener);
    storageInstance.then((storage) {
      _storage = storage;
      storage.addListener(_historyListener);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _openImportedHistoryIfNeeded());
  }

  @override
  void dispose() {
    selectionController.selectedIds.removeListener(_selectionListener);
    selectionController.clear();
    storageInstance.then((storage) => storage.removeListener(_historyListener));
    super.dispose();
  }

  AppLocalizations get localizations => AppLocalizations.of(context)!;

  Future<void> _openImportedHistoryIfNeeded() async {
    if (_autoOpened || !mounted) {
      return;
    }

    final targetPath = widget.autoOpenHistoryPath;
    if (targetPath == null || targetPath.isEmpty) {
      return;
    }

    final storage = await storageInstance;
    if (!mounted) {
      return;
    }

    HistoryItem? target;
    for (final history in storage.histories) {
      if (history.path == targetPath) {
        target = history;
        break;
      }
    }
    if (target == null) {
      return;
    }

    _autoOpened = true;
    toRequestsView(target, storage);
  }

  @override
  Widget build(BuildContext context) {
    return futureWidget(storageInstance, (storage) {
      return Obx(() {
        final selectionMode = selectionController.isSelectionMode;
        final histories = storage.histories;
        //当前可见 id（最新在前），全选以可见项为准，不包含未保存会话 banner
        final visibleIds = [
          for (int i = histories.length - 1; i >= 0; i--) histories.elementAt(i).stableId.toString()
        ];

        List<Widget> children = [];

        if (widget.container.isNotEmpty == true &&
            !_sessionSaved &&
            widget.historyTask.history == null &&
            !selectionMode) {
          //当前会话未保存，是否保存当前会话
          children.add(buildSaveSession(storage));
        }

        for (int i = histories.length - 1; i >= 0; i--) {
          var entry = histories.elementAt(i);
          children.add(buildItem(storage, i, entry));
        }

        return PopScope(
            canPop: !selectionMode,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop && selectionMode) {
                selectionController.clear();
              }
            },
            child: Scaffold(
                appBar: AppBar(
                    title: Text(localizations.history, style: const TextStyle(fontSize: 16)),
                    centerTitle: true,
                    actions: [
                      IconButton(
                          onPressed: () => _openGlobalHistorySearch(context),
                          icon: const Icon(Icons.search, size: 20),
                          tooltip: localizations.search),
                      IconButton(
                          onPressed: () => import(storage),
                          icon: const Icon(Icons.input, size: 18),
                          tooltip: localizations.import),
                      const SizedBox(width: 3),
                      HistoryCacheTime(configuration, onSelected: (val) {
                        if (val == 0) {
                          widget.container.removeListener(widget.historyTask);
                        } else {
                          widget.container.addListener(widget.historyTask);
                        }
                      }),
                      const SizedBox(width: 5)
                    ]),
                body: Column(children: [
                  if (selectionMode)
                    SelectionActionBar(
                        selectionController: selectionController,
                        onDelete: deleteSelectedHistories,
                        onSelectAll: () => selectionController.toggleSelectAll(visibleIds),
                        visibleCount: () => visibleIds.length),
                  Expanded(
                      child: children.isEmpty
                          ? Center(child: Text(localizations.emptyData))
                          : ListView.separated(
                              itemCount: children.length,
                              itemBuilder: (context, index) => children[index],
                              separatorBuilder: (_, index) => const Divider(thickness: 0.3, height: 0),
                            ))
                ])));
      });
    });
  }

  //构建保存会话
  Widget buildSaveSession(HistoryStorage storage) {
    var name = formatDate(DateTime.now(), [mm, '-', d, ' ', HH, ':', nn, ':', ss]);

    return ListTile(
        dense: true,
        title: Text(name),
        subtitle: Text(localizations.historyUnSave),
        trailing: TextButton.icon(
          icon: const Icon(Icons.save),
          label: Text(localizations.save),
          onPressed: () async {
            setState(() {
              widget.container.addListener(widget.historyTask);
              widget.historyTask.startTask();
              _sessionSaved = true;
            });
          },
        ),
        onTap: () {});
  }

  /// Global search across all captured requests stored in SQLite DB (issue #1055).
  void _openGlobalHistorySearch(BuildContext context) {
    final ctrl = TextEditingController();
    showDialog(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: Text(localizations.search, style: const TextStyle(fontSize: 16)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: 'Keyword (URL, host, header, body, status)',
            prefixIcon: Icon(Icons.search),
            border: OutlineInputBorder(),
          ),
          onSubmitted: (val) {
            Navigator.pop(dialogCtx);
            _runHistorySearch(val);
          },
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogCtx), child: Text(localizations.cancel)),
          FilledButton(
            onPressed: () {
              final val = ctrl.text;
              Navigator.pop(dialogCtx);
              _runHistorySearch(val);
            },
            child: Text(localizations.search),
          ),
        ],
      ),
    );
  }

  Future<void> _runHistorySearch(String keyword) async {
    final results = await TrafficDb.instance.searchRequests(keyword);
    if (!mounted) return;
    final item = HistoryItem('Search: $keyword', 'search_${DateTime.now().millisecondsSinceEpoch}.txt', results.length, 0);
    item.requests = results;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          appBar: AppBar(title: Text('Search "$keyword" (${results.length})', style: const TextStyle(fontSize: 15))),
          body: RequestListWidget(
            proxyServer: widget.proxyServer,
            list: ListenableList(results),
            selectionController: MultiSelectController(),
          ),
        ),
      ),
    );
  }

  //导入har
  Future<void> import(HistoryStorage storage) async {
    final file = await FilePicker.pickFile(type: FileType.any);
    if (file == null) {
      return;
    }

    try {
      var historyItem = await storage.addHarFile(file.xFile);
      setState(() {
        toRequestsView(historyItem, storage);
        FlutterToastr.show(localizations.importSuccess, context);
      });
    } catch (e, t) {
      logger.e("导入失败", error: e, stackTrace: t);
      if (mounted) {
        FlutterToastr.show("${localizations.importFailed} $e", context);
      }
    }
  }

  int selectIndex = -1;

  //构建历史记录
  Widget buildItem(HistoryStorage storage, int index, HistoryItem item) {
    final id = item.stableId.toString();
    final selectionMode = selectionController.isSelectionMode;

    return GestureDetector(
        onLongPressStart: (detail) async {
          if (Platform.isAndroid) HapticFeedback.mediumImpact();
          //选择态长按直接切换勾选，不弹单条菜单
          if (selectionMode) {
            selectionController.toggle(id);
            return;
          }

          setState(() {
            selectIndex = index;
          });

          final menuItems = <PopupMenuEntry>[
            PopupMenuItem(
                child: Text(localizations.select), onTap: () => selectionController.selectOnly(id)),
            PopupMenuItem(child: Text(localizations.rename), onTap: () => renameHistory(storage, item)),
            PopupMenuItem(
                child: Text(localizations.share), onTap: () => export(storage, item, offset: detail.globalPosition)),
          ];

          if (QuickShareService.isRemoteConnected(widget.proxyServer) && item.requestLength > 0) {
            menuItems.addAll([
              PopupMenuItem(
                  child: Text('${localizations.send} ${localizations.remoteDevice}'),
                  onTap: () => sendToRemote(storage, item)),
            ]);
          }

          menuItems.addAll([
            const PopupMenuDivider(height: 0.3),
            PopupMenuItem(
                child: Text(localizations.repeatAllRequests),
                onTap: () async {
                  var requests = (await storage.getRequests(item)).reversed;
                  //重发所有请求
                  _repeatAllRequests(requests.toList(), widget.proxyServer, context: mounted ? context : null);
                }),
            const PopupMenuDivider(height: 0.3),
            PopupMenuItem(child: Text(localizations.delete), onTap: () => deleteHistory(storage, index))
          ]);

          final popupOffset = detail.globalPosition.translate(-50, index == 0 ? -100 : 100);
          showContextMenu(context, popupOffset, items: menuItems).whenComplete(() {
            setState(() {
              selectIndex = -1;
            });
          });
        },
        child: ListTile(
          dense: true,
          selected: selectIndex == index,
          leading: selectionMode
              ? Icon(
                  selectionController.contains(id)
                      ? Icons.check_box_outlined
                      : Icons.check_box_outline_blank_outlined,
                  size: 20,
                  color: selectionController.contains(id) ? Theme.of(context).colorScheme.primary : null)
              : null,
          title: Text(item.name),
          subtitle: Text(localizations.historySubtitle(item.requestLength, item.size)),
          onTap: () {
            if (selectionMode) {
              selectionController.toggle(id);
              return;
            }
            toRequestsView(item, storage);
          },
        ));
  }

  void toRequestsView(HistoryItem item, HistoryStorage storage) {
    Navigator.of(context)
        .push(MaterialPageRoute(
            builder: (BuildContext context) => HistoryRecord(history: item, proxyServer: widget.proxyServer)))
        .then((value) async {
      if (item != widget.historyTask.history && item.requests != null && item.requestLength != item.requests?.length) {
        await storage.flushRequests(item, item.requests!);
        setState(() {});
      }
      Future.delayed(const Duration(seconds: 60), () => item.requests = null);
    });
  }

  //导出har
  Future<void> export(HistoryStorage storage, HistoryItem item, {Offset? offset}) async {
    //文件名称
    String fileName =
        '${item.name.contains("ProxyPin") ? '' : 'ProxyPin'}${item.name}.har'.replaceAll(" ", "_").replaceAll(":", "_");
    //获取请求
    List<HttpRequest> requests = await storage.getRequests(item);
    var json = await Har.writeJson(requests, title: item.name);
    var file = XFile.fromData(utf8.encode(json), mimeType: "har");

    Rect? rect;
    if (await Platforms.isIpad() && offset != null) {
      rect = Rect.fromCenter(center: offset, width: 1, height: 1);
    }

    SharePlus.instance.share(ShareParams(files: [file], fileNameOverrides: [fileName], sharePositionOrigin: rect));
    Future.delayed(const Duration(seconds: 30), () => item.requests = null);
  }

  Future<void> sendToRemote(HistoryStorage storage, HistoryItem item) async {
    if (!QuickShareService.isRemoteConnected(widget.proxyServer)) {
      if (mounted) {
        FlutterToastr.show('${localizations.notConnected} ${localizations.remoteDevice}', context);
      }
      return;
    }

    final requests = await storage.getRequests(item);
    if (requests.isEmpty) {
      if (mounted) {
        FlutterToastr.show(localizations.emptyData, context);
      }
      return;
    }

    final result = await QuickShareService.sendHistoryToRemote(widget.proxyServer, requests, historyName: item.name);
    if (mounted) {
      FlutterToastr.show(
          '${localizations.send}: ${localizations.success} ${result.success}, ${localizations.fail} ${result.failed}',
          context);
    }

    Future.delayed(const Duration(seconds: 30), () => item.requests = null);
  }

  //重命名
  void renameHistory(HistoryStorage storage, HistoryItem item) {
    String name = "";
    showDialog(
        context: context,
        builder: (context) {
          return AlertDialog(
            content: TextField(
              decoration: InputDecoration(label: Text(localizations.name)),
              onChanged: (val) => name = val,
            ),
            actions: <Widget>[
              TextButton(onPressed: () => Navigator.pop(context), child: Text(localizations.cancel)),
              TextButton(
                child: Text(localizations.save),
                onPressed: () {
                  if (name.isEmpty) {
                    FlutterToastr.show(localizations.historyEmptyName, context, position: 2);
                    return;
                  }
                  Navigator.of(context).pop();
                  setState(() {
                    item.name = name;
                    storage.refresh();
                  });
                },
              ),
            ],
          );
        });
  }

  //批量删除选中的历史记录
  void deleteSelectedHistories() {
    final selectedIds = selectionController.selectedIds.map(int.parse).toSet();
    if (selectedIds.isEmpty) {
      return;
    }

    showConfirmDialog(context,
        content: localizations.historyDeleteConfirm,
        onConfirm: () async {
          final storage = await storageInstance;
          //正在录制的会话被删时先停掉写入任务
          if (widget.historyTask.history != null &&
              selectedIds.contains(widget.historyTask.history!.stableId)) {
            widget.historyTask.cancelTask();
          }
          await storage.removeHistories(selectedIds);
          selectionController.clear();
          if (mounted) {
            FlutterToastr.show(localizations.deleteSuccess, context);
          }
        });
  }

  //删除
  void deleteHistory(HistoryStorage storage, int index) {
    showDialog(
        context: context,
        builder: (context) {
          return AlertDialog(
            title: Text(localizations.historyDeleteConfirm, style: const TextStyle(fontSize: 18)),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context), child: Text(localizations.cancel)),
              TextButton(
                  onPressed: () {
                    setState(() {
                      if (storage.getHistory(index) == widget.historyTask.history) {
                        widget.historyTask.cancelTask();
                      }
                      storage.removeHistory(index);
                    });
                    FlutterToastr.show(localizations.deleteSuccess, context);
                    Navigator.pop(context);
                  },
                  child: Text(localizations.delete)),
            ],
          );
        });
  }
}

class HistoryRecord extends StatefulWidget {
  final HistoryItem history;
  final ProxyServer proxyServer;

  const HistoryRecord({super.key, required this.history, required this.proxyServer});

  @override
  State<StatefulWidget> createState() {
    return _HistoryRecordState();
  }
}

class _HistoryRecordState extends State<HistoryRecord> {
  final GlobalKey<RequestListState> requestStateKey = GlobalKey<RequestListState>();

  ///搜索key
  final GlobalKey<MobileSearchState> searchStateKey = GlobalKey<MobileSearchState>();

  final MultiSelectController multiSelectController = MultiSelectController();

  var searchEnabled = ValueNotifier(false);

  AppLocalizations get localizations => AppLocalizations.of(context)!;

  @override
  void dispose() {
    searchEnabled.dispose();
    multiSelectController.clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
        appBar: PreferredSize(
            preferredSize: const Size.fromHeight(38),
            child: AppBar(
              title: ValueListenableBuilder(
                  valueListenable: searchEnabled,
                  builder: (BuildContext context, bool value, Widget? child) {
                    return value
                        ? MobileSearch(
                            key: searchStateKey,
                            onSearch: (val) => requestStateKey.currentState?.search(val),
                            showSearch: true)
                        : Text(localizations.historyRecordTitle(widget.history.requestLength, widget.history.name),
                            style: const TextStyle(fontSize: 16));
                  }),
              actions: [
                PopupMenuButton(
                    offset: const Offset(0, 30),
                    icon: const Icon(Icons.more_vert_outlined),
                    itemBuilder: (BuildContext context) {
                      return [
                        PopupMenuItem(
                            onTap: () {
                              if (searchEnabled.value) {
                                searchStateKey.currentState?.showSearch();
                                return;
                              }
                              searchEnabled.value = true;
                            },
                            child: IconText(icon: const Icon(Icons.search), text: localizations.search)),
                        PopupMenuItem(
                            onTap: () => export(context),
                            child: IconText(icon: const Icon(Icons.share), text: localizations.viewExport)),
                        PopupMenuItem(
                            onTap: () async {
                              multiSelectController.toggleSelectionMode();
                            },
                            child: IconText(
                                icon: const Icon(Icons.checklist_rtl_outlined), text: localizations.select)),
                        PopupMenuItem(
                            onTap: () async {
                              var requests = requestStateKey.currentState?.currentView();
                              if (requests == null) return;
                              //重发所有请求
                              _repeatAllRequests(requests.toList(), widget.proxyServer,
                                  context: mounted ? context : null);
                            },
                            child: IconText(icon: const Icon(Icons.repeat), text: localizations.repeatAllRequests)),
                      ];
                    }),
              ],
            )),
        body: futureWidget(
          loading: true,
          HistoryStorage.instance.then((storage) => storage.getRequests(widget.history)),
          (data) => RequestListWidget(
            proxyServer: widget.proxyServer,
            list: ListenableList(data),
            key: requestStateKey,
            selectionController: multiSelectController,
          ),
        ));
  }

  //导出har
  Future<void> export(BuildContext context) async {
    var item = widget.history;
    requestStateKey.currentState?.export(context, item.name);
  }
}
