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
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:date_format/date_format.dart';
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:proxypin/network/bin/configuration.dart';
import 'package:proxypin/network/http/http.dart';
import 'package:proxypin/network/util/logger.dart';
import 'package:proxypin/storage/path.dart';
import 'package:proxypin/ui/configuration.dart';
import 'package:proxypin/utils/files.dart';
import 'package:proxypin/utils/har.dart';
import 'package:proxypin/utils/listenable_list.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

///历史存储
///@Author WangHongEn
class HistoryStorage {
  static HistoryStorage? _instance;
  final File _storageFile;
  static final StreamController<HistoryItem> _remoteImportedController = StreamController<HistoryItem>.broadcast();

  /// 跨页面共享的后台导入/导出实时进度状态（离开 History 页面再返回时仍可看到当前进度）
  static final ValueNotifier<HistoryTaskStatus?> taskStatusNotifier = ValueNotifier<HistoryTaskStatus?>(null);

  static final StreamController<({int count, Object? error, HistoryItem? singleItem})> _importResultController =
      StreamController<({int count, Object? error, HistoryItem? singleItem})>.broadcast();

  static Stream<({int count, Object? error, HistoryItem? singleItem})> get onImportCompleted =>
      _importResultController.stream;

  static bool get isTaskRunning => taskStatusNotifier.value != null;

  static void notifyImportCompleted({required int count, Object? error, HistoryItem? singleItem}) {
    _importResultController.add((count: count, error: error, singleItem: singleItem));
  }

  HistoryStorage._internal(this._storageFile);

  static final ListenableList<HistoryItem> _histories = ListenableList();

  ///单例
  static Future<HistoryStorage> get instance async {
    if (_instance == null) {
      var file = await Paths.getPath("histories.json");
      _instance = HistoryStorage._internal(file);
      await _instance!._init();
    }
    return _instance!;
  }

  //初始化
  Future<void> _init() async {
    if (await _storageFile.exists()) {
      var content = await _storageFile.readAsString();
      if (content.trim().isEmpty) {
        return;
      }
      try {
        var list = jsonDecode(content) as List<dynamic>;
        for (var entry in list) {
          _histories.add(HistoryItem.formJson(entry));
        }
      } catch (e) {
        logger.e("历史记录解析错误", error: e);
      }
    }
  }

  static Future<String> _homePath() async {
    final home = await getApplicationSupportDirectory();
    return '${home.path}${Platform.pathSeparator}history';
  }

  /// 获取历史记录
  List<HistoryItem> get histories {
    return _histories.source;
  }

  static Stream<HistoryItem> get onRemoteImported => _remoteImportedController.stream;

  static const String remoteHistoryPrefix = '[Remote] ';

  /// 单次批量导出允许的原始历史文件总大小上限（300MB）
  static const int maxExportBatchBytes = 300 * 1024 * 1024;

  /// 移动端通过 FilePicker.saveFile(bytes:) 直接保存时的安全内存上限（48MB）
  static const int maxDirectSaveBytes = 48 * 1024 * 1024;

  /// 单次导入（ZIP / HAR）允许的压缩包及解压后总大小上限（320MB，为 300MB 原始数据留出 HAR 头部与 manifest 余量）
  static const int maxImportArchiveBytes = 320 * 1024 * 1024;

  /// 单个 HAR 文件流式导入允许的大小上限（与归档上限对齐，保证导出的大会话均可原样导回）
  static const int maxSingleHarBytes = maxImportArchiveBytes;

  /// 单次批量导出/导入 ZIP 允许的最大历史记录条数
  static const int maxImportEntries = 1000;

  /// 后台 Isolate 批量搜索每批处理的文件数
  static const int searchBatchSize = 10;

  void addListener(ListenerListEvent<HistoryItem> listener) {
    _histories.addListener(listener);
  }

  void removeListener(ListenerListEvent<HistoryItem> listener) {
    _histories.removeListener(listener);
  }

  ///打开文件
  static Future<File> openFile(String name) async {
    final homePath = await _homePath();
    var file = File('$homePath${Platform.pathSeparator}$name');
    return file.create(recursive: true);
  }

  /// 添加历史记录
  Future<HistoryItem> addHistory(String name, File file, int requestLength, {DateTime? createTime}) async {
    var historyItem = HistoryItem(name, file.path, requestLength, await file.length(), createTime: createTime);
    _histories.add(historyItem);
    refresh();
    return historyItem;
  }

  /// 批量添加历史记录：仅在末尾统一写入一次 histories.json，避免大批量导入时重复序列化落盘。
  Future<List<HistoryItem>> addHistoriesBatch(
    List<({String name, File file, int requestLength, DateTime? createTime})> entries,
  ) async {
    if (entries.isEmpty) return const <HistoryItem>[];
    final added = <HistoryItem>[];
    for (final entry in entries) {
      final size = await entry.file.length();
      final item = HistoryItem(entry.name, entry.file.path, entry.requestLength, size, createTime: entry.createTime);
      _histories.add(item);
      added.add(item);
    }
    await refresh();
    return added;
  }

  int getIndex(HistoryItem item) {
    return _histories.indexOf(item);
  }

  //更新
  Future<void> updateHistory(int index, HistoryItem item) async {
    _histories.update(index, item);
    refresh();
  }

  //获取
  HistoryItem getHistory(int index) {
    return _histories.source[index];
  }

  Future<void> refresh() async {
    await _storageFile.writeAsString(jsonEncode(_histories.source));
  }

  ///删除
  Future<void> removeHistory(int index) async {
    var history = _histories.removeAt(index);
    logger.i('删除历史记录 $history');
    await _deleteHistoryFile(history);
    await refresh();
  }

  /// 按 stableId 批量删除历史记录，返回实际删除条数。
  ///
  /// 列表只触发一次 onBatchRemove；单个文件删除失败不中断整批，最后统一刷新 histories.json。
  /// 调用方须在弹确认框等异步操作前用 stableId 锁定目标，删除导致的索引漂移不会影响结果。
  Future<int> removeHistories(Set<int> stableIds) async {
    if (stableIds.isEmpty) {
      return 0;
    }
    final targets = pickHistoriesByIds(_histories.source, stableIds);
    if (targets.isEmpty) {
      return 0;
    }
    final targetSet = targets.toSet();
    _histories.removeWhere(targetSet.contains);
    for (final history in targets) {
      logger.i('删除历史记录 $history');
      await _deleteHistoryFile(history);
    }
    await refresh();
    return targets.length;
  }

  /// 容错删除历史文件：文件已不存在视为成功，其他异常记录日志后跳过，不中断批量流程。
  Future<void> _deleteHistoryFile(HistoryItem history) async {
    final homePath = await _homePath();
    var file = File('$homePath${Platform.pathSeparator}${Files.getName(history.path)}');
    if (!await file.exists()) {
      return;
    }
    try {
      await file.delete();
    } catch (e) {
      logger.e('删除历史文件失败 ${history.path}', error: e);
    }
  }

