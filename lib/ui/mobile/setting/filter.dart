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
import 'dart:collection';
import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:proxypin/l10n/app_localizations.dart';
import 'package:flutter_toastr/flutter_toastr.dart';
import 'package:proxypin/network/bin/configuration.dart';
import 'package:proxypin/network/util/logger.dart';
import 'package:proxypin/ui/component/domain_add_dialog.dart';
import 'package:proxypin/ui/component/utils.dart';
import 'package:proxypin/utils/platform.dart';
import 'package:share_plus/share_plus.dart';

import '../../../network/components/host_filter.dart';

class MobileFilterWidget extends StatefulWidget {
  final Configuration configuration;
  final HostList hostList;

  /// AppBar 标题，默认域名过滤；API 过滤传入 [AppLocalizations.apiFilter]。
  final String? appBarTitle;

  /// 名单标题/描述，默认按 [HostList] 运行时类型推断为域名白/黑名单。
  final String? title;
  final String? subtitle;

  /// 新增/编辑弹窗与列表的 API/URL 定制（与桌面端对齐）。
  final String? entryLabel;
  final String? entryHint;
  final String? listHeader;
  final String? exportFileName;
  final String Function(String pattern)? displayBuilder;
  final RegExp Function(String value)? compiler;

  const MobileFilterWidget({
    super.key,
    required this.configuration,
    required this.hostList,
    this.appBarTitle,
    this.title,
    this.subtitle,
    this.entryLabel,
    this.entryHint,
    this.listHeader,
    this.exportFileName,
    this.displayBuilder,
    this.compiler,
  });

  @override
  State<MobileFilterWidget> createState() => _MobileFilterState();
}

class _MobileFilterState extends State<MobileFilterWidget> {
  final ValueNotifier<bool> hostEnableNotifier = ValueNotifier(false);

  AppLocalizations get localizations => AppLocalizations.of(context)!;

