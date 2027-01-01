/*
 * Copyright 2023 Hongen Wang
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
import 'package:flutter/material.dart';
import 'package:proxypin/l10n/app_localizations.dart';
import 'package:proxypin/native/installed_apps.dart';
import 'package:proxypin/native/vpn.dart';
import 'package:proxypin/network/bin/configuration.dart';
import 'package:proxypin/network/bin/server.dart';
import 'package:proxypin/ui/component/widgets.dart';
import 'package:proxypin/utils/task.dart';

///应用过滤名单类型
enum _AppFilterMode { whitelist, blacklist }

///应用白名单 目前只支持安卓 ios没办法获取安装的列表
///@author wang
class AppWhitelist extends StatelessWidget {
  final ProxyServer proxyServer;

  const AppWhitelist({super.key, required this.proxyServer});

  @override
  Widget build(BuildContext context) {
    return _AppSwitchListPage(proxyServer: proxyServer, mode: _AppFilterMode.whitelist);
  }
}

///应用黑名单
class AppBlacklist extends StatelessWidget {
  final ProxyServer proxyServer;

  const AppBlacklist({super.key, required this.proxyServer});

  @override
  Widget build(BuildContext context) {
    return _AppSwitchListPage(proxyServer: proxyServer, mode: _AppFilterMode.blacklist);
  }
}

///应用名单统一页面：列出全部已安装应用，每行独立开关，打开即加入白/黑名单。
class _AppSwitchListPage extends StatefulWidget {
  final ProxyServer proxyServer;
  final _AppFilterMode mode;

  const _AppSwitchListPage({required this.proxyServer, required this.mode});

  @override
  State<_AppSwitchListPage> createState() => _AppSwitchListPageState();
}

class _AppSwitchListPageState extends State<_AppSwitchListPage> {
  /// 包名 -> 图标 Future，滚动复用时避免重复请求原生侧；
  /// 沿用原选择页的 static 缓存与退出延迟清理，短时间频繁进出可复用。
  static final Map<String, Future<AppInfo>> _iconFutureCache = {};
  static const String _iconCacheReleaseTag = "AppSwitchListPage_iconCache_release";

  late final Configuration configuration = widget.proxyServer.configuration;
  late final bool isWhitelist = widget.mode == _AppFilterMode.whitelist;

  bool changed = false;
  bool isLoading = true;
  bool appsLoaded = false;
  bool showSystemApps = false;
  String? keyword;
  List<AppInfo> appInfoList = [];

  AppLocalizations get localizations => AppLocalizations.of(context)!;

  /// 当前模式对应的包名列表（黑名单惰性初始化）
  List<String> get selectedPackages =>
      isWhitelist ? configuration.appWhitelist : configuration.appBlacklist!;

  @override
  void initState() {
    super.initState();
    // 重新进入时撤销上一次退出安排的缓存清理，复用图标缓存。
    DelayedTask().cancel(_iconCacheReleaseTag);
    if (!isWhitelist) {
      configuration.appBlacklist ??= <String>[];
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!appsLoaded) {
      appsLoaded = true;
      _loadApps();
    }
  }

  /// 加载已安装应用，并合并名单中存在但当前安装列表缺失的包（系统应用被过滤或已卸载），
  /// 否则这些已选项会从页面消失、无法关闭。
  Future<void> _loadApps() async {
    bool isCN = Localizations.localeOf(context) == const Locale.fromSubtags(languageCode: 'zh');
    final installed = await InstalledApps.getInstalledApps(false, includeSystemApps: showSystemApps);
    final installedPackages = installed.map((app) => app.packageName).toSet();

    final missingPackages =
        selectedPackages.where((packageName) => !installedPackages.contains(packageName)).toList();
    final missingApps = await Future.wait(missingPackages.map((packageName) => InstalledApps.getAppInfo(packageName)
        .catchError((e) =>
            AppInfo(name: isCN ? "未知应用" : "Unknown app", packageName: packageName, inValid: true))));

    if (!mounted) return;
    setState(() {
      appInfoList = [...installed, ...missingApps];
      isLoading = false;
    });
  }

  @override
  void dispose() {
    // 退出后延迟清理图标缓存，短时间内再次进入可直接复用。
    DelayedTask().debounce(_iconCacheReleaseTag, const Duration(seconds: 60), () {
      _iconFutureCache.clear();
    });
    if (changed) {
      configuration.flushConfig();
      if (Vpn.isVpnStarted) {
        Vpn.restartVpn("127.0.0.1", widget.proxyServer.port, configuration);
      }
    }
    super.dispose();
  }

  void _onToggle(AppInfo appInfo, bool value) {
    final packageName = appInfo.packageName;
    if (packageName == null) return;
    setState(() {
      if (value) {
        if (!selectedPackages.contains(packageName)) {
          selectedPackages.add(packageName);
        }
      } else {
        selectedPackages.remove(packageName);
      }
      changed = true;
    });
  }

  void _clearInvalidApps() {
    if (selectedPackages.isEmpty) return;
    setState(() {
      appInfoList.removeWhere((appInfo) {
        if (appInfo.inValid == true) {
          selectedPackages.remove(appInfo.packageName);
          return true;
        }
        return false;
      });
      changed = true;
    });
  }

  void _toggleSystemApps() {
    setState(() {
      showSystemApps = !showSystemApps;
    });
    _loadApps();
  }

  List<AppInfo> _visibleApps() {
    if (keyword == null || keyword!.trim().isEmpty) {
      return appInfoList;
    }
    return appInfoList
        .where((element) =>
            (element.name ?? "").toLowerCase().contains(keyword!) ||
            (element.packageName ?? "").toLowerCase().contains(keyword!))
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    bool isCN = Localizations.localeOf(context) == const Locale.fromSubtags(languageCode: 'zh');
    final visibleApps = _visibleApps();

    return Scaffold(
        appBar: AppBar(
          title: TextField(
            decoration: InputDecoration(
              hintText: isCN ? "请输入应用名或包名" : "Please enter the application or package name",
              border: InputBorder.none,
              hintStyle: TextStyle(color: Colors.grey.shade500),
              suffixIcon: IconButton(
                color: showSystemApps ? Theme.of(context).colorScheme.primary : null,
                icon: const Icon(Icons.visibility_outlined),
                tooltip: isCN ? "显示系统应用" : "Show system apps",
                onPressed: _toggleSystemApps,
              ),
            ),
            onChanged: (String value) {
              keyword = value.toLowerCase();
              setState(() {});
            },
          ),
          actions: [
            IconButton(
              tooltip: isCN ? '清除失效应用' : 'clear invalid apps',
              onPressed: _clearInvalidApps,
              icon: const Icon(Icons.cleaning_services_outlined),
            ),
          ],
        ),
        body: Column(children: [
          if (isWhitelist) ...[
            const SizedBox(height: 5),
            SwitchWidget(
                value: configuration.appWhitelistEnabled,
                title: localizations.enable,
                subtitle: localizations.appWhitelistDescribe,
                onChanged: (val) {
                  changed = true;
                  configuration.appWhitelistEnabled = val;
                  configuration.flushConfig();
                }),
            if (configuration.appWhitelist.isEmpty)
              Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                  child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                          isCN
                              ? "未设置白名单应用时会对所有应用抓包"
                              : "When no whitelist application is set, all applications will be captured",
                          style: const TextStyle(color: Colors.grey, fontSize: 12)))),
          ],
          Expanded(
              child: RefreshIndicator(
                  onRefresh: _loadApps,
                  child: isLoading
                      ? const Center(child: CircularProgressIndicator())
                      : visibleApps.isEmpty
                          ? Center(
                              child: Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 15),
                                  child: Text(
                                      keyword != null && keyword!.trim().isNotEmpty
                                          ? (isCN ? "无匹配应用" : "No matching applications")
                                          : localizations.emptyData,
                                      style: const TextStyle(color: Colors.grey))))
                          : ListView.builder(
                              itemCount: visibleApps.length,
                              itemBuilder: (BuildContext context, int index) {
                                AppInfo appInfo = visibleApps[index];
                                final packageName = appInfo.packageName;
                                return SwitchListTile(
                                  secondary: _AppIcon(appInfo: appInfo, iconCache: _iconFutureCache),
                                  title: Text(appInfo.name ?? ""),
                                  subtitle: Text(packageName ?? ""),
                                  value: packageName != null && selectedPackages.contains(packageName),
                                  onChanged: (value) => _onToggle(appInfo, value),
                                );
                              },
                            ))),
        ]));
  }
}

/// 应用图标：优先使用列表已携带的图标，否则按包名惰性拉取并缓存。
class _AppIcon extends StatelessWidget {
  final AppInfo appInfo;
  final Map<String, Future<AppInfo>> iconCache;

  const _AppIcon({required this.appInfo, required this.iconCache});

  @override
  Widget build(BuildContext context) {
    final icon = appInfo.icon;
    if (icon != null && icon.isNotEmpty) {
      return Image.memory(icon);
    }

    final packageName = appInfo.packageName;
    if (packageName == null || packageName.isEmpty) {
      return const Icon(Icons.question_mark);
    }

    final future = iconCache.putIfAbsent(
      packageName,
      () => InstalledApps.getAppInfo(packageName),
    );

    return FutureBuilder<AppInfo>(
      future: future,
      builder: (BuildContext context, AsyncSnapshot<AppInfo> snapshot) {
        final loadedIcon = snapshot.data?.icon;
        if (loadedIcon != null && loadedIcon.isNotEmpty) {
          return Image.memory(loadedIcon);
        }

        if (snapshot.hasError) {
          return const Icon(Icons.question_mark);
        }

        return const SizedBox(
          width: 24,
          height: 24,
          child: Center(
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        );
      },
    );
  }
}