  //获取请求列表
  Future<List<HttpRequest>> getRequests(HistoryItem history) async {
    history.requests ??= await readRequests(history);

    return history.requests!;
  }

  /// 从历史文件读取请求列表，不写入 [HistoryItem.requests] 永久缓存。
  ///
  /// 供 MCP 等按需分析的调用方使用：返回的列表只由调用方做有界缓存，
  /// 淘汰后即可被回收，避免大历史会话长期常驻内存。同时刷新数量/大小元数据。
  Future<List<HttpRequest>> readRequests(HistoryItem history) async {
    final homePath = await _homePath();
    String path = '$homePath${Platform.pathSeparator}${Files.getName(history.path)}';
    var file = File(path);
    var requests = await Har.readFile(file);
    history.requestLength = requests.length;
    file.length().then((size) => history.fileSize = size);
    return requests;
  }

  ///刷新requests
  Future<void> flushRequests(HistoryItem history, List<HttpRequest> requests) async {
    logger.i("刷新历史记录 $history");
    final homePath = await _homePath();
    String path = '$homePath${Platform.pathSeparator}${Files.getName(history.path)}';
    var file = File(path);
    for (int i = 0; i < requests.length; i++) {
      var request = requests[i];
      var har = Har.toHar(request);
      await file.writeAsString("${jsonEncode(har)},\n", mode: i == 0 ? FileMode.write : FileMode.append);
    }

    history.requestLength = requests.length;
    await file.length().then((size) => history.fileSize = size);
    await refresh();
  }

  Future<HistoryItem> addRequests(
    Iterable<HttpRequest> requests, {
    String? name,
    bool notifyRemoteImported = false,
  }) async {
    final list = requests.toList();
    final historyFile = await HistoryStorage.openFile("${DateTime.now().millisecondsSinceEpoch}.txt");
    final open = await historyFile.open(mode: FileMode.append);
    try {
      for (var request in list) {
        await open.writeString(jsonEncode(Har.toHar(request)));
        await open.writeString(",\n");
      }
    } finally {
      await open.close();
    }

    var historyName = (name == null || name.trim().isEmpty)
        ? formatDate(DateTime.now(), [mm, '-', d, ' ', HH, ':', nn, ':', ss])
        : name;
    if (notifyRemoteImported) {
      final hasRemotePrefix = historyName.startsWith(remoteHistoryPrefix) || historyName.startsWith('【远程】');
      if (!hasRemotePrefix) {
        historyName = '$remoteHistoryPrefix$historyName';
      }
    }
    final historyItem = await addHistory(historyName, historyFile, list.length);
    if (notifyRemoteImported) {
      _remoteImportedController.add(historyItem);
    }
    return historyItem;
  }

  /// 流式搜索单条历史记录（委托给后台 Isolate 批量搜索）。
  Future<HistorySearchMatch?> searchHistory(HistoryItem history, String query) async {
    final results = await searchHistoriesBatch([history], query);
    return results.isEmpty ? null : results.first;
  }

  /// 在后台 Isolate 中批量流式搜索多条历史记录，不阻塞 UI 线程。
  Future<List<HistorySearchMatch>> searchHistoriesBatch(List<HistoryItem> items, String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty || items.isEmpty) {
      return const <HistorySearchMatch>[];
    }

    final homePath = await _homePath();
    final byId = <int, HistoryItem>{};
    final specs = <HistorySearchSpec>[];
    for (final item in items) {
      byId[item.stableId] = item;
      specs.add((
        stableId: item.stableId,
        name: item.name,
        filePath: '$homePath${Platform.pathSeparator}${Files.getName(item.path)}',
      ));
    }

    final rawMatches = await Isolate.run(() => searchHistorySpecs(specs, trimmed));
    return [
      for (final raw in rawMatches)
        if (byId[raw.stableId] != null)
          HistorySearchMatch(
            history: byId[raw.stableId]!,
            nameMatched: raw.nameMatched,
            matchCount: raw.matchCount,
            sampleUrl: raw.sampleUrl,
            matchLocation: raw.matchLocation,
          ),
    ];
  }

  /// 将单条历史记录以流式方式包装为 .har 并写入目标文件（后台 Isolate，O(1) 内存）。
  Future<File> exportHistoryHarToFile(HistoryItem item, String outPath, {int maxBytes = maxExportBatchBytes}) async {
    final homePath = await _homePath();
    final srcPath = '$homePath${Platform.pathSeparator}${Files.getName(item.path)}';
    final name = item.name;
    final appVersion = AppConfiguration.version;

    await Isolate.run(() => exportRawHistoryHarToFile(srcPath, outPath, name, appVersion, maxBytes: maxBytes));
    return File(outPath);
  }

  /// 将多条历史记录以磁盘流式方式打包为 ZIP 并写入目标路径（后台 Isolate，无全量内存缓冲）。
  Future<File> exportHistoriesZipToFile(
    List<HistoryItem> items,
    String outZipPath, {
    int maxTotalBytes = maxExportBatchBytes,
  }) async {
    final homePath = await _homePath();
    final specs = [
      for (final item in items)
        (
          filePath: '$homePath${Platform.pathSeparator}${Files.getName(item.path)}',
          name: item.name,
          createTime: item.createTime.millisecondsSinceEpoch,
        ),
    ];
    final appVersion = AppConfiguration.version;

    final progressPort = ReceivePort();
    taskStatusNotifier.value = HistoryTaskStatus(isImport: false, processed: 0, total: specs.length);
    final sub = progressPort.listen((message) {
      if (message is List && message.length == 2 && message[0] is int && message[1] is int) {
        taskStatusNotifier.value = HistoryTaskStatus(
          isImport: false,
          processed: message[0] as int,
          total: message[1] as int,
        );
      }
    });

    try {
      final sendPort = progressPort.sendPort;
      await Isolate.run(
        () => exportRawHistoriesZipToFile(
          specs,
          appVersion,
          outZipPath,
          maxTotalBytes: maxTotalBytes,
          progressPort: sendPort,
        ),
      );
      return File(outZipPath);
    } finally {
      await sub.cancel();
      progressPort.close();
      taskStatusNotifier.value = null;
    }
  }

  /// 从本地 ZIP 路径流式批量导入历史记录（在后台 Isolate 直接落盘 .txt，主线程仅接收轻量元数据）。
  Future<List<HistoryItem>> importArchiveFile(
    String zipPath, {
    int maxArchiveBytes = maxImportArchiveBytes,
    int maxEntries = maxImportEntries,
  }) async {
    final homePath = await _homePath();
    await Directory(homePath).create(recursive: true);

    final progressPort = ReceivePort();
    taskStatusNotifier.value = const HistoryTaskStatus(isImport: true);
    final sub = progressPort.listen((message) {
      if (message is List && message.length == 2 && message[0] is int && message[1] is int) {
        taskStatusNotifier.value = HistoryTaskStatus(
          isImport: true,
          processed: message[0] as int,
          total: message[1] as int,
        );
      }
    });

    try {
      final sendPort = progressPort.sendPort;
      final extracted = await Isolate.run(
        () => extractZipHistoriesToDir(
          zipPath,
          homePath,
          maxArchiveBytes: maxArchiveBytes,
          maxEntries: maxEntries,
          progressPort: sendPort,
        ),
      );

      final batchEntries = <({String name, File file, int requestLength, DateTime? createTime})>[];
      for (final entry in extracted) {
        final name = entry.name.trim().isEmpty
            ? formatDate(DateTime.now(), [mm, '-', d, ' ', HH, ':', nn, ':', ss])
            : entry.name;
        final createTime = entry.createTime != null ? DateTime.fromMillisecondsSinceEpoch(entry.createTime!) : null;
        batchEntries.add((name: name, file: File(entry.filePath), requestLength: entry.count, createTime: createTime));
      }
      return await addHistoriesBatch(batchEntries);
    } finally {
      await sub.cancel();
      progressPort.close();
      taskStatusNotifier.value = null;
    }
  }

  /// 从本地 HAR 路径在后台 Isolate 解析并直接落盘导入单条历史记录。
  Future<HistoryItem> importHarFile(
    String harPath, {
    String? fallbackName,
    int maxBytes = maxSingleHarBytes,
  }) async {
    final homePath = await _homePath();
    await Directory(homePath).create(recursive: true);

    taskStatusNotifier.value = const HistoryTaskStatus(isImport: true, processed: 0, total: 1);
    try {
      final result = await Isolate.run(
        () => extractHarFileToDir(harPath, homePath, fallbackName: fallbackName, maxBytes: maxBytes),
      );
      final name = result.name.trim().isEmpty
          ? formatDate(DateTime.now(), [mm, '-', d, ' ', HH, ':', nn, ':', ss])
          : result.name;
      return await addHistory(name, File(result.filePath), result.count);
    } finally {
      taskStatusNotifier.value = null;
    }
  }

  /// 从 HAR 文本内容导入单条历史记录。
  Future<HistoryItem> addHarContent(String content, {String? fallbackName}) async {
    var json = jsonDecode(content);
    var log = json['log'];
    String name = (fallbackName != null && fallbackName.trim().isNotEmpty)
        ? fallbackName
        : formatDate(DateTime.now(), [mm, '-', d, ' ', HH, ':', nn, ':', ss]);
    if (fallbackName == null || fallbackName.trim().isEmpty) {
      List? pages = log['pages'] as List?;
      if (pages?.isNotEmpty == true && pages?.first['title'] != null) {
        name = pages!.first['title'].toString();
      }
    }

    //解析请求
    List entries = log['entries'];
    var list = entries.map((e) => Har.toRequest(e)).toList();

    return addRequests(list, name: name);
  }

  //添加历史
  Future<HistoryItem> addHarFile(XFile file) async {
    if (file.path.isNotEmpty && await File(file.path).exists()) {
      return importHarFile(file.path);
    }
    var content = await file.readAsString();
    return addHarContent(content);
  }
}