  @override
  void dispose() {
    hostEnableNotifier.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    var isWhitelist = widget.hostList.runtimeType == Whites;
    var title = widget.title ?? (isWhitelist ? localizations.domainWhitelist : localizations.domainBlacklist);
    var subtitle = widget.subtitle ??
        (isWhitelist ? localizations.domainWhitelistDescribe : localizations.domainBlacklistDescribe);

    return Scaffold(
        appBar: AppBar(
            title: Text(widget.appBarTitle ?? localizations.domainFilter, style: const TextStyle(fontSize: 16))),
        body: Container(
          padding: const EdgeInsets.all(10),
          child: DomainFilter(
              title: title,
              subtitle: subtitle,
              hostList: widget.hostList,
              configuration: widget.configuration,
              hostEnableNotifier: hostEnableNotifier,
              entryLabel: widget.entryLabel,
              entryHint: widget.entryHint,
              listHeader: widget.listHeader,
              exportFileName: widget.exportFileName,
              displayBuilder: widget.displayBuilder,
              compiler: widget.compiler),
        ));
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

  /// List column header and share file name.
  final String? listHeader;
  final String? exportFileName;

  const DomainFilter(
      {super.key,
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
      this.exportFileName});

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
        ListTile(title: Text(widget.title), subtitle: Text(widget.subtitle, style: const TextStyle(fontSize: 12))),
        ValueListenableBuilder(
            valueListenable: widget.hostEnableNotifier,
            builder: (_, bool enable, __) {
              return SwitchListTile(
                  title: Text(localizations.enable),
                  value: widget.hostList.enabled,
                  onChanged: (value) {
                    widget.hostList.enabled = value;
                    changed = true;
                    widget.hostEnableNotifier.value = !widget.hostEnableNotifier.value;
                  });
            }),
        Row(mainAxisAlignment: MainAxisAlignment.end, children: [
          TextButton.icon(icon: const Icon(Icons.add, size: 20), onPressed: add, label: Text(localizations.add)),
          const SizedBox(width: 10),
          TextButton.icon(
              icon: const Icon(Icons.input_rounded, size: 20), onPressed: import, label: Text(localizations.import)),
          const SizedBox(width: 5),
        ]),
        Expanded(
            child: DomainList(widget.hostList,
                onChange: () => changed = true,
                headerLabel: widget.listHeader,
                exportFileName: widget.exportFileName,
                displayBuilder: widget.displayBuilder,
                entryLabel: widget.entryLabel,
                entryHint: widget.entryHint,
                compiler: widget.compiler))
      ],
    );
  }

  //导入
  Future<void> import() async {
    final file = await FilePicker.pickFile(type: FileType.any);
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
            builder: (BuildContext context) => DomainAddDialog(
                hostList: widget.hostList,
                labelText: widget.entryLabel,
                hintText: widget.entryHint,
                displayBuilder: widget.displayBuilder,
                compiler: widget.compiler))
        .then((value) {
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
  Set<int> selected = HashSet<int>();

  AppLocalizations get localizations => AppLocalizations.of(context)!;
  bool changed = false;
  bool multiple = false;

  void onChanged() {
    changed = true;
    widget.onChange.call();
  }

  String _display(String pattern) => widget.displayBuilder?.call(pattern) ?? pattern.replaceAll(".*", "*");

  @override
  Widget build(BuildContext context) {
    return Scaffold(
        persistentFooterButtons: multiple ? [globalMenu()] : null,
        body: Container(
            padding: const EdgeInsets.only(top: 10),
            decoration: BoxDecoration(
              border: Border.all(color: Colors.grey.withValues(alpha: 0.2)),
            ),
            child: Scrollbar(
                child: ListView(children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.start,
                children: [
                  Container(width: 15),
                  Expanded(child: Text(widget.headerLabel ?? localizations.domain)),
                ],
              ),
              const Divider(thickness: 0.5),
              Column(children: rows(widget.hostList.list))
            ]))));
  }

  Stack globalMenu() {
    return Stack(children: [
      Container(
          height: 50,
          width: double.infinity,
          margin: const EdgeInsets.only(top: 10),
          decoration: BoxDecoration(border: Border.all(color: Colors.grey.withValues(alpha: 0.2)))),
      Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: Center(
              child: TextButton(
                  onPressed: () {},
                  child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                    TextButton.icon(
                        onPressed: () {
                          export(selected.toList());
                          setState(() {
                            selected.clear();
                            multiple = false;
                          });
                        },
                        icon: const Icon(Icons.share, size: 18),
                        label: Text(localizations.export, style: const TextStyle(fontSize: 14))),
                    TextButton.icon(
                        onPressed: () => remove(),
                        icon: const Icon(Icons.delete, size: 18),
                        label: Text(localizations.delete, style: const TextStyle(fontSize: 14))),
                    TextButton.icon(
                        onPressed: () {
                          setState(() {
                            multiple = false;
                            selected.clear();
                          });
                        },
                        icon: const Icon(Icons.cancel, size: 18),
                        label: Text(localizations.cancel, style: const TextStyle(fontSize: 14))),
                  ]))))
    ]);
  }

  List<Widget> rows(List<RegExp> list) {
    var primaryColor = Theme.of(context).colorScheme.primary;

    return List.generate(list.length, (index) {
      return InkWell(
          enableFeedback: false,
          highlightColor: Colors.transparent,
          splashColor: Colors.transparent,
          hoverColor: primaryColor.withValues(alpha: 0.3),
          onLongPress: () => showMenus(index),
          // menus
          onDoubleTap: () => showEdit(index),
          onTap: () {
            if (multiple) {
              setState(() {
                if (!selected.add(index)) {
                  selected.remove(index);
                }
              });
              return;
            }
            showEdit(index);
          },
          child: Container(
              color: selected.contains(index)
                  ? primaryColor.withValues(alpha: 0.8)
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
              )));
    });
  }

  void showEdit([int? index]) {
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
              compiler: widget.compiler);
        }).then((value) {
      if (value != null) {
        setState(() {
          onChanged();
        });
      }
    });
  }

  //点击菜单
  void showMenus(int index) {
    setState(() {
      selected.add(index);
    });
    HapticFeedback.mediumImpact();

    showCupertinoModalPopup(
        context: context,
        builder: (BuildContext context) {
          return CupertinoActionSheet(
              actions: [
                CupertinoActionSheetAction(
                    child: Text(localizations.multiple),
                    onPressed: () {
                      setState(() => multiple = true);
                      Navigator.of(context).pop();
                    }),
                CupertinoActionSheetAction(
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: _display(widget.hostList.list[index].pattern)));
                      FlutterToastr.show(localizations.copied, context);
                      Navigator.of(context).pop();
                    },
                    child: Text(localizations.copy)),
                CupertinoActionSheetAction(
                    onPressed: () {
                      Navigator.of(context).pop();
                      showEdit(index);
                    },
                    child: Text(localizations.edit)),
                CupertinoActionSheetAction(
                    onPressed: () {
                      export([index]);
                      Navigator.of(context).pop();
                    },
                    child: Text(localizations.share)),
                CupertinoActionSheetAction(
                    onPressed: () {
                      widget.hostList.removeIndex([index]);
                      onChanged();
                      Navigator.of(context).pop();
                    },
                    child: Text(localizations.delete)),
              ],
              cancelButton: CupertinoActionSheetAction(
                  onPressed: () {
                    Navigator.of(context).pop();
                  },
                  child: Text(localizations.cancel)));
        }).then((value) {
      if (multiple) {
        return;
      }
      setState(() {
        selected.remove(index);
      });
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

    RenderBox? box;
    if (await Platforms.isIpad() && mounted) {
      box = context.findRenderObject() as RenderBox?;
    }

    final XFile file = XFile.fromData(utf8.encode(jsonEncode(list)), mimeType: 'config');
    await SharePlus.instance.share(ShareParams(
        files: [file],
        fileNameOverrides: [fileName],
        sharePositionOrigin: box == null ? null : box.localToGlobal(Offset.zero) & box.size));
  }

  //删除
  Future<void> remove() async {
    if (selected.isEmpty) return;

    return showConfirmDialog(context, content: localizations.requestRewriteDeleteConfirm(selected.length),
        onConfirm: () async {
      widget.hostList.removeIndex(selected.toList());
      onChanged();
      setState(() {
        multiple = false;
        selected.clear();
      });
      if (mounted) FlutterToastr.show(localizations.deleteSuccess, context);
    });
  }
}
