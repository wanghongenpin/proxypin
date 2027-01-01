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
  /// 实例级缓存，页面销毁即释放其中持有的图标字节。
  final Map<String, Future<AppInfo>> iconFutureCache = {};

  late final Configuration configuration = widget.proxyServer.configuration;
  late final bool isWhitelist = widget.mode == _AppFilterMode.whitelist;

  bool changed = false;
  bool isLoading = true;
  bool appsLoaded = false;
  bool showSystemApps = false;
  bool loadError = false;
  String? keyword;
  List<AppInfo> appInfoList = [];

  /// 加载请求序号，快速切换「显示系统应用」时只接受最后一次结果，避免乱序覆盖。
  int _loadSeq = 0;

  AppLocalizations get localizations => AppLocalizations.of(context)!;

  /// 当前模式对应的包名列表（黑名单惰性初始化）
  List<String> get selectedPackages =>
      isWhitelist ? configuration.appWhitelist : configuration.appBlacklist!;

  @override
  void initState() {
    super.initState();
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
    final int seq = ++_loadSeq;
    bool isCN = Localizations.localeOf(context) == const Locale.fromSubtags(languageCode: 'zh');
    try {
      final installed = await InstalledApps.getInstalledApps(false, includeSystemApps: showSystemApps);
      final installedPackages = installed.map((app) => app.packageName).toSet();

      final missingPackages =
          selectedPackages.where((packageName) => !installedPackages.contains(packageName)).toList();
      final missingApps = await Future.wait(missingPackages.map((packageName) => InstalledApps.getAppInfo(packageName)
          .catchError((e) =>
              AppInfo(name: isCN ? "未知应用" : "Unknown app", packageName: packageName, inValid: true))));

      // 期间又发起了更新的请求，丢弃本次过期结果。
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        appInfoList = [...installed, ...missingApps];
        isLoading = false;
        loadError = false;
      });
    } catch (e) {
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        isLoading = false;
        // 已有列表时（如后台刷新失败）保留旧数据，仅首次加载才展示整页错误。
        loadError = appInfoList.isEmpty;
      });
    }
  }

  @override
  void dispose() {
    // 使在途加载/图标回调失效，避免销毁后 setState。
    _loadSeq++;
    iconFutureCache.clear();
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
    // 保留当前列表，新数据返回后整体替换；序号机制保证快速连点只采用最后一次结果。
    setState(() => showSystemApps = !showSystemApps);
    _loadApps();
  }

  void _retry() {
    setState(() {
      isLoading = true;
      loadError = false;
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

    return Scaffold(
        appBar: AppBar(
          title: Text(isWhitelist ? localizations.appWhitelist : localizations.appBlacklist,
              style: const TextStyle(fontSize: 16)),
          bottom: PreferredSize(
              preferredSize: const Size.fromHeight(56),
              child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: TextField(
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
                  ))),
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
            // 始终保留可滚动后代，使加载/出错/空态下也能下拉重试；
            // 刷新时不替换整棵列表，避免丢失滚动位置。
            child: _buildScrollBody(isCN),
          )),
        ]));
  }

  Widget _buildScrollBody(bool isCN) {
    if (isLoading && appInfoList.isEmpty) {
      return ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: const [SizedBox(height: 240), Center(child: CircularProgressIndicator())]);
    }

    if (loadError && appInfoList.isEmpty) {
      return ListView(physics: const AlwaysScrollableScrollPhysics(), children: [
        const SizedBox(height: 200),
        Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.error_outline, color: Colors.grey, size: 40),
          const SizedBox(height: 8),
          Text(isCN ? "应用列表加载失败" : "Failed to load applications",
              style: const TextStyle(color: Colors.grey)),
          TextButton(onPressed: _retry, child: Text(localizations.refresh)),
        ]))
      ]);
    }

    final visibleApps = _visibleApps();
    if (visibleApps.isEmpty) {
      return ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            const SizedBox(height: 240),
            Center(
                child: Text(
                    keyword != null && keyword!.trim().isNotEmpty
                        ? (isCN ? "无匹配应用" : "No matching applications")
                        : localizations.emptyData,
                    style: const TextStyle(color: Colors.grey)))
          ]);
    }

    return ListView.builder(
      physics: const AlwaysScrollableScrollPhysics(),
      itemCount: visibleApps.length,
      itemBuilder: (BuildContext context, int index) {
        AppInfo appInfo = visibleApps[index];
        final packageName = appInfo.packageName;
        return SwitchListTile(
          secondary: _AppIcon(appInfo: appInfo, iconCache: iconFutureCache),
          title: Text(appInfo.name ?? ""),
          subtitle: Text(packageName ?? ""),
          value: packageName != null && selectedPackages.contains(packageName),
          onChanged: (value) => _onToggle(appInfo, value),
        );
      },
    );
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