class HistoryTask extends ListenerListEvent<HttpRequest> {
  HistoryItem? history;
  Timer? timer;
  final Queue writeList = Queue();

  RandomAccessFile? open;
  bool locked = false;

  static HistoryTask? _instance;

  final Configuration configuration;
  final ListenableList<HttpRequest> sourceList;

  HistoryTask(this.configuration, this.sourceList) {
    logger.d("start history task");
    if (configuration.historyCacheTime != 0) {
      sourceList.addListener(this);
      Future.delayed(const Duration(seconds: 3), () => cleanHistory());
    }
  }

  static HistoryTask ensureInstance(Configuration configuration, ListenableList<HttpRequest> sourceList) {
    return _instance ??= HistoryTask(configuration, sourceList);
  }

  //清理历史数据
  Future<void> cleanHistory() async {
    if (configuration.historyCacheTime == 0) {
      return;
    }
    var overdueTime = DateTime.now().subtract(Duration(days: configuration.historyCacheTime));
    var historyStorage = await HistoryStorage.instance;
    var histories = historyStorage.histories;
    for (int i = 0; i < histories.length; i++) {
      if (histories.elementAt(i).createTime.isBefore(overdueTime)) {
        await historyStorage.removeHistory(i);
        i--;
      }
    }
  }

  @override
  void onAdd(HttpRequest item) {
    if (history == null) {
      startTask();
      return;
    }
    writeList.add(item);
  }

  @override
  void onRemove(HttpRequest item) => resetList();

  @override
  void onBatchRemove(List<HttpRequest> items) => resetList();

  @override
  void clear(List<HttpRequest> items) => resetList();

  Future<void> resetList() async {
    locked = true;
    await open?.lock().timeout(Duration(seconds: 3), onTimeout: () => open!.unlock());
    open = await open?.truncate(0);
    await open?.setPosition(0);
    history?.requestLength = 0;
    history?.requests = null;
    writeList.clear();
    writeList.addAll(sourceList.source);
    locked = false;
    open?.unlock();
  }

  void cancelTask() {
    timer?.cancel();
    timer = null;
    open?.close();
    open = null;
    history = null;
    sourceList.removeListener(this);
    writeList.clear();
  }

  //写入任务
  Future<void> startTask() async {
    if (history != null || locked) return;
    locked = true;

    HistoryStorage storage = await HistoryStorage.instance;
    var name = formatDate(DateTime.now(), [mm, '-', d, ' ', HH, ':', nn, ':', ss]);
    File file = await HistoryStorage.openFile("${DateTime.now().millisecondsSinceEpoch}.txt");
    history = await storage.addHistory(name, file, 0);
    writeList.clear();
    writeList.addAll(sourceList.source);
    locked = false;

    open = await file.open(mode: FileMode.append);
    timer = Timer.periodic(const Duration(seconds: 5), (it) => writeTask());
  }

  //写入任务
  Future<void> writeTask() async {
    if (writeList.isEmpty) {
      return;
    }

    bool changed = false;
    while (writeList.isNotEmpty && !locked) {
      var request = writeList.removeFirst();
      var har = Har.toHar(request);

      await open?.writeString("${jsonEncode(har)},\n");

      history!.requestLength++;
      changed = true;
    }

    if (!changed) return;
    history!.fileSize = await open!.length();
    history!.requests = null;
    var historyStorage = await HistoryStorage.instance;
    historyStorage.updateHistory(historyStorage.getIndex(history!), history!);
  }
}

/// 历史记录
class HistoryItem {
  String name;
  final String path; // 文件路径
  int requestLength = 0; // 请求数量
  int? fileSize; // 文件大小
  DateTime createTime = DateTime.now();

  List<HttpRequest>? requests;

  HistoryItem(this.name, this.path, this.requestLength, this.fileSize, {DateTime? createTime})
    : createTime = createTime ?? DateTime.now();

