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

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:proxypin/mcp/mcp_listen_options.dart';
import 'package:proxypin/network/util/logger.dart';
import 'package:proxypin/ui/component/model/search_model.dart';
import 'package:proxypin/utils/platform.dart';

/// @author wanghongen
/// 2024/1/1
class ColorMapping {
  static final Map<String, Color> colors = {
    "Blue": Color(0xFF4A6CF7),
    "Pink": Colors.pink,
    "Red": Colors.red,
    "Purple": Colors.deepPurple,
    "Green": Colors.green,
    "Teal": Colors.teal,
    "Cyan": Colors.cyan,
    "Orange": Colors.orange,
    "Yellow": Colors.yellow[900]!,
    "Grey": Colors.grey,
  };

  static Color getColor(String colorName) {
    return colors[colorName] ?? Colors.blue;
  }

  static String getColorName(Color color) {
    return colors.entries.firstWhere((entry) => entry.value == color).key;
  }
}

class ThemeModel {
  ThemeMode mode;
  bool useMaterial3;
  bool useAmoled;
  String color = "Blue";

  ThemeModel({this.mode = ThemeMode.system, this.useMaterial3 = true, this.useAmoled = false});

  ThemeModel copy({ThemeMode? mode, bool? useMaterial3, bool? useAmoled}) => ThemeModel(
    mode: mode ?? this.mode,
    useMaterial3: useMaterial3 ?? this.useMaterial3,
    useAmoled: useAmoled ?? this.useAmoled,
  );

  Color get themeColor => ColorMapping.colors[color] ?? Colors.blue;
}

class AppConfiguration {
  static const String version = "1.4.2";

  ValueNotifier<bool> globalChange = ValueNotifier(false);

  Map<String, dynamic>? _trafficSearch;

  /// 是否记住上次搜索；关闭时不读写搜索条件，并清除已保存的内容
  bool _rememberSearch = false;

  bool get rememberSearch => _rememberSearch;

  set rememberSearch(bool value) {
    _rememberSearch = value;
    if (!value) _trafficSearch = null;
  }

  SearchModel? get trafficSearch {
    if (!rememberSearch || _trafficSearch == null) return null;
    return SearchModel.fromSearchPreferences(_trafficSearch!);
  }

  Future<void> saveTrafficSearch(SearchModel model) {
    if (!rememberSearch) return Future.value();
    _trafficSearch = model.toSearchPreferences();
    return flushConfig();
  }

  ThemeModel _theme = ThemeModel();
  Locale? _language;

  //是否显示更新内容公告
  bool upgradeNoticeV42 = true;

  /// 是否启用画中画
  ValueNotifier<bool> pipEnabled = ValueNotifier(Platform.isAndroid);

  /// 显示画中画图标
  ValueNotifier<bool> pipIcon = ValueNotifier(Platform.isAndroid);

  /// Headers展示模式: table(逐行) / text(原始文本)
  String headerViewMode = "table";

  /// 底部导航栏 (disabled: left side drawer is always used)
  bool bottomNavigation = false;

  /// Active traffic capture mode on Android: 'vpn' or 'root'
  final ValueNotifier<String> captureModeNotifier = ValueNotifier<String>('vpn');
  String get captureMode => captureModeNotifier.value;
  set captureMode(String mode) {
    final normalized = mode == 'root' ? 'root' : 'vpn';
    if (captureModeNotifier.value == normalized) return;
    captureModeNotifier.value = normalized;
    flushConfig();
  }
  bool rootBlockQuic = true;
  bool rootBlockIpv6 = true;
  bool rootCaptureLan = false;
  bool rootHttpProxyFallback = false;

  /// Recent search keywords (issue #217)
  List<String> searchHistory = [];

  void addSearchHistory(String keyword) {
    final trimmed = keyword.trim();
    if (trimmed.isEmpty) return;
    searchHistory.remove(trimmed);
    searchHistory.insert(0, trimmed);
    if (searchHistory.length > 20) {
      searchHistory = searchHistory.sublist(0, 20);
    }
    flushConfig();
  }

  void clearSearchHistory() {
    searchHistory.clear();
    flushConfig();
  }

  /// 内存清理
  int? memoryCleanupThreshold;

  ///自动已读
  bool autoReadEnabled = true;

  /// 清空抓包前确认
  bool clearConfirm = false;

  /// 是否使用 12 小时制（AM/PM）显示请求时间
  bool _use12HourFormat = false;

  //桌面window大小
  Size? windowSize;

  //桌面window位置
  Offset? windowPosition;

  //Windows保存窗口位置时使用的DPI比例
  double? windowPositionScale;

  //左侧面板占比
  double panelRatio = 0.3;

  /// 关闭窗口时最小化到系统托盘
  bool? minimizeToTray;

  /// 是否启用 MCP 服务
  bool mcpEnabled = false;

  /// 导出给 AI 时是否脱敏 Authorization/Cookie
  bool mcpRedactEnabled = true;

  /// 移动端是否要求客户端使用访问令牌鉴权，默认开启。
  bool mcpAuthEnabled = true;

