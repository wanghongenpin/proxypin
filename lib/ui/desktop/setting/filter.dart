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
import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:proxypin/l10n/app_localizations.dart';
import 'package:flutter_toastr/flutter_toastr.dart';
import 'package:proxypin/network/bin/configuration.dart';
import 'package:proxypin/network/components/api_filter.dart';
import 'package:proxypin/network/components/host_filter.dart';
import 'package:proxypin/network/util/logger.dart';
import 'package:proxypin/network/util/url_pattern.dart';
import 'package:proxypin/ui/component/domain_add_dialog.dart';
import 'package:proxypin/ui/component/utils.dart';
import 'package:proxypin/ui/component/widgets.dart';

/// @author wanghongen
/// 2023/10/8
class FilterDialog extends StatefulWidget {
  final Configuration configuration;

  const FilterDialog({super.key, required this.configuration});

  @override
  State<FilterDialog> createState() => _FilterDialogState();
}

class _FilterDialogState extends State<FilterDialog> {
  final ValueNotifier<bool> hostEnableNotifier = ValueNotifier(false);

  AppLocalizations get localizations => AppLocalizations.of(context)!;

  @override
  void dispose() {
    hostEnableNotifier.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 小窗口下收缩对话框，避免固定 720x600 被屏幕约束后内部 RenderFlex 溢出
    final screenSize = MediaQuery.sizeOf(context);
    final dialogWidth = (screenSize.width - 48).clamp(360.0, 720.0).toDouble();
    final dialogHeight = (screenSize.height - 96).clamp(430.0, 600.0).toDouble();

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10.0)),
      titlePadding: const EdgeInsets.only(left: 20, top: 10, right: 15),
      contentPadding: const EdgeInsets.only(left: 20, right: 20, bottom: 10),
      title: Row(
        children: [
          const Expanded(child: SizedBox()),
          Text(localizations.filter, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w500)),
          const Expanded(child: SizedBox()),
          Align(alignment: Alignment.topRight, child: CloseButton()),
        ],
      ),
      content: SizedBox(
        width: dialogWidth,
        height: dialogHeight,
        child: DefaultTabController(
          length: 2,
          child: Column(
            children: [
              TabBar(
                tabs: [
                  Tab(text: localizations.domainFilter),
                  Tab(text: localizations.apiFilter),
                ],
              ),
              Expanded(child: TabBarView(children: [_domainTab(), _apiTab()])),
            ],
          ),
        ),
      ),
    );
  }

  /// 域名过滤：工作在 CONNECT/SNI 层，不解密流量。
  Widget _domainTab() {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Flex(
        direction: Axis.horizontal,
        children: [
          Expanded(
            flex: 1,
            child: DomainFilter(
              title: localizations.domainWhitelist,
              subtitle: localizations.domainWhitelistDescribe,
              hostList: HostFilter.whitelist,
              configuration: widget.configuration,
              hostEnableNotifier: hostEnableNotifier,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            flex: 1,
            child: DomainFilter(
              title: localizations.domainBlacklist,
              subtitle: localizations.domainBlacklistDescribe,
              hostList: HostFilter.blacklist,
              configuration: widget.configuration,
              hostEnableNotifier: hostEnableNotifier,
            ),
          ),
        ],
      ),
    );
  }

  /// API 过滤：解密后按完整 URL/路径匹配，只控制是否记录。
  Widget _apiTab() {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Flex(
        direction: Axis.horizontal,
        children: [
          Expanded(
            flex: 1,
            child: DomainFilter(
              title: localizations.apiWhitelist,
              subtitle: localizations.apiWhitelistDescribe,
              hostList: ApiFilter.whitelist,
              configuration: widget.configuration,
              hostEnableNotifier: hostEnableNotifier,
              entryLabel: localizations.urlOrPath,
              entryHint: 'https://api.example.com/v1/*',
              listHeader: 'URL',
              exportFileName: 'api-filters.config',
              displayBuilder: UrlPattern.toWildcard,
              compiler: (value) => UrlPattern.toRegExp(value),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            flex: 1,
            child: DomainFilter(
              title: localizations.apiBlacklist,
              subtitle: localizations.apiBlacklistDescribe,
              hostList: ApiFilter.blacklist,
              configuration: widget.configuration,
              hostEnableNotifier: hostEnableNotifier,
              entryLabel: localizations.urlOrPath,
              entryHint: 'https://api.example.com/v1/*',
              listHeader: 'URL',
              exportFileName: 'api-filters.config',
              displayBuilder: UrlPattern.toWildcard,
              compiler: (value) => UrlPattern.toRegExp(value),
            ),
          ),
        ],
      ),
    );
  }
}

class DomainFilter extends StatefulWidget {
  final String title;
  final String subtitle;
  final HostList hostList;
  final Configuration configuration;
  final ValueNotifier<bool> hostEnableNotifier;

  /// Add/edit dialog field customization (API filter).
  final String? entryLabel;
  final String? entryHint;
  final String Function(String pattern)? displayBuilder;
  final RegExp Function(String value)? compiler;

