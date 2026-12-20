import 'dart:convert';
import 'dart:io';

import 'package:proxypin/network/http/http.dart';
import 'package:proxypin/storage/path.dart';

import '../../util/logger.dart';
import '../../util/random.dart';
import '../../util/url_pattern.dart';

class RequestMapManager {
  static RequestMapManager? _instance;

  static String separator = Platform.pathSeparator;

  RequestMapManager._internal();

  final Map<RequestMapRule, RequestMapItem> _mapItemsCache = {};

  bool enabled = true;

  //存储所有的请求映射规则
  List<RequestMapRule> rules = [];

  ///单例
  static Future<RequestMapManager> get instance async {
    if (_instance == null) {
      _instance = RequestMapManager._internal();
      await _instance?.reloadConfig();
    }
    return _instance!;
  }

  //添加规则
  Future<void> addRule(RequestMapRule rule, RequestMapItem item) async {
    final path = await Paths.homePath();
    String itemPath = "${separator}request_map$separator${RandomUtil.randomString(16)}.json";
    var file = File(path + itemPath);
    await file.create(recursive: true);
    final itemJson = jsonEncode(item.toJson());
    file.writeAsString(itemJson);

    rule.itemPath = itemPath;
    _mapItemsCache[rule] = item;
    rules.add(rule);

    await flushConfig();
  }

  //update rule
  Future<void> updateRule(RequestMapRule rule, RequestMapItem item) async {
    rule.updatePathReg();
    if (rule.itemPath != null) {
      final path = await Paths.homePath();
      var file = File('$path${rule.itemPath}');
      await file.writeAsString(jsonEncode(item.toJson()));
    }
    _mapItemsCache[rule] = item;
    await flushConfig();
  }

  //删除规则
  Future<void> deleteRule(int index) async {
    var item = rules.removeAt(index);
    final home = await Paths.homePath();
    File(home + item.itemPath!).delete();
  }

  //根据url和请求方法查找匹配的规则
  RequestMapRule? findMatch(String url, {HttpMethod? method}) {
    for (var rule in rules) {
      if (rule.match(url, method: method)) {
        return rule;
      }
    }
    return null;
  }

  Future<RequestMapItem?> getMapItem(RequestMapRule rule) async {
    if (_mapItemsCache.containsKey(rule)) {
      return _mapItemsCache[rule];
    }

    if (rule.itemPath != null) {
      final path = await Paths.homePath();
      var file = File('$path$separator${rule.itemPath}');
      if (await file.exists()) {
        var content = await file.readAsString();
        if (content.isNotEmpty) {
          var item = RequestMapItem.fromJson(jsonDecode(content));
          _mapItemsCache[rule] = item;
          return item;
        }
      }
    }
    return null;
  }

  static Future<File> get _path async {
    final path = await Paths.homePath();
    var file = File('$path${Platform.pathSeparator}request_map.json');
    if (!await file.exists()) {
      await file.create();
    }
    return file;
  }

  ///重新加载配置
  Future<void> reloadConfig() async {
    List<RequestMapRule> list = [];
    var file = await _path;
    logger.d("reload request map config from ${file.path}");

    if (await file.exists()) {
      var content = await file.readAsString();
      if (content.isEmpty) {
        return;
      }
      var config = jsonDecode(content);
      enabled = config['enabled'] == true;
      for (var entry in config['list']) {
        list.add(RequestMapRule.fromJson(entry));
      }
    }
    rules = list;
    _mapItemsCache.clear();
  }

  ///保存配置
  Future<void> flushConfig() async {
    var file = await _path;
    if (!await file.exists()) {
      await file.create(recursive: true);
    }

    var config = {
      'enabled': enabled,
      'list': rules.map((e) => e.toJson()).toList(),
    };

    await file.writeAsString(jsonEncode(config));
  }
}

enum RequestMapType {
  local("本地"),
  script("脚本"),
  ;

  //名称
  final String label;

  const RequestMapType(this.label);

  static RequestMapType fromName(String name) {
    return values.firstWhere((element) => element.name == name || element.label == name);
  }
}

class RequestMapRule {
  bool enabled;
  RequestMapType type;

  String? name;
  String url;
  RegExp _urlReg;
  String? itemPath;

  // 可选的 HTTP 方法匹配；null 表示匹配任意方法
  HttpMethod? method;

  RequestMapRule(
      {this.enabled = true, this.name, required this.url, required this.type, this.itemPath, this.method})
      : _urlReg = UrlPattern.toRegExp(url);

  bool match(String url, {HttpMethod? method}) {
    if (!enabled) return false;
    if (method != null && this.method != null && this.method != method) return false;
    return _urlReg.hasMatch(url);
  }

  /// 从json中创建
  factory RequestMapRule.fromJson(Map<dynamic, dynamic> map) {
    HttpMethod? method;
    try {
      if (map['method'] != null) {
        method = HttpMethod.valueOf(map['method'].toString());
      }
    } catch (_) {
      // 忽略无效方法，按任意方法匹配处理
    }

    return RequestMapRule(
        enabled: map['enabled'] == true,
        name: map['name'],
        url: map['url'],
        type: RequestMapType.fromName(map['type']),
        itemPath: map['itemPath'],
        method: method);
  }

  void updatePathReg() {
    _urlReg = UrlPattern.toRegExp(url);
  }

  Map<String, Object?> toJson() {
    return {
      'name': name,
      'enabled': enabled,
      'url': url,
      'type': type.name,
      'itemPath': itemPath,
      if (method != null) 'method': method!.name,
    };
  }
}

class RequestMapItem {
  String? script;

  int? statusCode;
  Map<String, String>? headers;

  //body
  String? body;

  String? bodyType;

  String? bodyFile;

  RequestMapItem({this.script, this.statusCode, this.headers, this.body, this.bodyType, this.bodyFile});

  /// 从json中创建
  factory RequestMapItem.fromJson(Map<dynamic, dynamic> map) {
    return RequestMapItem(
      script: map['script'],
      statusCode: map['statusCode'],
      headers: (map['headers'] as Map?)?.cast<String, String>(),
      body: map['body'],
      bodyType: map['bodyType'],
      bodyFile: map['bodyFile'],
    );
  }

  Map<String, Object?> toJson() {
    return {
      'script': script,
      'statusCode': statusCode,
      'headers': headers,
      'body': body,
      'bodyType': bodyType,
      'bodyFile': bodyFile,
    };
  }
}

enum MapBodyType {
  text("文本"),
  file("文件");

  final String label;

  const MapBodyType(this.label);
}
