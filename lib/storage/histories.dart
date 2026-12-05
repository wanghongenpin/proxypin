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

import 'package:archive/archive.dart';
import 'package:date_format/date_format.dart';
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
  Future<HistoryItem> addHistory(String name, File file, int requestLength) async {
    var historyItem = HistoryItem(name, file.path, requestLength, await file.length());
    _histories.add(historyItem);
    refresh();
    return historyItem;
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

  Future<HistoryItem> addRequests(Iterable<HttpRequest> requests,
      {String? name, bool notifyRemoteImported = false}) async {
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

  /// 流式搜索单条历史记录：先按名称匹配，再逐行扫描原始文件（避免全量加载进内存），
  /// 仅对首条命中行做 JSON 解析以提取示例 URL 和命中位置。
  Future<HistorySearchMatch?> searchHistory(HistoryItem history, String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return null;
    final lowerQuery = trimmed.toLowerCase();
    final nameMatched = history.name.toLowerCase().contains(lowerQuery);

    final homePath = await _homePath();
    final file = File('$homePath${Platform.pathSeparator}${Files.getName(history.path)}');

    int matchCount = 0;
    String? sampleUrl;
    String? matchLocation;

    if (await file.exists()) {
      try {
        final lines = file.openRead().transform(utf8.decoder).transform(const LineSplitter());
        await for (final rawLine in lines) {
          final line = rawLine.trim();
          if (line.isEmpty) continue;
          if (!line.toLowerCase().contains(lowerQuery)) continue;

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
                if (url.toLowerCase().contains(lowerQuery)) {
                  matchLocation = 'URL';
                } else if ((req?['postData']?['text']?.toString().toLowerCase().contains(lowerQuery) ?? false) ||
                    (res?['content']?['text']?.toString().toLowerCase().contains(lowerQuery) ?? false)) {
                  matchLocation = 'Body';
                } else {
                  matchLocation = 'Header';
                }
              }
            } catch (_) {
              // 忽略单行解析异常，仍保留命中计数
            }
          }
        }
      } catch (e) {
        logger.e('搜索历史文件失败 ${history.path}', error: e);
      }
    }

    if (!nameMatched && matchCount == 0) {
      return null;
    }

    return HistorySearchMatch(
      history: history,
      nameMatched: nameMatched,
      matchCount: matchCount,
      sampleUrl: sampleUrl,
      matchLocation: matchLocation ?? (nameMatched ? 'Name' : null),
    );
  }

  /// 将单条历史记录直接包装为 .har 并写入目标文件（在后台 Isolate 中零解析拼接，不阻塞 UI）。
  Future<File> exportHistoryHarToFile(HistoryItem item, String outPath) async {
    final homePath = await _homePath();
    final srcPath = '$homePath${Platform.pathSeparator}${Files.getName(item.path)}';
    final name = item.name;
    final appVersion = AppConfiguration.version;

    await Isolate.run(() {
      final harText = _wrapRawHistoryAsHar(srcPath, name, appVersion);
      File(outPath).writeAsStringSync(harText);
    });
    return File(outPath);
  }

  /// 将多条历史记录打包为 ZIP 并直接写入目标路径（在后台 Isolate 中零解析拼接 + 快速压缩，不阻塞 UI）。
  Future<File> exportHistoriesZipToFile(List<HistoryItem> items, String outZipPath) async {
    final homePath = await _homePath();
    final specs = [
      for (final item in items)
        (
          filePath: '$homePath${Platform.pathSeparator}${Files.getName(item.path)}',
          name: item.name,
          createTime: item.createTime.millisecondsSinceEpoch,
        )
    ];
    final appVersion = AppConfiguration.version;

    await Isolate.run(() => _buildHistoriesZipInIsolate(specs, appVersion, outZipPath));
    return File(outZipPath);
  }

  /// 从 ZIP 压缩包批量导入历史记录（在后台 Isolate 解压与提取 HAR 条目，避免大包卡顿 UI）。
  Future<List<HistoryItem>> importArchiveBytes(Uint8List bytes) async {
    final extracted = await Isolate.run(() => _extractZipHistoriesInIsolate(bytes));
    final imported = <HistoryItem>[];
    for (final entry in extracted) {
      final historyFile = await HistoryStorage.openFile("${DateTime.now().millisecondsSinceEpoch}.txt");
      await historyFile.writeAsString(entry.rawLines);
      final name = entry.name.trim().isEmpty
          ? formatDate(DateTime.now(), [mm, '-', d, ' ', HH, ':', nn, ':', ss])
          : entry.name;
      final item = await addHistory(name, historyFile, entry.count);
      imported.add(item);
      await Future.delayed(const Duration(milliseconds: 2));
    }
    return imported;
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
    return HistoryItem(map['name'], map['path'], map['requestLength'], map['fileSize'],
        createTime: map['createTime'] == null ? null : DateTime.fromMillisecondsSinceEpoch(map['createTime']));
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

/// 单条历史记录的搜索命中摘要
class HistorySearchMatch {
  final HistoryItem history;
  final bool nameMatched;
  final int matchCount;
  final String? sampleUrl;
  final String? matchLocation;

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

String _wrapRawHistoryAsHar(String srcPath, String name, String appVersion) {
  final file = File(srcPath);
  String raw = file.existsSync() ? file.readAsStringSync().trim() : '';
  if (raw.endsWith(',')) {
    raw = raw.substring(0, raw.length - 1);
  }
  final title = name.contains('ProxyPin') ? name : '[ProxyPin]$name';
  final header = jsonEncode({
    'version': '1.2',
    'creator': {'name': 'ProxyPin', 'version': appVersion},
    'pages': [
      {
        'title': title,
        'id': 'ProxyPin',
        'pageTimings': {'onContentLoad': -1, 'onLoad': -1},
      }
    ],
  });
  return '{"log":${header.substring(0, header.length - 1)},"entries":[$raw]}}';
}

void _buildHistoriesZipInIsolate(
  List<({String filePath, String name, int createTime})> specs,
  String appVersion,
  String outZipPath,
) {
  final archive = Archive();
  final manifest = <Map<String, dynamic>>[];

  for (int i = 0; i < specs.length; i++) {
    final spec = specs[i];
    final harText = _wrapRawHistoryAsHar(spec.filePath, spec.name, appVersion);
    final harBytes = utf8.encode(harText);
    final safeName = spec.name.replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '_');
    final entryFileName = '${(i + 1).toString().padLeft(2, '0')}_${safeName.isEmpty ? 'history' : safeName}.har';

    archive.addFile(ArchiveFile(entryFileName, harBytes.length, harBytes));
    manifest.add({
      'file': entryFileName,
      'name': spec.name,
      'createTime': spec.createTime,
    });
  }

  final manifestBytes = utf8.encode(jsonEncode({'version': 1, 'histories': manifest}));
  archive.addFile(ArchiveFile('manifest.json', manifestBytes.length, manifestBytes));

  final encoded = ZipEncoder().encode(archive, level: 1);
  File(outZipPath).writeAsBytesSync(encoded, flush: true);
}

List<({String name, String rawLines, int count})> _extractZipHistoriesInIsolate(Uint8List bytes) {
  final archive = ZipDecoder().decodeBytes(bytes);
  final manifestMap = <String, Map<String, dynamic>>{};

  for (final file in archive.files) {
    if (file.isFile && file.name.toLowerCase() == 'manifest.json') {
      try {
        final decoded = jsonDecode(utf8.decode(file.content as List<int>));
        final list = decoded['histories'] as List?;
        if (list != null) {
          for (final entry in list) {
            if (entry is Map && entry['file'] != null) {
              manifestMap[entry['file'].toString()] = Map<String, dynamic>.from(entry);
            }
          }
        }
      } catch (_) {}
    }
  }

  final results = <({String name, String rawLines, int count})>[];
  for (final file in archive.files) {
    if (!file.isFile || !file.name.toLowerCase().endsWith('.har')) continue;
    final content = utf8.decode(file.content as List<int>);
    final decoded = jsonDecode(content);
    final log = decoded['log'] as Map?;
    if (log == null) continue;

    final meta = manifestMap[file.name];
    String name = meta?['name']?.toString() ?? '';
    if (name.trim().isEmpty) {
      final pages = log['pages'] as List?;
      if (pages?.isNotEmpty == true && pages!.first['title'] != null) {
        name = pages.first['title'].toString();
      }
    }

    final entries = (log['entries'] as List?) ?? const [];
    final buf = StringBuffer();
    for (final entry in entries) {
      buf.write(jsonEncode(entry));
      buf.write(',\n');
    }
    results.add((name: name, rawLines: buf.toString(), count: entries.length));
  }
  return results;
}