  /// 稳定会话 id：历史文件名里的时间戳（{epochMs}.txt）。
  ///
  /// 不随列表增删改变，可作为 MCP history_id；删除中间某条历史后旧 id 也不会
  /// 错位指向别的会话。极旧/异常命名解析不出时退化为路径 hash（同进程内稳定）。
  int get stableId {
    var fileName = Files.getName(path);
    if (fileName.endsWith('.txt')) {
      fileName = fileName.substring(0, fileName.length - '.txt'.length);
    }
    return int.tryParse(fileName) ?? path.hashCode;
  }

  //json反序列化
  factory HistoryItem.formJson(Map<String, dynamic> map) {
    return HistoryItem(
      map['name'],
      map['path'],
      map['requestLength'],
      map['fileSize'],
      createTime: map['createTime'] == null ? null : DateTime.fromMillisecondsSinceEpoch(map['createTime']),
    );
  }

  //json序列化
  Map<String, dynamic> toJson() {
    return {
      'name': name,
      'path': path,
      'requestLength': requestLength,
      'fileSize': fileSize,
      'createTime': createTime.millisecondsSinceEpoch,
    };
  }

  //获取文件大小
  String get size {
    if (this.fileSize == null) {
      return "";
    }

    int fileSize = this.fileSize!;
    if (fileSize > 1024 * 1024) {
      return "${(fileSize / 1024 / 1024).toStringAsFixed(1)}MB";
    }

    return "${(fileSize / 1024).toStringAsFixed(1)}KB";
  }

  @override
  String toString() {
    return "$path $requestLength $fileSize";
  }
}

/// 历史搜索命中位置（由 UI 层按当前语言渲染，避免存储层硬编码文案）
enum HistoryMatchLocation { url, body, header, name }

/// 后台历史导入/导出任务的实时进度状态
class HistoryTaskStatus {
  final bool isImport;
  final int processed;
  final int total;

  const HistoryTaskStatus({required this.isImport, this.processed = 0, this.total = 0});

  double? get progress => total > 0 ? (processed / total).clamp(0.0, 1.0) : null;
}

/// 历史归档导入/导出错误码
enum HistoryArchiveErrorCode { archiveTooLarge, tooManyEntries, exportTooLarge, invalidArchive, invalidHar }

/// 历史归档导入/导出异常（携带结构化错误码供 UI 本地化展示）
class HistoryArchiveException implements Exception {
  final HistoryArchiveErrorCode code;
  final String message;

  const HistoryArchiveException(this.code, this.message);

  @override
  String toString() => message;
}

/// 后台搜索输入描述符
typedef HistorySearchSpec = ({int stableId, String name, String filePath});

/// 后台搜索输出摘要
typedef RawHistorySearchMatch = ({
  int stableId,
  bool nameMatched,
  int matchCount,
  String? sampleUrl,
  HistoryMatchLocation? matchLocation,
});

/// 后台归档导入输出的轻量元数据
typedef ExtractedHistoryMeta = ({String name, String filePath, int count, int? createTime});

/// 单条历史记录的搜索命中摘要
class HistorySearchMatch {
  final HistoryItem history;
  final bool nameMatched;
  final int matchCount;
  final String? sampleUrl;
  final HistoryMatchLocation? matchLocation;

  const HistorySearchMatch({
    required this.history,
    required this.nameMatched,
    required this.matchCount,
    this.sampleUrl,
    this.matchLocation,
  });
}

/// 按 stableId 从列表中挑出对应的历史记录，保持入参列表的顺序。
///
/// 纯函数、无 I/O，供批量删除和测试使用。删除等异步操作会让索引漂移，
/// 调用方应在弹确认框前就用 stableId 锁定目标，而不是持有 index。
List<HistoryItem> pickHistoriesByIds(Iterable<HistoryItem> items, Set<int> stableIds) {
  if (stableIds.isEmpty) {
    return const <HistoryItem>[];
  }
  return items.where((item) => stableIds.contains(item.stableId)).toList();
}

/// 在不分配整行小写副本的前提下执行大小写不敏感的子串匹配（对超大响应体行保持低峰值内存）。
bool _containsIgnoreCase(String text, String lowerQuery) {
  if (lowerQuery.isEmpty) return true;
  if (text.length < lowerQuery.length) return false;
  const chunkSize = 65536;
  if (text.length <= chunkSize || lowerQuery.length * 4 >= chunkSize) {
    return text.toLowerCase().contains(lowerQuery);
  }
  final overlap = lowerQuery.length - 1;
  int offset = 0;
  while (offset < text.length) {
    int end = (offset + chunkSize) > text.length ? text.length : (offset + chunkSize);
    // 避免在 UTF-16 代理对（高代理项 0xD800..0xDBFF）中间切分
    if (end < text.length && (text.codeUnitAt(end - 1) & 0xFC00) == 0xD800) {
      end++;
    }
    if (text.substring(offset, end).toLowerCase().contains(lowerQuery)) {
      return true;
    }
    if (end >= text.length) break;
    offset = end - overlap;
  }
  return false;
}

/// 批量流式搜索历史文件（可在后台 Isolate 或单元测试中直接运行）。
Future<List<RawHistorySearchMatch>> searchHistorySpecs(List<HistorySearchSpec> specs, String query) async {
  final trimmed = query.trim();
  if (trimmed.isEmpty || specs.isEmpty) {
    return const <RawHistorySearchMatch>[];
  }
  final lowerQuery = trimmed.toLowerCase();
  final results = <RawHistorySearchMatch>[];

  for (final spec in specs) {
    final nameMatched = spec.name.toLowerCase().contains(lowerQuery);
    final file = File(spec.filePath);

    int matchCount = 0;
    String? sampleUrl;
    HistoryMatchLocation? matchLocation;

    if (await file.exists()) {
      try {
        final lines = file
            .openRead()
            .transform(const Utf8Decoder(allowMalformed: true))
            .transform(const LineSplitter());
        await for (final rawLine in lines) {
          final line = rawLine.trim();
          if (line.isEmpty) continue;
          if (!_containsIgnoreCase(line, lowerQuery)) continue;

          matchCount++;
          if (sampleUrl == null) {
            try {
              final jsonLine = line.endsWith(',') ? line.substring(0, line.length - 1) : line;
              final decoded = jsonDecode(jsonLine);
              if (decoded is Map) {
                final req = decoded['request'] as Map?;
                final res = decoded['response'] as Map?;
                final url = req?['url']?.toString() ?? '';
                sampleUrl = url;
                if (_containsIgnoreCase(url, lowerQuery)) {
                  matchLocation = HistoryMatchLocation.url;
                } else if (_containsIgnoreCase(req?['postData']?['text']?.toString() ?? '', lowerQuery) ||
                    _containsIgnoreCase(res?['content']?['text']?.toString() ?? '', lowerQuery)) {
                  matchLocation = HistoryMatchLocation.body;
                } else {
                  matchLocation = HistoryMatchLocation.header;
                }
              }
            } catch (_) {
              // 忽略单行解析异常，仍保留命中计数
            }
          }
        }
      } catch (_) {
        // 忽略单个损坏文件的读取异常，继续扫描其余历史
      }
    }

    if (nameMatched || matchCount > 0) {
      results.add((
        stableId: spec.stableId,
        nameMatched: nameMatched,
        matchCount: matchCount,
        sampleUrl: sampleUrl,
        matchLocation: matchLocation ?? (nameMatched ? HistoryMatchLocation.name : null),
      ));
    }
  }

  return results;
}