  /// 移动端访问 token；关闭鉴权时保留，重新开启后可复用。
  String? mcpToken;

  /// 移动端监听地址，仅支持 127.0.0.1 和 0.0.0.0；桌面端忽略此配置。
  String mcpBindAddress = McpListenOptions.anyAddress;

  /// MCP 服务监听端口。为 null/非法时使用默认端口 9127，
  /// 被占用时由服务回退到系统随机端口。
  int? mcpPort;

  /// 桌面端工具栏已固定的快捷功能 id 列表
  static const List<String> defaultToolbarPins = ['requestRewrite', 'requestMap', 'script'];

  final ValueNotifier<List<String>> toolbarPins = ValueNotifier(defaultToolbarPins);

  final File? _configFile;

  AppConfiguration._() : _configFile = null;

  @visibleForTesting
  AppConfiguration.forFile(File file) : _configFile = file;

  /// 单例
  static AppConfiguration? _instance;

  static Future<AppConfiguration> get instance async {
    if (_instance == null) {
      try {
        AppConfiguration configuration = AppConfiguration._();
        await configuration.initConfig();
        _instance = configuration;
      } catch (e) {
        logger.e("load config error: $e");
        _instance = AppConfiguration._();
      }
    }
    return _instance!;
  }

  static AppConfiguration? get current => _instance;

  ThemeMode get themeMode => _theme.mode;

  set themeMode(ThemeMode mode) {
    if (mode == _theme.mode) return;
    _theme.mode = mode;
    globalChange.value = !globalChange.value;
    flushConfig();
  }

  ///Material3
  bool get useMaterial3 => _theme.useMaterial3;

  set useMaterial3(bool value) {
    if (value == useMaterial3) return;
    _theme.useMaterial3 = value;
    globalChange.value = !globalChange.value;
    flushConfig();
  }

  /// 深色模式下使用 AMOLED 纯黑背景
  bool get useAmoled => _theme.useAmoled;

  set useAmoled(bool value) {
    if (value == useAmoled) return;
    _theme.useAmoled = value;
    globalChange.value = !globalChange.value;
    flushConfig();
  }

  Color get themeColor => _theme.themeColor;

  set setThemeColor(String colorName) {
    var color = ColorMapping.colors[colorName];
    if (color == null || color == themeColor) return;

    _theme.color = colorName;
    globalChange.value = !globalChange.value;
    flushConfig();
  }

  ///language
  Locale? get language => _language;

  set language(Locale? locale) {
    if (locale == _language) return;
    _language = locale;
    globalChange.value = !globalChange.value;
    flushConfig();
  }

  bool get use12HourFormat => _use12HourFormat;

  set use12HourFormat(bool value) {
    if (value == _use12HourFormat) return;
    _use12HourFormat = value;
    globalChange.value = !globalChange.value;
    flushConfig();
  }

  Future<File> get _path async {
    if (_configFile != null) return _configFile;
    if (Platforms.isDesktop()) {
      var userHome = Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'];
      return File('$userHome${Platform.pathSeparator}.proxypin${Platform.pathSeparator}ui_config.json');
    }

    final directory = await getApplicationSupportDirectory();
    var file = File('${directory.path}${Platform.pathSeparator}ui_config.json');
    if (!await file.exists()) {
      await file.create();
    }
    return file;
  }

