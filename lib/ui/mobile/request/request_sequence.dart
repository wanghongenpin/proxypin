import 'dart:collection';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_toastr/flutter_toastr.dart';
import 'package:get/get.dart';
import 'package:proxypin/l10n/app_localizations.dart';
import 'package:proxypin/network/bin/server.dart';
import 'package:proxypin/network/http/http.dart';
import 'package:proxypin/network/http/http_client.dart';
import 'package:proxypin/ui/component/multi_select_controller.dart';
import 'package:proxypin/ui/component/selection_action_bar.dart';
import 'package:proxypin/ui/component/utils.dart';
import 'package:proxypin/ui/desktop/request/request.dart';
import 'package:proxypin/ui/mobile/request/request.dart';
import 'package:proxypin/utils/export_request.dart';
import 'package:proxypin/utils/keyword_highlight.dart';
import 'package:proxypin/utils/listenable_list.dart';

import '../../../network/channel/host_port.dart' show ProxyInfo;
import '../../../utils/lang.dart';
import '../../component/model/search_model.dart';

///请求序列 列表
///@author wanghongen
class RequestSequence extends StatefulWidget {
  final ListenableList<HttpRequest> container;
  final ProxyServer proxyServer;
  final bool displayDomain;
  final bool? sortDesc;
  final Function(List<HttpRequest>)? onRemove;
  final MultiSelectController selectionController;

  const RequestSequence(
      {super.key,
      required this.container,
      required this.proxyServer,
      this.displayDomain = true,
      this.onRemove,
      this.sortDesc,
      required this.selectionController});

  @override
  State<StatefulWidget> createState() {
    return RequestSequenceState();
  }
}

class RequestSequenceState extends State<RequestSequence> with AutomaticKeepAliveClientMixin {
  late final MultiSelectListener<String> selectionListener;

  ///显示的请求列表 最新的在前面
  Queue<HttpRequest> view = Queue();
  bool changing = false;

  ///请求id对应的响应刷新回调
  final Map<String, VoidCallback> responseCallbacks = {};

  bool sortDesc = true;

  //搜索的内容
  SearchModel? searchModel;
  Map<String, int> _origIndexMap = {};

  //关键词高亮监听
  late VoidCallback highlightListener;

  MultiSelectController get selectionController => widget.selectionController;

  AppLocalizations get localizations => AppLocalizations.of(context)!;

  @override
  void initState() {
    super.initState();
    sortDesc = widget.sortDesc ?? true;
    view.addAll(widget.container.source.reversed);
    selectionListener = MultiSelectListener((items) {
      if (!mounted) {
        return;
      }
      setState(() {});
    });

    widget.selectionController.selectedIds.addListener(selectionListener);
    highlightListener = () {
      //回调时机在高亮设置页面dispose之后。所以需要在下一帧刷新，否则会报错
      WidgetsBinding.instance.addPostFrameCallback((timeStamp) {
        if (mounted) setState(() {});
      });
    };
    KeywordHighlights.addListener(highlightListener);
  }

  @override
  void dispose() {
    widget.selectionController.selectedIds.removeListener(selectionListener);
    KeywordHighlights.removeListener(highlightListener);
    super.dispose();
  }

  ///添加请求
  void add(HttpRequest request) {
    ///过滤
    if (searchModel?.isNotEmpty == true && !searchModel!.filter(request, request.response)) {
      return;
    }

    if (sortDesc) {
      view.addFirst(request);
    } else {
      view.addLast(request);
    }

    changeState();
  }

  ///添加响应
  void addResponse(HttpResponse response) {
    final callback = responseCallbacks.remove(response.request?.requestId);
    callback?.call();

    if (searchModel == null || searchModel!.isEmpty || response.request == null) {
      return;
    }

    //搜索视图
    if (searchModel?.filter(response.request!, response) == true && callback == null) {
      if (!view.contains(response.request)) {
        if (sortDesc) {
          view.addFirst(response.request!);
        } else {
          view.addLast(response.request!);
        }
        changeState();
      }
    }
  }

  void clean() {
    widget.selectionController.clear();
    setState(() {
      view.clear();
      responseCallbacks.clear();

      view.addAll(widget.container.source.reversed);
    });
  }

  void remove(List<HttpRequest> list) {
    final removedRequestIds = list.map((request) => request.requestId).toList();
    setState(() {
      view.removeWhere((element) => list.contains(element));
      for (final requestId in removedRequestIds) {
        responseCallbacks.remove(requestId);
      }
    });
    selectionController.prune(view.map((request) => request.requestId));
  }

  ///过滤 (preserves original chronological order, issue #843)
  void search(SearchModel searchModel) {
    this.searchModel = searchModel;
    final source = sortDesc ? widget.container.source.reversed : widget.container.source;
    _origIndexMap = {
      for (int i = 0; i < widget.container.source.length; i++) widget.container.source[i].requestId: i + 1,
    };
    if (searchModel.isEmpty) {
      view = Queue.of(source);
    } else {
      view = Queue.of(source.where((it) => searchModel.filter(it, it.response)));
    }
    selectionController.prune(view.map((request) => request.requestId));
    changeState();
  }

  void refreshAll() {
    if (!mounted) return;
    setState(() {});
  }

  Iterable<HttpRequest> currentView() {
    return view;
  }