/// 以流式逐行校验方式将原始历史 .txt 包装为合法 HAR 1.2 文件：
/// - 逐行解析单条记录，自动跳过因并发写入或异常中断产生的残缺行，杜绝导出损坏 JSON；
/// - 显式写入条目分隔逗号并按 512KB 周期性 flush，保证极低内存占用且彻底消除 64KB 块边界问题。
Future<void> _writeRawHistoryAsHarStream(String srcPath, String outPath, String name, String appVersion) async {
  final title = name.contains('ProxyPin') ? name : '[ProxyPin]$name';
  final header = jsonEncode({
    'version': '1.2',
    'creator': {'name': 'ProxyPin', 'version': appVersion},
    'pages': [
      {
        'title': title,
        'id': 'ProxyPin',
        'pageTimings': {'onContentLoad': -1, 'onLoad': -1},
      },
    ],
  });

  final outFile = File(outPath);
  await outFile.parent.create(recursive: true);
  final sink = outFile.openWrite();
  try {
    sink.write('{"log":${header.substring(0, header.length - 1)},"entries":[');

    final srcFile = File(srcPath);
    if (await srcFile.exists()) {
      final lines = srcFile
          .openRead()
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter());
      bool isFirstLine = true;
      int writtenEntries = 0;
      int bytesSinceFlush = 0;

      await for (final rawLine in lines) {
        String line = rawLine;
        if (isFirstLine) {
          isFirstLine = false;
          if (line.startsWith('\uFEFF')) {
            line = line.substring(1);
          }
        }
        line = line.trim();
        while (line.endsWith(',')) {
          line = line.substring(0, line.length - 1).trimRight();
        }
        if (line.isEmpty) continue;

        // 校验单行是否为完整合法的 JSON 对象，跳过录制中尚未刷完或历史崩溃遗留的半截行
        try {
          final decoded = jsonDecode(line);
          if (decoded is! Map) continue;
        } catch (_) {
          continue;
        }

        if (writtenEntries > 0) {
          sink.write(',\n');
          bytesSinceFlush += 2;
        }
        sink.write(line);
        writtenEntries++;
        bytesSinceFlush += line.length;
        if (bytesSinceFlush >= 512 * 1024) {
          bytesSinceFlush = 0;
          await sink.flush();
        }
      }
    }

    sink.write(']}}');
    await sink.flush();
  } finally {
    await sink.close();
  }
}

/// 流式导出单条原始历史文件为 .har。
Future<void> exportRawHistoryHarToFile(
  String srcPath,
  String outPath,
  String name,
  String appVersion, {
  int maxBytes = HistoryStorage.maxExportBatchBytes,
}) async {
  final srcFile = File(srcPath);
  if (await srcFile.exists()) {
    final len = await srcFile.length();
    if (len > maxBytes) {
      throw HistoryArchiveException(
        HistoryArchiveErrorCode.exportTooLarge,
        'History file exceeds export limit ($len > $maxBytes bytes)',
      );
    }
  }
  await _writeRawHistoryAsHarStream(srcPath, outPath, name, appVersion);
}

/// 以磁盘流式方式将多条历史记录打包为 ZIP（逐条生成临时 .har -> ZipFileEncoder 写入 -> 立即删除临时文件）。
Future<void> exportRawHistoriesZipToFile(
  List<({String filePath, String name, int createTime})> specs,
  String appVersion,
  String outZipPath, {
  int maxTotalBytes = HistoryStorage.maxExportBatchBytes,
  int maxEntries = HistoryStorage.maxImportEntries,
  SendPort? progressPort,
}) async {
  if (specs.length > maxEntries) {
    throw HistoryArchiveException(
      HistoryArchiveErrorCode.tooManyEntries,
      'Selected histories exceed entry limit (${specs.length} > $maxEntries)',
    );
  }
  int totalRawBytes = 0;
  for (final spec in specs) {
    final f = File(spec.filePath);
    if (await f.exists()) {
      totalRawBytes += await f.length();
      if (totalRawBytes > maxTotalBytes) {
        throw HistoryArchiveException(
          HistoryArchiveErrorCode.exportTooLarge,
          'Selected histories exceed export limit ($totalRawBytes > $maxTotalBytes bytes)',
        );
      }
    }
  }

  final outFile = File(outZipPath);
  await outFile.parent.create(recursive: true);
  final workDir = await Directory.systemTemp.createTemp('proxypin_zip_export_');
  final encoder = ZipFileEncoder();
  bool encoderOpened = false;

  try {
    encoder.create(outZipPath, level: ZipFileEncoder.gzip);
    encoderOpened = true;
    final manifest = <Map<String, dynamic>>[];

    for (int i = 0; i < specs.length; i++) {
      final spec = specs[i];
      final safeName = spec.name.replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '_');
      final entryFileName = '${(i + 1).toString().padLeft(2, '0')}_${safeName.isEmpty ? 'history' : safeName}.har';
      final tempHar = File('${workDir.path}${Platform.pathSeparator}$entryFileName');

      await _writeRawHistoryAsHarStream(spec.filePath, tempHar.path, spec.name, appVersion);
      await encoder.addFile(tempHar, entryFileName);
      if (await tempHar.exists()) {
        await tempHar.delete();
      }

      manifest.add({'file': entryFileName, 'name': spec.name, 'createTime': spec.createTime});
      progressPort?.send([i + 1, specs.length]);
    }

    final manifestFile = File('${workDir.path}${Platform.pathSeparator}manifest.json');
    await manifestFile.writeAsString(jsonEncode({'version': 1, 'histories': manifest}));
    await encoder.addFile(manifestFile, 'manifest.json');
    await encoder.close();
    encoderOpened = false;
  } catch (e) {
    if (encoderOpened) {
      try {
        await encoder.close();
      } catch (_) {}
    }
    try {
      if (await outFile.exists()) {
        await outFile.delete();
      }
    } catch (_) {}
    rethrow;
  } finally {
    try {
      if (await workDir.exists()) {
        await workDir.delete(recursive: true);
      }
    } catch (_) {}
  }
}

bool _isSafeArchiveEntryName(String name) {
  if (name.isEmpty) return false;
  final normalized = name.replaceAll('\\', '/');
  if (normalized.startsWith('/') || RegExp(r'^[A-Za-z]:').hasMatch(normalized)) {
    return false;
  }
  for (final segment in normalized.split('/')) {
    if (segment == '..') {
      return false;
    }
  }
  return true;
}