  /// List column header and export file name.
  final String? listHeader;
  final String? exportFileName;

  const DomainFilter({
    super.key,
    required this.title,
    required this.subtitle,
    required this.hostList,
    required this.hostEnableNotifier,
    required this.configuration,
    this.entryLabel,
    this.entryHint,
    this.displayBuilder,
    this.compiler,
    this.listHeader,
    this.exportFileName,
  });

  @override
  State<StatefulWidget> createState() {
    return _DomainFilterState();
  }
}

class _DomainFilterState extends State<DomainFilter> {
  bool changed = false;

  AppLocalizations get localizations => AppLocalizations.of(context)!;

  @override
  void dispose() {
    if (changed) {
      widget.configuration.flushConfig();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        ListTile(
          title: Text(widget.title),
          isThreeLine: true,
          subtitle: Text(widget.subtitle, style: const TextStyle(fontSize: 12)),
          titleAlignment: ListTileTitleAlignment.center,
        ),
        Row(
          children: [
            const SizedBox(width: 8),
            Text(localizations.enable),
            const SizedBox(width: 10),
            SwitchWidget(
              scale: 0.75,
              value: widget.hostList.enabled,
              onChanged: (value) {
                widget.hostList.enabled = value;
                changed = true;
              },
            ),
            const Expanded(child: SizedBox()),
            TextButton.icon(icon: const Icon(Icons.add, size: 18), onPressed: add, label: Text(localizations.add)),
            const SizedBox(width: 5),
            TextButton.icon(
              icon: const Icon(Icons.input_rounded, size: 18),
              onPressed: import,
              label: Text(localizations.import),
            ),
            const SizedBox(width: 5),
          ],
        ),
        Expanded(
          child: DomainList(
            widget.hostList,
            onChange: () => changed = true,
            headerLabel: widget.listHeader,
            exportFileName: widget.exportFileName,
            displayBuilder: widget.displayBuilder,
            entryLabel: widget.entryLabel,
            entryHint: widget.entryHint,
            compiler: widget.compiler,
          ),
        ),
      ],
    );
  }

  //导入
  Future<void> import() async {
    final file = await FilePicker.pickFile(
      allowedExtensions: ['config'],
      type: FileType.custom,
      initialDirectory: "/Downloads",
    );
    if (file == null) {
      return;
    }

    try {
      List json = jsonDecode(await file.xFile.readAsString());
      for (var item in json) {
        widget.hostList.add(item);
      }

      changed = true;
      if (mounted) {
        FlutterToastr.show(localizations.importSuccess, context);
      }
      setState(() {});
    } catch (e, t) {
      logger.e('导入失败 $file', error: e, stackTrace: t);
      if (mounted) {
        FlutterToastr.show("${localizations.importFailed} $e", context);
      }
    }
  }

  void add() {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext context) => DomainAddDialog(
        hostList: widget.hostList,
        labelText: widget.entryLabel,
        hintText: widget.entryHint,
        displayBuilder: widget.displayBuilder,
        compiler: widget.compiler,
      ),
    ).then((value) {
      if (value != null) {
        setState(() {
          changed = true;
        });
      }
    });
  }
}

///域名/API 规则列表
class DomainList extends StatefulWidget {
  final HostList hostList;
  final Function onChange;
  final String? headerLabel;
  final String? exportFileName;
  final String Function(String pattern)? displayBuilder;
  final String? entryLabel;
  final String? entryHint;
  final RegExp Function(String value)? compiler;

  const DomainList(
    this.hostList, {
    super.key,
    required this.onChange,
    this.headerLabel,
    this.exportFileName,
    this.displayBuilder,
    this.entryLabel,
    this.entryHint,
    this.compiler,
  });

  @override
  State<StatefulWidget> createState() => _DomainListState();
}

class _DomainListState extends State<DomainList> {
  Map<int, bool> selected = {};

  AppLocalizations get localizations => AppLocalizations.of(context)!;
  bool isPressed = false;
  Offset? lastPressPosition;
  bool changed = false;
  bool _isSecondaryTapHandled = false;

  void onChanged() {
    changed = true;
    widget.onChange.call();
  }