  void deleteSelected() {
    final selected = selectedRequests();
    if (selected.isEmpty) {
      return;
    }
    showConfirmDialog(context, content: '${localizations.delete} ${selected.length} ${localizations.request}?',
        onConfirm: () {
      final removedRequestIds = selected.map((request) => request.requestId).toSet();
      setState(() {
        view.removeWhere((request) => removedRequestIds.contains(request.requestId));
        responseCallbacks.removeWhere((requestId, _) => removedRequestIds.contains(requestId));
        selectionController.clear();
        widget.onRemove?.call(selected);
      });

      if (mounted) {
        FlutterToastr.show(localizations.deleteSuccess, context);
      }
    });
  }

  List<HttpRequest> selectedRequests() {
    final selectedIds = selectionController.selectedIds.toSet();
    if (selectedIds.isEmpty) {
      return [];
    }

    return view.where((request) => selectedIds.contains(request.requestId)).toList();
  }

  ///全选/取消全选当前视图（含搜索过滤结果）
  void toggleSelectAll() {
    selectionController.toggleSelectAll(view.map((request) => request.requestId));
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
  Widget build(BuildContext context) {
    super.build(context);

    return Obx(() {
      final selectionMode = selectionController.isSelectionMode;

      return Column(children: [
        if (selectionMode)
          SelectionActionBar(
              selectionController: selectionController,
              onRepeat: repeatSelected,
              onExport: exportSelected,
              onDelete: deleteSelected,
              onSelectAll: toggleSelectAll,
              visibleCount: () => view.length),
        Expanded(
            child: Scrollbar(
                controller: PrimaryScrollController.maybeOf(context),
                child: ListView.separated(
                    controller: PrimaryScrollController.maybeOf(context),
                    padding: const EdgeInsets.only(bottom: 76),
                    scrollCacheExtent: ScrollCacheExtent.viewport(2.0),
                    separatorBuilder: (context, index) =>
                        Divider(thickness: 0.2, height: 0, color: Theme.of(context).dividerColor),
                    itemCount: view.length,
                    itemBuilder: (context, index) {
                      // 安全边界检查：防止 view 数据变化时索引越界
                      if (index >= view.length) {
                        return const SizedBox.shrink();
                      }
                      final request = view.elementAt(index);
                      final requestId = request.requestId;
                      // Keep original sequence index even when search filter is active (#843)
                      final origIdx = searchModel?.isNotEmpty == true ? (_origIndexMap[requestId] ?? -1) : -1;
                      final displayIndex = origIdx >= 0 ? origIdx : (sortDesc ? view.length - index : index + 1);

                      final row = RequestRow(
                          key: ValueKey('row_$requestId'),
                          index: displayIndex,
                          request: request,
                          proxyServer: widget.proxyServer,
                          displayDomain: widget.displayDomain,
                          selectionController: selectionController,
                          selectionHandlers: RequestSelectionHandlers(
                              onDeleteSelected: deleteSelected,
                              onExportSelected: exportSelected,
                              onRepeatSelected: repeatSelected),
                          onMount: (callback) => responseCallbacks[requestId] = callback,
                          onUnmount: () => responseCallbacks.remove(requestId),
                          onRemove: (item) {
                            setState(() {
                              view.remove(item);
                              responseCallbacks.remove(requestId);
                            });
                            selectionController.remove(item.requestId);
                            widget.onRemove?.call([item]);
                          });

                      // Swipe left or right to delete immediately
                      return Dismissible(
                        key: ValueKey('dismiss_$requestId'),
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
                            view.remove(request);
                            responseCallbacks.remove(requestId);
                          });
                          selectionController.remove(requestId);
                          widget.onRemove?.call([request]);
                        },
                        child: row,
                      );
                    })))
      ]);
    });
  }

  void scrollToTop() {
    PrimaryScrollController.maybeOf(context)
        ?.animateTo(0, duration: const Duration(milliseconds: 300), curve: Curves.ease);
  }

  ///排序
  void sort(bool desc) {
    if (sortDesc == desc) {
      return;
    }

    sortDesc = desc;
    setState(() {
      view = Queue.of(view.toList().reversed);
    });
  }

  void exportSelected() {
    final selected = selectedRequests();
    if (selected.isEmpty) {
      return;
    }

    final folderName = 'proxypin_export_${DateTime.now().dateFormat()}';
    showExportDialog(context, selected, folderName, onExportSuccess: () {
      selectionController.clear();
    });
  }

  void repeatSelected() {
    final selected = selectedRequests();
    if (selected.isEmpty) {
      return;
    }

    _repeatRequests(selected);
  }

  Future<void> _repeatRequests(List<HttpRequest> requests) async {
    final proxyServer = widget.proxyServer;
    selectionController.clear();
    for (final request in requests) {
      final httpRequest = request.copy(uri: request.requestUrl);
      final proxyInfo = proxyServer.isRunning ? ProxyInfo.of('127.0.0.1', proxyServer.port) : null;
      try {
        await HttpClients.proxyRequest(httpRequest, proxyInfo: proxyInfo, timeout: const Duration(seconds: 3));
        if (mounted) {
          FlutterToastr.show(localizations.reSendRequest, rootNavigator: true, context);
        }
      } catch (e) {
        if (mounted) {
          FlutterToastr.show('${localizations.fail} $e', rootNavigator: true, context);
        }
      }
    }
  }
}