/// 包装 [OutputStream]，在流式解压写入过程中实时计数并阻断超过上限的数据（防伪造头部的 Zip Bomb）。
class _BoundedOutputStream extends OutputStream {
  final OutputStream _inner;
  final int maxBytes;
  int _written = 0;

  _BoundedOutputStream(this._inner, {required this.maxBytes}) : super(byteOrder: _inner.byteOrder);

  void _consume(int count) {
    _written += count;
    if (_written > maxBytes) {
      throw HistoryArchiveException(
        HistoryArchiveErrorCode.archiveTooLarge,
        'Archive uncompressed size exceeds limit ($maxBytes bytes)',
      );
    }
  }

  @override
  int get length => _inner.length;

  @override
  bool get isOpen => _inner.isOpen;

  @override
  void clear() => _inner.clear();

  @override
  void flush() => _inner.flush();

  @override
  Uint8List subset(int start, [int? end]) => _inner.subset(start, end);

  @override
  Future<void> close() => _inner.close();

  @override
  void closeSync() => _inner.closeSync();

  @override
  void writeByte(int value) {
    _consume(1);
    _inner.writeByte(value);
  }

  @override
  void writeBytes(List<int> bytes, {int? length}) {
    final len = length ?? bytes.length;
    _consume(len);
    _inner.writeBytes(bytes, length: length);
  }

  @override
  void writeRange(Uint8List bytes, int start, int end) {
    _consume(end - start);
    _inner.writeRange(bytes, start, end);
  }

  @override
  void writeStream(InputStream stream) {
    while (!stream.isEOS) {
      final chunk = stream.readBytes(65536).toUint8List();
      if (chunk.isEmpty) break;
      writeBytes(chunk);
    }
  }
}

class _HarScope {
  final bool isObject;
  final bool isLogObject;
  bool expectingKey;
  String? currentKey;

  _HarScope({required this.isObject, this.isLogObject = false}) : expectingKey = isObject;
}

bool _isJsonWs(int cu) => cu == 0x20 || cu == 0x09 || cu == 0x0A || cu == 0x0D;