  /// 初始化配置
  Future<void> initConfig() async {
    // 读取配置文件
    var file = await _path;
    logger.d(file);
    var exits = await file.exists();
    if (!exits) {
      return;
    }
    var json = await file.readAsString();
    if (json.isEmpty) {
      return;
    }

    try {
      Map<String, dynamic> config = jsonDecode(json);
      rememberSearch = config['rememberSearch'] ?? false;
      final search = config['trafficSearch'];
      _trafficSearch = rememberSearch && search is Map<String, dynamic> ? search : null;
      var mode = ThemeMode.values.firstWhere(
        (element) => element.name == config['mode'],
        orElse: () => ThemeMode.system,
      );
      _theme = ThemeModel(
        mode: mode,
        useMaterial3: config['useMaterial3'] ?? true,
        useAmoled: config['useAmoled'] ?? false,
      );
      _theme.color = config['themeColor'] ?? "Blue";

      upgradeNoticeV42 = config['upgradeNoticeV42'] ?? true;
      _language = config['language'] == null
          ? null
          : Locale.fromSubtags(languageCode: config['language'], scriptCode: config['languageScript']);
      pipEnabled.value = config['pipEnabled'] ?? true;
      pipIcon.value = config['pipIcon'] ?? false;
      headerViewMode = config['headerViewMode'] ?? "table";
      bottomNavigation = false;
      final cm = config['captureMode'];
      captureModeNotifier.value = cm == 'root' ? 'root' : 'vpn';
      rootBlockQuic = config['rootBlockQuic'] != false;
      rootBlockIpv6 = config['rootBlockIpv6'] != false;
      rootCaptureLan = config['rootCaptureLan'] == true;
      rootHttpProxyFallback = config['rootHttpProxyFallback'] == true;
      if (config['searchHistory'] is List) {
        searchHistory = (config['searchHistory'] as List).map((e) => e.toString()).where((e) => e.trim().isNotEmpty).toList();
      }
      memoryCleanupThreshold = null;
      autoReadEnabled = config['autoReadEnabled'] ?? true;
      clearConfirm = config['clearConfirm'] ?? false;
      _use12HourFormat = config['use12HourFormat'] ?? false;

      windowSize = config['windowSize'] == null
          ? null
          : Size(config['windowSize']['width'], config['windowSize']['height']);
      windowPosition = config['windowPosition'] == null
          ? null
          : Offset(config['windowPosition']['dx'], config['windowPosition']['dy']);
      final positionScale = config['windowPositionScale'];
      windowPositionScale = positionScale is num ? positionScale.toDouble() : null;
      if (config['panelRatio'] != null) {
        panelRatio = config['panelRatio'];
      }
      minimizeToTray = config['minimizeToTray'];

      mcpEnabled = config['mcpEnabled'] ?? false;
      mcpRedactEnabled = config['mcpRedactEnabled'] ?? true;
      mcpAuthEnabled = config['mcpAuthEnabled'] ?? true;
      mcpToken = config['mcpToken'] as String?;
      mcpBindAddress = McpListenOptions.normalizeAddress(config['mcpBindAddress']);
      var port = config['mcpPort'];
      mcpPort = port is int && port > 0 && port <= 65535 ? port : null;
      var pins = config['toolbarPins'];
      if (pins is List) {
        toolbarPins.value = pins.map((e) => e.toString()).toList();
      }
      if (!rememberSearch && config.containsKey('trafficSearch')) {
        await flushConfig();
      }
    } catch (e) {
      logger.e(e);
    }
  }

  /// 是否正在写入
  Future<void>? _writing;
  bool _writePending = false;

  /// 刷新配置文件
  Future<void> flushConfig() {
    _writePending = true;
    return _writing ??= _writeConfig();
  }

  Future<void> _writeConfig() async {
    try {
      final file = await _path;
      if (!await file.exists()) await file.create(recursive: true);
      // A search edit or clear can arrive while another preference is being written.
      while (_writePending) {
        _writePending = false;
        await file.writeAsString(jsonEncode(toJson()));
      }
    } finally {
      _writing = null;
    }
  }

  Map<String, dynamic> toJson() {
    return {
      if (rememberSearch && _trafficSearch != null) 'trafficSearch': _trafficSearch,
      'mode': _theme.mode.name,
      'themeColor': _theme.color,
      'useMaterial3': _theme.useMaterial3,
      'useAmoled': _theme.useAmoled,
      'upgradeNoticeV42': upgradeNoticeV42,
      "language": _language?.languageCode,
      "languageScript": _language?.scriptCode,
      "headerViewMode": headerViewMode,
      "autoReadEnabled": autoReadEnabled,
      "clearConfirm": clearConfirm,
      'rememberSearch': rememberSearch,
      if (searchHistory.isNotEmpty) 'searchHistory': searchHistory,
      "use12HourFormat": _use12HourFormat,
      if (memoryCleanupThreshold != null) 'memoryCleanupThreshold': memoryCleanupThreshold,
      if (Platforms.isMobile()) 'pipEnabled': pipEnabled.value,
      if (Platforms.isMobile()) 'pipIcon': pipIcon.value ? true : null,
      if (Platforms.isMobile()) 'bottomNavigation': bottomNavigation,
      if (Platforms.isMobile()) 'captureMode': captureMode,
      if (Platforms.isMobile()) 'rootBlockQuic': rootBlockQuic,
      if (Platforms.isMobile()) 'rootBlockIpv6': rootBlockIpv6,
      if (Platforms.isMobile()) 'rootCaptureLan': rootCaptureLan,
      if (Platforms.isMobile()) 'rootHttpProxyFallback': rootHttpProxyFallback,
      if (Platforms.isDesktop())
        "windowSize": windowSize == null ? null : {"width": windowSize?.width, "height": windowSize?.height},
      if (Platforms.isDesktop())
        "windowPosition": windowPosition == null ? null : {"dx": windowPosition?.dx, "dy": windowPosition?.dy},
      if (Platform.isWindows) 'windowPositionScale': windowPositionScale,
      if (Platforms.isDesktop()) 'panelRatio': panelRatio,
      if (Platforms.isDesktop()) 'minimizeToTray': minimizeToTray,
      if (Platforms.isDesktop()) 'toolbarPins': toolbarPins.value,
      // MCP 配置所有平台都写入
      'mcpEnabled': mcpEnabled,
      'mcpRedactEnabled': mcpRedactEnabled,
      'mcpAuthEnabled': mcpAuthEnabled,
      if (mcpToken != null) 'mcpToken': mcpToken,
      'mcpBindAddress': mcpBindAddress,
      if (mcpPort != null) 'mcpPort': mcpPort,
    };
  }
}
