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

import 'package:proxypin/network/channel/host_port.dart';
import 'package:proxypin/network/util/file_read.dart';
import 'package:proxypin/network/components/api_filter.dart';
import 'package:proxypin/network/components/host_filter.dart';
import 'package:proxypin/network/util/cert/emudhra.dart';
import 'package:proxypin/network/util/logger.dart';
import 'package:proxypin/network/util/system_proxy.dart';
import 'package:proxypin/utils/platform.dart';

class Configuration {
  ///代理相关配置
  int port = 9099;

  //是否启用https抓包
  bool enableSsl = Platforms.isMobile();

  //是否设置系统代理
  bool enableSystemProxy = true;

  //代理忽略域名
  String proxyPassDomains = SystemProxy.proxyPassDomains;

  //enabled socks5 proxy
  bool enableSocks5 = true;

  //仅允许本机连接; 移动端默认开启, 桌面端保留局域网调试能力
  bool bindLocalOnly = Platforms.isMobile();

  //外部代理
  ProxyInfo? externalProxy;

  //白名单应用
  List<String> appWhitelist = [];

  //白名单应用是否启用
  bool appWhitelistEnabled = true;

  //应用黑名单
  List<String>? appBlacklist;

  //远程连接 不持久化保存
  String? remoteHost;

  bool enabledHttp2 = false; // 是否启用http2

  //历史记录缓存时间
  int historyCacheTime = 0;

  //默认是否启动
  bool startup = false;

  //旧客户端兼容 CA 链; 默认关闭, 不影响普通 ProxyPin CA
  String _emudhraChain = EmudhraChains.off;
  final StreamController<String> _emudhraChainChanges = StreamController<String>.broadcast();

  // CVE-2026-114015: 对旧版 Apple 客户端下发畸形叶子 + 目标真实证书链; 默认关闭
  bool boringfail = false;

  String get emudhraChain => _emudhraChain;

  Stream<String> get emudhraChainChanges => _emudhraChainChanges.stream;

  set emudhraChain(String? value) {
    var chainId = EmudhraChains.normalize(value);
    var changed = chainId != _emudhraChain;
    _emudhraChain = chainId;
    if (changed) {
      _emudhraChainChanges.add(chainId);
    }
  }

  /// 生成、重置或导入普通 CA 后关闭兼容链, 避免实际签名者与当前 CA 不一致
  Future<void> clearLegacyChain() async {
    if (_emudhraChain == EmudhraChains.off) {
      return;
    }
    emudhraChain = EmudhraChains.off;
    await flushConfig();
  }

  Configuration._();

  /// 单例
  static Configuration? _instance;

  static Future<Configuration> get instance async {
    if (_instance == null) {
      try {
        var loadConfig = await _loadConfig();
        _instance = Configuration.fromJson(loadConfig);
      } catch (e) {
        logger.e('初始化配置失败', error: e, stackTrace: StackTrace.current);
        _instance = Configuration._();
      }
    }
    return _instance!;
  }

  /// 加载配置
  Configuration.fromJson(Map<String, dynamic> config) {
    port = config['port'] ?? port;
    enableSsl = config['enableSsl'] == true;
    startup = config['startup'] ?? Platforms.isDesktop();
    enableSystemProxy = config['enableSystemProxy'] ?? (config['enableDesktop'] ?? true);
    enableSocks5 = config['enableSocks5'] ?? true;
    bindLocalOnly = config['bindLocalOnly'] is bool ? config['bindLocalOnly'] : Platforms.isMobile();
    enabledHttp2 = config['enabledHttp2'] ?? false;
    boringfail = config['boringfail'] == true;

    //兼容旧 PR 的布尔开关; 新配置以 emudhraChain 为准, 未知值安全关闭
    var configuredChain = config['emudhraChain'];
    String? legacyChain = configuredChain is String ? configuredChain : null;
    if (configuredChain == null && config['enableEmudhra'] == true) {
      legacyChain = EmudhraChains.auto;
    }
    emudhraChain = legacyChain;

    proxyPassDomains = config['proxyPassDomains'] ?? SystemProxy.proxyPassDomains;
    historyCacheTime = config['historyCacheTime'] ?? 0;
    if (config['externalProxy'] != null) {
      externalProxy = ProxyInfo.fromJson(config['externalProxy']);
    }
    appWhitelist = List<String>.from(config['appWhitelist'] ?? []);
    appWhitelistEnabled = config['appWhitelistEnabled'] ?? true;
    appBlacklist = config['appBlacklist'] == null ? null : List<String>.from(config['appBlacklist']);
    HostFilter.whitelist.load(config['whitelist']);
    HostFilter.blacklist.load(config['blacklist']);
    ApiFilter.whitelist.load(config['apiWhitelist']);
    ApiFilter.blacklist.load(config['apiBlacklist']);
  }

  /// 配置文件
  static Future<File> configFile() async {
    var separator = Platform.pathSeparator;
    var home = await FileRead.homeDir();
    return File("${home.path}${separator}config.cnf");
  }

  /// 刷新配置文件
  Future<void> flushConfig() async {
    var file = await configFile();
    var exists = await file.exists();
    if (!exists) {
      file = await file.create(recursive: true);
    }
    HostFilter.whitelist.toJson();
    HostFilter.blacklist.toJson();
    var json = jsonEncode(toJson());
    logger.d('Refresh configuration file $runtimeType ${toJson()}');
    file.writeAsString(json);
  }

  /// 加载配置文件
  static Future<Map<String, dynamic>> _loadConfig() async {
    var file = await configFile();
    var exits = await file.exists();
    if (!exits) {
      return {};
    }

    Map<String, dynamic> config = jsonDecode(await file.readAsString());
    logger.i('加载配置文件 [$file]');
    return config;
  }

  Map<String, dynamic> toJson() {
    return {
      'port': port,
      'enableSsl': enableSsl,
      'startup': startup,
      'enableSystemProxy': enableSystemProxy,
      'enableSocks5': enableSocks5,
      'bindLocalOnly': bindLocalOnly,
      'proxyPassDomains': proxyPassDomains,
      'externalProxy': externalProxy?.toJson(),
      'appWhitelist': appWhitelist,
      'appWhitelistEnabled': appWhitelistEnabled,
      'appBlacklist': appBlacklist,
      'historyCacheTime': historyCacheTime,
      'enabledHttp2': enabledHttp2,
      'emudhraChain': emudhraChain,
      'boringfail': boringfail,
      'whitelist': HostFilter.whitelist.toJson(),
      'blacklist': HostFilter.blacklist.toJson(),
      'apiWhitelist': ApiFilter.whitelist.toJson(),
      'apiBlacklist': ApiFilter.blacklist.toJson(),
    };
  }
}