/// 流式解析 HAR 1.2 文件并逐条写入 .txt 历史文件：
/// - 外层信封（version/creator/pages 等）保存在轻量缓冲区中由 jsonDecode 严格校验；
/// - log.entries 数组内的每个请求对象逐条切片、单独 jsonDecode 校验并立即落盘释放，峰值内存仅为 O(单条请求)。
Future<ExtractedHistoryMeta> _convertHarFileToHistoryTxt(
  File harFile,
  String targetDir,
  int uniqueStamp, {
  String? fallbackName,
  int? createTime,
  int maxHarBytes = HistoryStorage.maxSingleHarBytes,
}) async {
  final fileLen = await harFile.length();
  if (fileLen > maxHarBytes) {
    throw HistoryArchiveException(
      HistoryArchiveErrorCode.archiveTooLarge,
      'HAR file exceeds single-file limit ($fileLen > $maxHarBytes bytes)',
    );
  }

  int stamp = uniqueStamp;
  File outFile = File('$targetDir${Platform.pathSeparator}$stamp.txt');
  while (await outFile.exists()) {
    stamp++;
    outFile = File('$targetDir${Platform.pathSeparator}$stamp.txt');
  }

  const maxEnvelopeChars = 4 * 1024 * 1024;
  final envelopeBuffer = StringBuffer();
  final entryBuffer = StringBuffer();
  final keyBuffer = StringBuffer();
  final stack = <_HarScope>[];

  bool isFirstChunk = true;
  bool inString = false;
  bool stringEscape = false;
  bool capturingKey = false;
  bool keyHasEscape = false;

  bool inEntriesArray = false;
  // 0: 期待首条记录或 ']'；1: 条目刚结束，期待 ',' 或 ']'；2: 逗号后，期待下一条记录
  int entriesPhase = 0;
  bool capturingEntry = false;
  int entryDepth = 0;
  int entryCount = 0;
  int bytesSinceFlush = 0;

  final sink = outFile.openWrite();
  bool succeeded = false;
  try {
    Future<void> flushCompletedEntry() async {
      final Object? decodedEntry;
      try {
        decodedEntry = jsonDecode(entryBuffer.toString());
      } catch (e) {
        throw HistoryArchiveException(HistoryArchiveErrorCode.invalidHar, 'Invalid HAR entry JSON: $e');
      }
      if (decodedEntry is! Map) {
        throw const HistoryArchiveException(HistoryArchiveErrorCode.invalidHar, 'HAR entry must be a JSON object');
      }
      entryBuffer.clear();
      final encoded = jsonEncode(decodedEntry);
      sink.write(encoded);
      sink.write(',\n');
      entryCount++;
      bytesSinceFlush += encoded.length + 2;
      if (bytesSinceFlush >= 512 * 1024) {
        bytesSinceFlush = 0;
        await sink.flush();
      }
    }

    await for (String chunk in harFile.openRead().transform(utf8.decoder)) {
      if (chunk.isEmpty) continue;
      if (isFirstChunk) {
        isFirstChunk = false;
        if (chunk.startsWith('\uFEFF')) {
          chunk = chunk.substring(1);
          if (chunk.isEmpty) continue;
        }
      }

      for (int i = 0; i < chunk.length; i++) {
        final cu = chunk.codeUnitAt(i);

        if (capturingEntry) {
          entryBuffer.writeCharCode(cu);
          if (entryBuffer.length > maxHarBytes) {
            throw HistoryArchiveException(
              HistoryArchiveErrorCode.archiveTooLarge,
              'HAR entry exceeds limit ($maxHarBytes bytes)',
            );
          }
          if (inString) {
            if (stringEscape) {
              stringEscape = false;
            } else if (cu == 0x5C) {
              stringEscape = true;
            } else if (cu == 0x22) {
              inString = false;
            }
          } else {
            if (cu == 0x22) {
              inString = true;
            } else if (cu == 0x7B || cu == 0x5B) {
              entryDepth++;
            } else if (cu == 0x7D || cu == 0x5D) {
              entryDepth--;
              if (entryDepth == 0) {
                capturingEntry = false;
                entriesPhase = 1;
                await flushCompletedEntry();
              }
            }
          }
          continue;
        }

        if (inEntriesArray) {
          if (_isJsonWs(cu)) continue;
          if (entriesPhase == 0) {
            if (cu == 0x5D) {
              inEntriesArray = false;
              stack.removeLast();
              envelopeBuffer.writeCharCode(cu);
            } else if (cu == 0x7B) {
              capturingEntry = true;
              entryDepth = 1;
              entryBuffer.clear();
              entryBuffer.writeCharCode(cu);
            } else {
              throw const HistoryArchiveException(HistoryArchiveErrorCode.invalidHar, 'Invalid token in HAR entries');
            }
          } else if (entriesPhase == 1) {
            if (cu == 0x2C) {
              entriesPhase = 2;
            } else if (cu == 0x5D) {
              inEntriesArray = false;
              stack.removeLast();
              envelopeBuffer.writeCharCode(cu);
            } else {
              throw const HistoryArchiveException(
                HistoryArchiveErrorCode.invalidHar,
                'Expected comma or ] between HAR entries',
              );
            }
          } else {
            if (cu == 0x7B) {
              capturingEntry = true;
              entryDepth = 1;
              entryBuffer.clear();
              entryBuffer.writeCharCode(cu);
            } else {
              throw const HistoryArchiveException(
                HistoryArchiveErrorCode.invalidHar,
                'Expected JSON object after comma in HAR entries',
              );
            }
          }
          continue;
        }

        envelopeBuffer.writeCharCode(cu);
        if (envelopeBuffer.length > maxEnvelopeChars) {
          throw const HistoryArchiveException(HistoryArchiveErrorCode.invalidHar, 'HAR metadata envelope too large');
        }

        if (inString) {
          if (stringEscape) {
            stringEscape = false;
            if (capturingKey && keyBuffer.length <= 64) {
              keyBuffer.writeCharCode(cu);
            }
          } else if (cu == 0x5C) {
            stringEscape = true;
            if (capturingKey) {
              keyHasEscape = true;
              if (keyBuffer.length <= 64) {
                keyBuffer.writeCharCode(cu);
              }
            }
          } else if (cu == 0x22) {
            inString = false;
            if (capturingKey) {
              capturingKey = false;
              if (keyBuffer.length <= 64) {
                final rawKey = keyBuffer.toString();
                if (keyHasEscape) {
                  try {
                    stack.last.currentKey = jsonDecode('"$rawKey"') as String;
                  } catch (_) {
                    stack.last.currentKey = null;
                  }
                } else {
                  stack.last.currentKey = rawKey;
                }
              } else {
                stack.last.currentKey = null;
              }
              keyBuffer.clear();
            }
          } else if (capturingKey && keyBuffer.length <= 64) {
            keyBuffer.writeCharCode(cu);
          }
          continue;
        }

        if (_isJsonWs(cu)) continue;

        if (cu == 0x22) {
          inString = true;
          if (stack.isNotEmpty && stack.last.isObject && stack.last.expectingKey && stack.length <= 2) {
            capturingKey = true;
            keyHasEscape = false;
            keyBuffer.clear();
          } else if (stack.isNotEmpty && stack.last.isObject && !stack.last.expectingKey) {
            stack.last.currentKey = null;
          }
        } else if (cu == 0x3A) {
          if (stack.isNotEmpty && stack.last.isObject) {
            stack.last.expectingKey = false;
          }
        } else if (cu == 0x2C) {
          if (stack.isNotEmpty && stack.last.isObject) {
            stack.last.expectingKey = true;
            stack.last.currentKey = null;
          }
        } else if (cu == 0x7B) {
          final isLog =
              stack.length == 1 && stack.last.isObject && !stack.last.expectingKey && stack.last.currentKey == 'log';
          if (stack.isNotEmpty && stack.last.isObject && !stack.last.expectingKey) {
            stack.last.currentKey = null;
          }
          stack.add(_HarScope(isObject: true, isLogObject: isLog));
        } else if (cu == 0x5B) {
          final isEntries =
              stack.length == 2 &&
              stack.last.isLogObject &&
              !stack.last.expectingKey &&
              stack.last.currentKey == 'entries';
          if (stack.isNotEmpty && stack.last.isObject && !stack.last.expectingKey) {
            stack.last.currentKey = null;
          }
          stack.add(_HarScope(isObject: false));
          if (isEntries) {
            inEntriesArray = true;
            entriesPhase = 0;
          }
        } else if (cu == 0x7D) {
          if (stack.isEmpty || !stack.last.isObject) {
            throw const HistoryArchiveException(HistoryArchiveErrorCode.invalidHar, 'Mismatched } in HAR JSON');
          }
          stack.removeLast();
        } else if (cu == 0x5D) {
          if (stack.isEmpty || stack.last.isObject) {
            throw const HistoryArchiveException(HistoryArchiveErrorCode.invalidHar, 'Mismatched ] in HAR JSON');
          }
          stack.removeLast();
        } else if (stack.isNotEmpty && stack.last.isObject && !stack.last.expectingKey) {
          stack.last.currentKey = null;
        }
      }
    }

    if (inString || capturingEntry || inEntriesArray || stack.isNotEmpty) {
      throw const HistoryArchiveException(HistoryArchiveErrorCode.invalidHar, 'Unexpected EOF in HAR JSON');
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(envelopeBuffer.toString());
    } catch (e) {
      throw HistoryArchiveException(HistoryArchiveErrorCode.invalidHar, 'Invalid HAR JSON: $e');
    }
    if (decoded is! Map || decoded['log'] is! Map) {
      throw const HistoryArchiveException(HistoryArchiveErrorCode.invalidHar, 'Missing HAR log object');
    }
    final log = decoded['log'] as Map;
    if (log['entries'] is! List) {
      throw const HistoryArchiveException(HistoryArchiveErrorCode.invalidHar, 'Missing HAR entries list');
    }

    String name = (fallbackName != null && fallbackName.trim().isNotEmpty) ? fallbackName : '';
    if (name.isEmpty) {
      final pages = log['pages'] as List?;
      if (pages?.isNotEmpty == true && pages!.first is Map && pages.first['title'] != null) {
        name = pages.first['title'].toString();
      }
    }

    await sink.flush();
    succeeded = true;
    return (name: name, filePath: outFile.path, count: entryCount, createTime: createTime);
  } finally {
    await sink.close();
    if (!succeeded) {
      try {
        if (await outFile.exists()) {
          await outFile.delete();
        }
      } catch (_) {}
    }
  }
}

/// 将单个 HAR 文件解析并写入目标目录（后台 Isolate 或单元测试调用）。
Future<ExtractedHistoryMeta> extractHarFileToDir(
  String harPath,
  String targetDir, {
  String? fallbackName,
  int maxBytes = HistoryStorage.maxSingleHarBytes,
}) async {
  final harFile = File(harPath);
  if (!await harFile.exists()) {
    throw const HistoryArchiveException(HistoryArchiveErrorCode.invalidHar, 'HAR file does not exist');
  }
  final len = await harFile.length();
  if (len > maxBytes) {
    throw HistoryArchiveException(
      HistoryArchiveErrorCode.archiveTooLarge,
      'HAR file exceeds import limit ($len > $maxBytes bytes)',
    );
  }
  await Directory(targetDir).create(recursive: true);
  return _convertHarFileToHistoryTxt(
    harFile,
    targetDir,
    DateTime.now().millisecondsSinceEpoch,
    fallbackName: fallbackName,
    maxHarBytes: maxBytes,
  );
}

bool _isMacOsMetadataEntry(String name) {
  final normalized = name.replaceAll('\\', '/');
  if (normalized.startsWith('__MACOSX/')) return true;
  final baseName = normalized.split('/').last;
  return baseName.startsWith('._');
}