  String _display(String pattern) => widget.displayBuilder?.call(pattern) ?? pattern.replaceAll(".*", "*");

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onSecondaryTapDown: (details) => showGlobalMenu(details.globalPosition),
      onTapDown: (details) {
        if (selected.isEmpty) {
          return;
        }

        if (HardwareKeyboard.instance.isMetaPressed || HardwareKeyboard.instance.isControlPressed) {
          return;
        }
        setState(() {
          selected.clear();
        });
      },
      child: Listener(
        onPointerUp: (event) => isPressed = false,
        onPointerDown: (event) {
          lastPressPosition = event.localPosition;
          if (event.buttons == kPrimaryMouseButton) {
            isPressed = true;
          }
        },
        child: Container(
          padding: const EdgeInsets.only(top: 10),
          decoration: BoxDecoration(border: Border.all(color: Colors.grey.withValues(alpha: 0.2))),
          child: SingleChildScrollView(
            child: Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.start,
                  children: [
                    Container(width: 15),
                    Expanded(child: Text(widget.headerLabel ?? localizations.domain)),
                  ],
                ),
                const Divider(thickness: 0.5),
                Column(children: rows(widget.hostList.list)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> rows(List<RegExp> list) {
    var primaryColor = Theme.of(context).colorScheme.primary;

    return List.generate(list.length, (index) {
      return InkWell(
        highlightColor: Colors.transparent,
        splashColor: Colors.transparent,
        hoverColor: primaryColor.withValues(alpha: 0.3),
        onSecondaryTapDown: (details) => showMenus(details, index),
        //right click menus
        onDoubleTap: () => showEdit(index),
        onHover: (hover) {
          if (isPressed && selected[index] != true) {
            setState(() {
              selected[index] = true;
            });
          }
        },
        onTap: () {
          if (HardwareKeyboard.instance.isMetaPressed || HardwareKeyboard.instance.isControlPressed) {
            setState(() {
              selected[index] = !(selected[index] ?? false);
            });
            return;
          }
          if (selected.isEmpty) {
            return;
          }
          setState(() {
            selected.clear();
          });
        },
        child: Container(
          color: selected[index] == true
              ? primaryColor.withValues(alpha: 0.6)
              : index.isEven
              ? Colors.grey.withValues(alpha: 0.1)
              : null,
          height: 38,
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(
            children: [
              const SizedBox(width: 15),
              Expanded(child: Text(_display(list[index].pattern), style: const TextStyle(fontSize: 14))),
            ],
          ),
        ),
      );
    });
  }

  //导出
  Future<void> export(List<int> indexes) async {
    if (indexes.isEmpty) return;

    String fileName = widget.exportFileName ?? 'host-filters.config';
    var list = [];
    for (var index in indexes) {
      list.add(_display(widget.hostList.list[index].pattern));
    }
    final saved = (await FilePicker.saveFile(fileName: fileName, bytes: utf8.encode(jsonEncode(list))));
    if (saved == null) {
      return;
    }

    if (mounted) {
      FlutterToastr.show(localizations.exportSuccess, context);
    }
  }

  //删除
  Future<void> remove(List<int> indexes) async {
    if (indexes.isEmpty) return;
    return showConfirmDialog(
      context,
      content: localizations.requestRewriteDeleteConfirm(indexes.length),
      onConfirm: () async {
        widget.hostList.removeIndex(indexes);
        onChanged();
        setState(() {
          selected.clear();
        });
        if (mounted) FlutterToastr.show(localizations.deleteSuccess, context);
      },
    );
  }

  showEdit([int? index]) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext context) {
        return DomainAddDialog(
          hostList: widget.hostList,
          index: index,
          labelText: widget.entryLabel,
          hintText: widget.entryHint,
          displayBuilder: widget.displayBuilder,
          compiler: widget.compiler,
        );
      },
    ).then((value) {
      if (value != null) {
        setState(() {
          onChanged();
        });
      }
    });
  }

  showGlobalMenu(Offset offset) {
    if (_isSecondaryTapHandled) {
      return;
    }

    showContextMenu(
      context,
      offset,
      items: [
        PopupMenuItem(height: 35, child: Text(localizations.newBuilt), onTap: () => showEdit()),
        PopupMenuItem(
          height: 35,
          enabled: selected.isNotEmpty,
          child: Text(localizations.export),
          onTap: () => export(selected.keys.toList()),
        ),
        const PopupMenuDivider(),
        PopupMenuItem(
          height: 35,
          enabled: selected.isNotEmpty,
          child: Text(localizations.deleteSelect),
          onTap: () => remove(selected.keys.toList()),
        ),
      ],
    );
  }

  //点击菜单
  showMenus(TapDownDetails details, int index) {
    if (selected.isNotEmpty) {
      showGlobalMenu(details.globalPosition);
      return;
    }

    _isSecondaryTapHandled = true;
    setState(() {
      selected[index] = true;
    });

    showContextMenu(
      context,
      details.globalPosition,
      items: [
        PopupMenuItem(
          height: 35,
          child: Text(localizations.copy),
          onTap: () {
            Clipboard.setData(ClipboardData(text: _display(widget.hostList.list[index].pattern)));
            FlutterToastr.show(localizations.copied, context);
          },
        ),
        PopupMenuItem(height: 35, child: Text(localizations.edit), onTap: () => showEdit(index)),
        PopupMenuItem(height: 35, onTap: () => export([index]), child: Text(localizations.export)),
        const PopupMenuDivider(),
        PopupMenuItem(
          height: 35,
          child: Text(localizations.delete),
          onTap: () {
            widget.hostList.removeIndex([index]);
            onChanged();
          },
        ),
      ],
    ).then((value) {
      _isSecondaryTapHandled = false;
      setState(() {
        selected.remove(index);
      });
    });
  }
}
