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
import 'package:path_provider/path_provider.dart';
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
import 'package:proxypin/ui/component/history_cache_time.dart';
import 'package:proxypin/ui/component/model/search_model.dart';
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

  const MobileHistory({
    super.key,
    required this.proxyServer,
    required this.container,
    required this.historyTask,
    this.autoOpenHistoryPath,
  });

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

  final TextEditingController _searchController = TextEditingController();
  Timer? _searchDebounce;
  int _searchToken = 0;
  String _searchQuery = '';
  bool _isSearching = false;
  bool _isBusy = false;
  StreamSubscription<({int count, Object? error, HistoryItem? singleItem})>? _importResultSub;
  Map<int, HistorySearchMatch> _searchMatches = {};
  String _lastCompletedQuery = '';
  Set<int> _lastCompletedMatchIds = {};
  int _lastCompletedHistoryCount = -1;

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
      _invalidateSearchCache();
      setState(() {});
    });
    _selectionListener = MultiSelectListener<String>((_) {
      if (mounted) {
        setState(() {});
      }
    });
    selectionController.selectedIds.addListener(_selectionListener);
    HistoryStorage.taskStatusNotifier.addListener(_onTaskStatusChanged);
    _importResultSub = HistoryStorage.onImportCompleted.listen((event) {
      if (!mounted) return;
      if (event.error != null) {
        FlutterToastr.show('${localizations.importFailed} ${_localizeArchiveError(event.error!)}', context);
      } else if (event.count <= 0) {
        FlutterToastr.show(localizations.emptyData, context);
      } else if (event.count == 1 && event.singleItem != null && _storage != null) {
        toRequestsView(event.singleItem!, _storage!);
        FlutterToastr.show(localizations.importSuccess, context);
      } else {
        FlutterToastr.show('${localizations.importSuccess} (${event.count})', context);
      }
    });
    storageInstance.then((storage) {
      _storage = storage;
      storage.addListener(_historyListener);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _openImportedHistoryIfNeeded());
  }

  void _onTaskStatusChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.dispose();
    HistoryStorage.taskStatusNotifier.removeListener(_onTaskStatusChanged);
    _importResultSub?.cancel();
    selectionController.selectedIds.removeListener(_selectionListener);
    selectionController.clear();
    storageInstance.then((storage) => storage.removeListener(_historyListener));
    super.dispose();
  }

  void _invalidateSearchCache() {
    _lastCompletedQuery = '';
    _lastCompletedMatchIds = {};
    _lastCompletedHistoryCount = -1;
  }

  void _onSearchQueryChanged(String value, HistoryStorage storage) {
    _searchDebounce?.cancel();
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      _searchToken++;
      _invalidateSearchCache();
      setState(() {
        _searchQuery = '';
        _isSearching = false;
        _searchMatches = {};
      });
      return;
    }

    setState(() {
      _searchQuery = trimmed;
      _isSearching = true;
    });

    _searchDebounce = Timer(const Duration(milliseconds: 300), () {
      _runHistorySearch(trimmed, storage);
    });
  }

  Future<void> _runHistorySearch(String query, HistoryStorage storage) async {
    final token = ++_searchToken;
    final matches = <int, HistorySearchMatch>{};
    final histories = List<HistoryItem>.from(storage.histories);

    // 若新查询以最近一次已完成查询为前缀且历史总数未变，仅缩小扫描已命中的候选记录
    final canNarrow =
        _lastCompletedQuery.isNotEmpty &&
        histories.length == _lastCompletedHistoryCount &&
        query.toLowerCase().startsWith(_lastCompletedQuery.toLowerCase());

    final candidates = <HistoryItem>[];
    for (int i = histories.length - 1; i >= 0; i--) {
      final item = histories[i];
      if (canNarrow && !_lastCompletedMatchIds.contains(item.stableId)) {
        continue;
      }
      candidates.add(item);
    }

    final uiTimer = Stopwatch()..start();
    bool hasPendingUiUpdate = false;

    for (int offset = 0; offset < candidates.length; offset += HistoryStorage.searchBatchSize) {
      if (token != _searchToken || !mounted) return;
      final end = (offset + HistoryStorage.searchBatchSize) > candidates.length
          ? candidates.length
          : (offset + HistoryStorage.searchBatchSize);
      final batch = candidates.sublist(offset, end);

      final batchMatches = await storage.searchHistoriesBatch(batch, query);
      if (token != _searchToken || !mounted) return;

      if (batchMatches.isNotEmpty) {
        for (final match in batchMatches) {
          matches[match.history.stableId] = match;
        }
        hasPendingUiUpdate = true;
      }

      if (hasPendingUiUpdate && uiTimer.elapsedMilliseconds >= 120) {
        uiTimer.reset();
        hasPendingUiUpdate = false;
        setState(() {
          _searchMatches = Map<int, HistorySearchMatch>.from(matches);
        });
      }
    }

    if (token == _searchToken && mounted) {
      _lastCompletedQuery = query;
      _lastCompletedMatchIds = matches.keys.toSet();
      _lastCompletedHistoryCount = histories.length;
      setState(() {
        _searchMatches = matches;
        _isSearching = false;
      });
    }
  }

  String _formatMatchBadge(HistorySearchMatch match) {
    if (match.matchCount <= 0) {
      return localizations.historyNameMatch;
    }
    final countText = localizations.historyMatchCount(match.matchCount);
    final locLabel = switch (match.matchLocation) {
      HistoryMatchLocation.url => localizations.historyMatchUrl,
      HistoryMatchLocation.body => localizations.historyMatchBody,
      HistoryMatchLocation.header => localizations.historyMatchHeader,
      HistoryMatchLocation.name => localizations.name,
      null => null,
    };
    return locLabel == null ? countText : '$countText · $locLabel';
  }

  String _localizeArchiveError(Object error) {
    if (error is HistoryArchiveException) {
      return switch (error.code) {
        HistoryArchiveErrorCode.exportTooLarge => localizations.historyExportTooLarge,
        HistoryArchiveErrorCode.archiveTooLarge => localizations.historyImportTooLarge,
        HistoryArchiveErrorCode.tooManyEntries => localizations.historyImportTooManyEntries,
        HistoryArchiveErrorCode.invalidArchive ||
        HistoryArchiveErrorCode.invalidHar => localizations.historyImportInvalidArchive,
      };
    }
    return '$error';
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
        final isFiltering = _searchQuery.isNotEmpty;
        //当前可见 id（最新在前），全选以可见项为准，不包含未保存会话 banner
        final visibleIndices = <int>[];
        for (int i = histories.length - 1; i >= 0; i--) {
          final entry = histories.elementAt(i);
          if (isFiltering && !_searchMatches.containsKey(entry.stableId)) {
            continue;
          }
          visibleIndices.add(i);
        }
        final visibleIds = [for (final i in visibleIndices) histories.elementAt(i).stableId.toString()];

        List<Widget> children = [];

        if (widget.container.isNotEmpty == true &&
            !_sessionSaved &&
            widget.historyTask.history == null &&
            !selectionMode &&
            !isFiltering) {
          //当前会话未保存，是否保存当前会话
          children.add(buildSaveSession(storage));
        }

        for (final i in visibleIndices) {
          var entry = histories.elementAt(i);
          children.add(buildItem(storage, i, entry, searchMatch: isFiltering ? _searchMatches[entry.stableId] : null));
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
                  onPressed: () => import(storage),
                  icon: const Icon(Icons.input, size: 18),
                  tooltip: localizations.import,
                ),
                const SizedBox(width: 3),
                HistoryCacheTime(
                  configuration,
                  onSelected: (val) {
                    if (val == 0) {
                      widget.container.removeListener(widget.historyTask);
                    } else {
                      widget.container.addListener(widget.historyTask);
                    }
                  },
                ),
                const SizedBox(width: 5),
              ],
            ),
            body: Column(
              children: [
                if (selectionMode)
                  SelectionActionBar(
                    selectionController: selectionController,
                    onExport: exportSelectedHistories,
                    onDelete: deleteSelectedHistories,
                    onSelectAll: () => selectionController.toggleSelectAll(visibleIds),
                    visibleCount: () => visibleIds.length,
                  )
                else
                  _buildSearchBar(storage),
                ..._buildTaskProgressWidgets(HistoryStorage.taskStatusNotifier.value),
                Expanded(
                  child: children.isEmpty
                      ? Center(child: Text(_emptyStateText(HistoryStorage.taskStatusNotifier.value)))
                      : ListView.separated(
                          itemCount: children.length,
                          itemBuilder: (context, index) => children[index],
                          separatorBuilder: (_, index) => const Divider(thickness: 0.3, height: 0),
                        ),
                ),
              ],
            ),
          ),
        );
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
      onTap: () {},
    );
  }

  Widget _buildSearchBar(HistoryStorage storage) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
      child: SizedBox(
        height: 38,
        child: TextField(
          controller: _searchController,
          textInputAction: TextInputAction.search,
          onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
          onChanged: (val) => _onSearchQueryChanged(val, storage),
          style: const TextStyle(fontSize: 13.5),
          decoration: InputDecoration(
            isDense: true,
            hintText: localizations.historySearchHint,
            hintStyle: TextStyle(fontSize: 12.5, color: theme.hintColor),
            prefixIcon: Icon(Icons.search, size: 18, color: _searchQuery.isNotEmpty ? theme.colorScheme.primary : null),
            prefixIconConstraints: const BoxConstraints(minWidth: 36, minHeight: 36),
            suffixIcon: _searchController.text.isEmpty
                ? null
                : IconButton(
                    icon: const Icon(Icons.clear, size: 16),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                    onPressed: () {
                      _searchController.clear();
                      _onSearchQueryChanged('', storage);
                    },
                  ),
            contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: BorderSide(color: theme.dividerColor),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: BorderSide(color: theme.dividerColor.withValues(alpha: 0.6)),
            ),
          ),
        ),
      ),
    );
  }

  Future<bool> _hasZipMagicHeader(File file) async {
    final header = <int>[];
    await for (final chunk in file.openRead(0, 4)) {
      header.addAll(chunk);
      if (header.length >= 4) break;
    }
    return header.length >= 4 && header[0] == 0x50 && header[1] == 0x4B && header[2] == 0x03 && header[3] == 0x04;
  }

  Future<({File file, bool isTemp})> _materializePickedFile(PlatformFile picked) async {
    final directPath = picked.path;
    if (directPath != null && directPath.isNotEmpty) {
      final f = File(directPath);
      if (await f.exists()) {
        final len = await f.length();
        if (len > HistoryStorage.maxImportArchiveBytes) {
          throw HistoryArchiveException(
            HistoryArchiveErrorCode.archiveTooLarge,
            'Selected file exceeds import limit ($len bytes)',
          );
        }
        return (file: f, isTemp: false);
      }
    }

    final length = picked.lengthSync();
    if (length != null && length > HistoryStorage.maxImportArchiveBytes) {
      throw HistoryArchiveException(
        HistoryArchiveErrorCode.archiveTooLarge,
        'Selected file exceeds import limit ($length bytes)',
      );
    }

    final tempDir = await getTemporaryDirectory();
    final safeName = picked.name.replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '_');
    final tempFile = File(
      '${tempDir.path}${Platform.pathSeparator}import_${DateTime.now().microsecondsSinceEpoch}_$safeName',
    );
    final sink = tempFile.openWrite();
    int written = 0;
    try {
      await for (final chunk in picked.readAsByteStream()) {
        written += chunk.length;
        if (written > HistoryStorage.maxImportArchiveBytes) {
          throw HistoryArchiveException(
            HistoryArchiveErrorCode.archiveTooLarge,
            'Selected file exceeds import limit ($written bytes)',
          );
        }
        sink.add(chunk);
      }
      await sink.flush();
    } catch (_) {
      await sink.close();
      try {
        if (await tempFile.exists()) await tempFile.delete();
      } catch (_) {}
      rethrow;
    }
    await sink.close();
    return (file: tempFile, isTemp: true);
  }

  List<Widget> _buildTaskProgressWidgets(HistoryTaskStatus? taskStatus) {
    final isBusy = _isBusy || taskStatus != null;
    if (!_isSearching && !isBusy) {
      return const [];
    }
    final statusLabel = _taskStatusLabel(taskStatus);
    return [
      LinearProgressIndicator(value: _isSearching ? null : taskStatus?.progress, minHeight: 2.5),
      if (statusLabel != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(statusLabel, style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.primary)),
              ),
            ],
          ),
        ),
    ];
  }

  String? _taskStatusLabel(HistoryTaskStatus? taskStatus) {
    if (taskStatus == null) return null;
    if (taskStatus.isImport) {
      return taskStatus.total > 0
          ? localizations.historyImportingProgress(taskStatus.processed, taskStatus.total)
          : '${localizations.import}...';
    }
    return taskStatus.total > 0
        ? localizations.historyExportingProgress(taskStatus.processed, taskStatus.total)
        : '${localizations.export}...';
  }

  String _emptyStateText(HistoryTaskStatus? taskStatus) {
    if (taskStatus != null && taskStatus.isImport) {
      return _taskStatusLabel(taskStatus) ?? '${localizations.import}...';
    }
    if (_isSearching) {
      return '${localizations.search}...';
    }
    return localizations.emptyData;
  }

  //导入 har 或多条历史打包的 zip（全程基于本地文件路径流式处理，避免整包读入内存）
  Future<void> import(HistoryStorage storage) async {
    if (_isBusy || HistoryStorage.isTaskRunning) return;
    final files = await FilePicker.pickFiles(type: FileType.any);
    if (files.isEmpty || !mounted) {
      return;
    }

    setState(() => _isBusy = true);

    try {
      final imported = <HistoryItem>[];
      for (final file in files) {
        final materialized = await _materializePickedFile(file);
        try {
          final isZip = file.name.toLowerCase().endsWith('.zip') || await _hasZipMagicHeader(materialized.file);
          if (isZip) {
            imported.addAll(await storage.importArchiveFile(materialized.file.path));
          } else {
            imported.add(await storage.importHarFile(materialized.file.path));
          }
        } finally {
          if (materialized.isTemp) {
            try {
              if (await materialized.file.exists()) {
                await materialized.file.delete();
              }
            } catch (_) {}
          }
        }
      }

      if (imported.isNotEmpty && _searchQuery.isNotEmpty && mounted) {
        _invalidateSearchCache();
        _runHistorySearch(_searchQuery, storage);
      }

      HistoryStorage.notifyImportCompleted(
        count: imported.length,
        singleItem: imported.length == 1 ? imported.first : null,
      );
    } catch (e, t) {
      logger.e("导入失败", error: e, stackTrace: t);
      HistoryStorage.notifyImportCompleted(count: 0, error: e);
    } finally {
      if (mounted) {
        setState(() => _isBusy = false);
      }
    }
  }

  int selectIndex = -1;

  //构建历史记录
  Widget buildItem(HistoryStorage storage, int index, HistoryItem item, {HistorySearchMatch? searchMatch}) {
    final id = item.stableId.toString();
    final selectionMode = selectionController.isSelectionMode;
    final theme = Theme.of(context);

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
          PopupMenuItem(child: Text(localizations.select), onTap: () => selectionController.selectOnly(id)),
          PopupMenuItem(child: Text(localizations.rename), onTap: () => renameHistory(storage, item)),
          PopupMenuItem(
            child: Text(localizations.share),
            onTap: () => export(storage, item, offset: detail.globalPosition),
          ),
        ];

        if (QuickShareService.isRemoteConnected(widget.proxyServer) && item.requestLength > 0) {
          menuItems.addAll([
            PopupMenuItem(
              child: Text('${localizations.send} ${localizations.remoteDevice}'),
              onTap: () => sendToRemote(storage, item),
            ),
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
            },
          ),
          const PopupMenuDivider(height: 0.3),
          PopupMenuItem(child: Text(localizations.delete), onTap: () => deleteHistory(storage, index)),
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
                selectionController.contains(id) ? Icons.check_box_outlined : Icons.check_box_outline_blank_outlined,
                size: 20,
                color: selectionController.contains(id) ? Theme.of(context).colorScheme.primary : null,
              )
            : null,
        title: Text(item.name),
        subtitle: searchMatch == null
            ? Text(localizations.historySubtitle(item.requestLength, item.size))
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(localizations.historySubtitle(item.requestLength, item.size)),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.primary.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          _formatMatchBadge(searchMatch),
                          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: theme.colorScheme.primary),
                        ),
                      ),
                      if (searchMatch.sampleUrl != null && searchMatch.sampleUrl!.isNotEmpty) ...[
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            searchMatch.sampleUrl!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11, color: theme.hintColor),
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
        onTap: () {
          if (selectionMode) {
            selectionController.toggle(id);
            return;
          }
          final forwardKeyword = (_searchQuery.isNotEmpty && (searchMatch == null || searchMatch.matchCount > 0))
              ? _searchQuery
              : null;
          toRequestsView(item, storage, initialSearchKeyword: forwardKeyword);
        },
      ),
    );
  }

  void toRequestsView(HistoryItem item, HistoryStorage storage, {String? initialSearchKeyword}) {
    Navigator.of(context)
        .push(
          MaterialPageRoute(
            builder: (BuildContext context) => HistoryRecord(
              history: item,
              proxyServer: widget.proxyServer,
              initialSearchKeyword: initialSearchKeyword,
            ),
          ),
        )
        .then((value) async {
          if (item != widget.historyTask.history &&
              item.requests != null &&
              item.requestLength != item.requests?.length) {
            await storage.flushRequests(item, item.requests!);
            setState(() {});
          }
          Future.delayed(const Duration(seconds: 60), () => item.requests = null);
        });
  }

  Future<void> _cleanStaleExportTempFiles(Directory tempDir) async {
    try {
      final cutoff = DateTime.now().subtract(const Duration(minutes: 30));
      await for (final entity in tempDir.list(followLinks: false)) {
        if (entity is! File) continue;
        final baseName = entity.uri.pathSegments.isEmpty ? '' : entity.uri.pathSegments.last;
        if (!baseName.startsWith('ProxyPin_') || (!baseName.endsWith('.zip') && !baseName.endsWith('.har'))) {
          continue;
        }
        final stat = await entity.stat();
        if (stat.modified.isBefore(cutoff)) {
          await entity.delete();
        }
      }
    } catch (_) {}
  }

  Future<void> _shareExportedFile(File file, {required String mimeType, required String fileName}) async {
    Rect? shareOrigin;
    if (await Platforms.isIpad() && mounted) {
      final box = context.findRenderObject() as RenderBox?;
      shareOrigin = box != null && box.hasSize
          ? Rect.fromCenter(center: box.localToGlobal(box.size.center(Offset.zero)), width: 1, height: 1)
          : const Rect.fromLTWH(0, 0, 1, 1);
    }
    final xFile = XFile(file.path, mimeType: mimeType, name: fileName);
    await SharePlus.instance.share(ShareParams(files: [xFile], sharePositionOrigin: shareOrigin));
  }

  //批量导出选中的历史记录（单条导出 .har，多条打包为 .zip 支持原样重新导入）
  Future<void> exportSelectedHistories() async {
    if (_isBusy || HistoryStorage.isTaskRunning) return;
    final selectedIds = selectionController.selectedIds.map(int.parse).toSet();
    if (selectedIds.isEmpty) {
      return;
    }

    final storage = await storageInstance;
    final targets = pickHistoriesByIds(storage.histories, selectedIds);
    if (targets.isEmpty || !mounted) {
      return;
    }

    final mode = await showModalBottomSheet<String>(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(12))),
      builder: (ctx) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.save_alt_outlined),
                title: Text(localizations.save),
                subtitle: Text(
                  targets.length == 1
                      ? '${targets.first.name}.har'
                      : localizations.historyZipExportSubtitle(targets.length),
                ),
                onTap: () => Navigator.pop(ctx, 'save'),
              ),
              ListTile(
                leading: const Icon(Icons.share_outlined),
                title: Text(localizations.share),
                subtitle: Text(
                  targets.length == 1
                      ? '${targets.first.name}.har'
                      : localizations.historyZipExportSubtitle(targets.length),
                ),
                onTap: () => Navigator.pop(ctx, 'share'),
              ),
            ],
          ),
        );
      },
    );

    if (mode == null || !mounted) return;

    setState(() => _isBusy = true);

    File? tempFile;
    try {
      final tempDir = await getTemporaryDirectory();
      await _cleanStaleExportTempFiles(tempDir);
      late final String fileName;
      late final String mimeType;

      if (targets.length == 1) {
        final item = targets.first;
        fileName = '${item.name.contains("ProxyPin") ? '' : 'ProxyPin_'}${item.name}.har'.replaceAll(
          RegExp(r'[\\/:*?"<>|\s]+'),
          '_',
        );
        mimeType = 'application/octet-stream';
        tempFile = await storage.exportHistoryHarToFile(item, '${tempDir.path}${Platform.pathSeparator}$fileName');
      } else {
        final stamp = formatDate(DateTime.now(), [yyyy, '-', mm, '-', dd, '_', HH, '-', nn, '-', ss]);
        fileName = 'ProxyPin_Histories_$stamp.zip';
        mimeType = 'application/zip';
        tempFile = await storage.exportHistoriesZipToFile(targets, '${tempDir.path}${Platform.pathSeparator}$fileName');
      }

      if (!mounted) {
        try {
          if (await tempFile.exists()) await tempFile.delete();
        } catch (_) {}
        return;
      }
      setState(() => _isBusy = false);

      if (mode == 'save') {
        final exportTitle = localizations.export;
        if (Platforms.isDesktop()) {
          final savedPath = await Platforms.saveFileAdaptive(dialogTitle: exportTitle, fileName: fileName);
          if (savedPath != null) {
            await tempFile.copy(savedPath);
            if (mounted) {
              selectionController.clear();
              FlutterToastr.show(localizations.exportSuccess, context);
            }
          }
          try {
            if (await tempFile.exists()) await tempFile.delete();
          } catch (_) {}
        } else {
          final fileLength = await tempFile.length();
          if (fileLength > HistoryStorage.maxDirectSaveBytes) {
            // 移动端超大文件绕过 FilePicker.saveFile(bytes:) 内存通道限制，改为基于路径的 Share 面板
            if (mounted) {
              FlutterToastr.show(localizations.historyExportShareFallback, context, duration: 3);
            }
            await _shareExportedFile(tempFile, mimeType: mimeType, fileName: fileName);
            if (mounted) {
              selectionController.clear();
            }
          } else {
            final bytes = await tempFile.readAsBytes();
            final savedPath = await FilePicker.saveFile(
              dialogTitle: exportTitle,
              fileName: fileName,
              bytes: bytes,
            );
            if (savedPath != null && mounted) {
              selectionController.clear();
              FlutterToastr.show(localizations.exportSuccess, context);
            }
            try {
              if (await tempFile.exists()) await tempFile.delete();
            } catch (_) {}
          }
        }
      } else {
        await _shareExportedFile(tempFile, mimeType: mimeType, fileName: fileName);
        if (mounted) {
          selectionController.clear();
        }
      }
    } catch (e, t) {
      logger.e('批量导出历史记录失败', error: e, stackTrace: t);
      if (tempFile != null) {
        try {
          if (await tempFile.exists()) await tempFile.delete();
        } catch (_) {}
      }
      if (mounted) {
        FlutterToastr.show('${localizations.fail} ${_localizeArchiveError(e)}', context);
      }
    } finally {
      if (mounted) {
        setState(() => _isBusy = false);
      }
    }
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
                    _invalidateSearchCache();
                    storage.refresh();
                  });
                  if (_searchQuery.isNotEmpty) {
                    _runHistorySearch(_searchQuery, storage);
                  }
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
  final String? initialSearchKeyword;

  const HistoryRecord({super.key, required this.history, required this.proxyServer, this.initialSearchKeyword});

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

  late final ValueNotifier<bool> searchEnabled;
  late final Future<List<HttpRequest>> _requestsFuture;
  bool _initialSearchApplied = false;

  AppLocalizations get localizations => AppLocalizations.of(context)!;

  @override
  void initState() {
    super.initState();
    searchEnabled = ValueNotifier(widget.initialSearchKeyword?.trim().isNotEmpty == true);
    _requestsFuture = HistoryStorage.instance.then((storage) => storage.getRequests(widget.history));
  }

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
                            showSearch: true,
                            initialKeyword: widget.initialSearchKeyword)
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
          _requestsFuture,
          (data) {
            if (!_initialSearchApplied && widget.initialSearchKeyword?.trim().isNotEmpty == true) {
              _initialSearchApplied = true;
              WidgetsBinding.instance.addPostFrameCallback((_) {
                final model = SearchModel(widget.initialSearchKeyword!.trim());
                model.searchOptions = {
                  Option.url,
                  Option.method,
                  Option.responseContentType,
                  Option.requestHeader,
                  Option.requestBody,
                  Option.responseHeader,
                  Option.responseBody,
                };
                requestStateKey.currentState?.search(model);
              });
            }
            return RequestListWidget(
              proxyServer: widget.proxyServer,
              list: ListenableList(data),
              key: requestStateKey,
              selectionController: multiSelectController,
            );
          },
        ));
  }

  //导出har
  Future<void> export(BuildContext context) async {
    var item = widget.history;
    requestStateKey.currentState?.export(context, item.name);
  }
}