/// 以磁盘流式方式解压 ZIP 并将每条 HAR 单趟实时转换为目标目录中的 .txt 历史文件（解压单条 -> 流式转写 -> 立即删除临时 HAR），
/// 严格执行条目数、压缩/解压总大小、单文件大小与路径穿越校验；出错时自动清理所有临时及已生成的半成品文件。
Future<List<ExtractedHistoryMeta>> extractZipHistoriesToDir(
  String zipPath,
  String targetDir, {
  int maxArchiveBytes = HistoryStorage.maxImportArchiveBytes,
  int maxSingleHarBytes = HistoryStorage.maxSingleHarBytes,
  int maxEntries = HistoryStorage.maxImportEntries,
  SendPort? progressPort,
}) async {
  final zipFile = File(zipPath);
  if (!await zipFile.exists()) {
    throw const HistoryArchiveException(HistoryArchiveErrorCode.invalidArchive, 'Archive file does not exist');
  }
  final zipSize = await zipFile.length();
  if (zipSize > maxArchiveBytes) {
    throw HistoryArchiveException(
      HistoryArchiveErrorCode.archiveTooLarge,
      'Archive exceeds size limit ($zipSize > $maxArchiveBytes bytes)',
    );
  }

  await Directory(targetDir).create(recursive: true);
  final workDir = await Directory.systemTemp.createTemp('proxypin_zip_import_');
  final createdTxtFiles = <File>[];
  final input = InputFileStream(zipPath);

  try {
    final Archive archive;
    try {
      archive = ZipDecoder().decodeStream(input);
    } catch (e) {
      throw HistoryArchiveException(HistoryArchiveErrorCode.invalidArchive, 'Invalid ZIP archive: $e');
    }

    if (archive.files.isEmpty) {
      throw const HistoryArchiveException(HistoryArchiveErrorCode.invalidArchive, 'Invalid or empty ZIP archive');
    }

    if (archive.files.length > maxEntries * 3 + 32) {
      throw HistoryArchiveException(
        HistoryArchiveErrorCode.tooManyEntries,
        'Archive contains too many entries (${archive.files.length} > $maxEntries)',
      );
    }

    int expectedHarTotal = 0;
    for (final file in archive.files) {
      if (!_isSafeArchiveEntryName(file.name)) {
        throw HistoryArchiveException(
          HistoryArchiveErrorCode.invalidArchive,
          'Unsafe archive entry path: ${file.name}',
        );
      }
      if (!file.isFile || _isMacOsMetadataEntry(file.name)) continue;
      if (file.name.toLowerCase().endsWith('.har')) {
        expectedHarTotal++;
        if (expectedHarTotal > maxEntries) {
          throw HistoryArchiveException(
            HistoryArchiveErrorCode.tooManyEntries,
            'Archive exceeds maximum history entries ($maxEntries)',
          );
        }
      }
    }

    progressPort?.send([0, expectedHarTotal]);

    int totalExtractedBytes = 0;
    int processedHar = 0;
    final int baseStamp = DateTime.now().millisecondsSinceEpoch;
    final manifestMap = <String, Map<String, dynamic>>{};
    final pendingResults = <({String archiveName, ExtractedHistoryMeta meta})>[];

    for (final file in archive.files) {
      if (!file.isFile || _isMacOsMetadataEntry(file.name)) continue;

      final lowerName = file.name.toLowerCase();
      final isManifest = lowerName == 'manifest.json';
      final isHar = lowerName.endsWith('.har');
      if (!isManifest && !isHar) continue;

      final remainingBudget = maxArchiveBytes - totalExtractedBytes;
      final entryByteLimit = isHar
          ? (remainingBudget < maxSingleHarBytes ? remainingBudget : maxSingleHarBytes)
          : remainingBudget;
      if (file.size > entryByteLimit) {
        throw HistoryArchiveException(
          HistoryArchiveErrorCode.archiveTooLarge,
          'Archive uncompressed size exceeds limit ($entryByteLimit bytes)',
        );
      }

      final tempFile = File(
        '${workDir.path}${Platform.pathSeparator}current_${isManifest ? 'manifest.json' : 'item.har'}',
      );
      final output = OutputFileStream(tempFile.path);
      final boundedOutput = _BoundedOutputStream(output, maxBytes: entryByteLimit);
      try {
        file.writeContent(boundedOutput);
      } on HistoryArchiveException {
        rethrow;
      } catch (e) {
        throw HistoryArchiveException(HistoryArchiveErrorCode.invalidArchive, 'Failed to extract ${file.name}: $e');
      } finally {
        await output.close();
      }

      final actualSize = await tempFile.length();
      totalExtractedBytes += actualSize;
      if (totalExtractedBytes > maxArchiveBytes) {
        throw HistoryArchiveException(
          HistoryArchiveErrorCode.archiveTooLarge,
          'Archive uncompressed size exceeds limit ($totalExtractedBytes > $maxArchiveBytes bytes)',
        );
      }

      if (isManifest) {
        try {
          if (actualSize <= 2 * 1024 * 1024) {
            final decoded = jsonDecode(await tempFile.readAsString());
            final list = decoded is Map ? decoded['histories'] as List? : null;
            if (list != null) {
              for (final entry in list) {
                if (entry is Map && entry['file'] != null) {
                  manifestMap[entry['file'].toString()] = Map<String, dynamic>.from(entry);
                }
              }
            }
          }
        } catch (_) {
          // 忽略损坏的 manifest.json，降级使用 HAR 内标题
        }
        if (await tempFile.exists()) {
          await tempFile.delete();
        }
      } else {
        final converted = await _convertHarFileToHistoryTxt(
          tempFile,
          targetDir,
          baseStamp + processedHar,
          maxHarBytes: maxSingleHarBytes,
        );
        if (await tempFile.exists()) {
          await tempFile.delete();
        }
        createdTxtFiles.add(File(converted.filePath));
        pendingResults.add((archiveName: file.name, meta: converted));
        processedHar++;
        progressPort?.send([processedHar, expectedHarTotal]);
      }
    }

    return [
      for (final item in pendingResults)
        () {
          final meta = manifestMap[item.archiveName];
          final manifestName = meta?['name']?.toString();
          final manifestCreateTime = meta?['createTime'] is int ? meta!['createTime'] as int : null;
          return (
            name: (manifestName != null && manifestName.trim().isNotEmpty) ? manifestName : item.meta.name,
            filePath: item.meta.filePath,
            count: item.meta.count,
            createTime: manifestCreateTime ?? item.meta.createTime,
          );
        }(),
    ];
  } catch (_) {
    for (final txt in createdTxtFiles) {
      try {
        if (await txt.exists()) {
          await txt.delete();
        }
      } catch (_) {}
    }
    rethrow;
  } finally {
    try {
      await input.close();
    } catch (_) {}
    try {
      if (await workDir.exists()) {
        await workDir.delete(recursive: true);
      }
    } catch (_) {}
  }
}
