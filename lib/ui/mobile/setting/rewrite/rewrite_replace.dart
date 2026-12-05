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

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:proxypin/l10n/app_localizations.dart';
import 'package:proxypin/network/components/manager/rewrite_rule.dart';
import 'package:proxypin/ui/component/state_component.dart';
import 'package:proxypin/ui/component/widgets.dart';
import 'package:proxypin/ui/mobile/widgets/smart_body_field.dart';
import 'package:proxypin/utils/lang.dart';

/// Rewrite Replace بنفس تصميم ProxyPin الأصلي، مع ترقية مربع الـ Body فقط بـ SmartBodyField.
class MobileRewriteReplace extends StatefulWidget {
  final RuleType ruleType;
  final List<RewriteItem>? items;
  final ScrollController? scrollController;
  final ValueChanged<bool>? onBodyFocusChanged;

  const MobileRewriteReplace(
      {super.key, this.items, required this.ruleType, this.scrollController, this.onBodyFocusChanged});

  @override
  State<MobileRewriteReplace> createState() => RewriteReplaceState();
}

class RewriteReplaceState extends State<MobileRewriteReplace> {
  final _headerKey = GlobalKey<HeadersState>();
  final SmartSyntaxController bodyTextController = SmartSyntaxController();
  VoidCallback? _bodyListener;

  late RuleType ruleType;
  List<RewriteItem> items = [];
  SmartBodyType _bodyType = SmartBodyType.json;

  AppLocalizations get localizations => AppLocalizations.of(context)!;

  @override
  void initState() {
    super.initState();
    initItems(widget.ruleType, widget.items);
  }

  @override
  void dispose() {
    if (_bodyListener != null) {
      bodyTextController.removeListener(_bodyListener!);
      _bodyListener = null;
    }
    bodyTextController.dispose();
    super.dispose();
  }

  void initItems(RuleType ruleType, List<RewriteItem>? items) {
    this.items.clear();
    this.ruleType = ruleType;
    if (ruleType == RuleType.redirect) {
      _initRewriteItem(items, RewriteType.redirect, enabled: true);
      return;
    }
    if (ruleType == RuleType.requestReplace) {
      _initRewriteItem(items, RewriteType.replaceRequestLine);
      _initRewriteItem(items, RewriteType.replaceRequestHeader);
      _initRewriteItem(items, RewriteType.replaceRequestBody, enabled: true);
      return;
    }
    if (ruleType == RuleType.responseReplace) {
      _initRewriteItem(items, RewriteType.replaceResponseStatus);
      _initRewriteItem(items, RewriteType.replaceResponseHeader);
      _initRewriteItem(items, RewriteType.replaceResponseBody, enabled: true);
      return;
    }
  }

  void _initRewriteItem(List<RewriteItem>? items, RewriteType type, {bool enabled = false}) {
    final item = items?.firstWhereOrNull((it) => it.type == type);
    final rewriteItem = RewriteItem(type, item?.enabled ?? enabled, values: item?.values);
    this.items.add(rewriteItem);

    if (type == RewriteType.replaceRequestHeader || type == RewriteType.replaceResponseHeader) {
      _headerKey.currentState?.setHeaders(rewriteItem.headers);
    }

    if (type == RewriteType.replaceResponseBody || type == RewriteType.replaceRequestBody) {
      if (rewriteItem.bodyType == ReplaceBodyType.file.name) {
        _bodyType = SmartBodyType.file;
      } else {
        final raw = rewriteItem.body ?? '';
        bodyTextController.text = raw;
        final trimmed = raw.trimLeft();
        if (trimmed.startsWith('<')) {
          _bodyType = SmartBodyType.xml;
        } else if (trimmed.startsWith('{') || trimmed.startsWith('[') || raw.isEmpty) {
          _bodyType = SmartBodyType.json;
        } else {
          _bodyType = SmartBodyType.text;
        }
      }
      bodyTextController.language = _bodyType;
      if (_bodyListener != null) {
        bodyTextController.removeListener(_bodyListener!);
      }
      _bodyListener = () {
        rewriteItem.body = bodyTextController.text;
      };
      bodyTextController.addListener(_bodyListener!);
    }
  }

  List<RewriteItem> getItems() {
    final headers = _headerKey.currentState?.getHeaders();
    if (headers != null) {
      items
          .firstWhere(
              (item) => item.type == RewriteType.replaceRequestHeader || item.type == RewriteType.replaceResponseHeader)
          .headers = headers;
    }
    return items;
  }

  @override
  Widget build(BuildContext context) {
    if (ruleType == RuleType.redirect) {
      return Padding(padding: const EdgeInsets.only(top: 10, bottom: 10), child: redirectEdit(items.first));
    }

    if (ruleType == RuleType.responseReplace || ruleType == RuleType.requestReplace) {
      final requestEdited = ruleType == RuleType.requestReplace;
      final tabs = requestEdited
          ? [localizations.requestLine, localizations.requestHeader, localizations.requestBody]
          : [localizations.statusCode, localizations.responseHeader, localizations.responseBody];

      return DefaultTabController(
        length: tabs.length,
        initialIndex: tabs.length - 1,
        child: Scaffold(
          appBar: TabBar(
            labelPadding: EdgeInsets.zero,
            onTap: (_) => FocusScope.of(context).unfocus(),
            tabs: tabs
                .map((label) => Tab(
                      height: 38,
                      child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                        Text(label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
                        const SizedBox(width: 3),
                        Dot(color: items[tabs.indexOf(label)].enabled ? const Color(0xFF00FF00) : Colors.grey),
                      ]),
                    ))
                .toList(),
          ),
          body: TabBarView(children: [
            KeepAliveWrapper(child: requestEdited ? requestLine() : statusCodeEdit()),
            KeepAliveWrapper(child: headers()),
            KeepAliveWrapper(child: body()),
          ]),
        ),
      );
    }

    return const SizedBox.shrink();
  }

  Widget body() {
    final rewriteItem = items.firstWhere(
        (item) => item.type == RewriteType.replaceRequestBody || item.type == RewriteType.replaceResponseBody);

    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 6, 6, 6),
      child: SmartBodyField(
        controller: bodyTextController,
        bodyType: _bodyType,
        allowedTypes: const [
          SmartBodyType.json,
          SmartBodyType.text,
          SmartBodyType.xml,
          SmartBodyType.yaml,
          SmartBodyType.raw,
          SmartBodyType.file,
        ],
        selectedFilePath: rewriteItem.bodyFile,
        onFocusChanged: widget.onBodyFocusChanged,
        onBodyTypeChanged: (next) {
          setState(() {
            _bodyType = next;
            rewriteItem.bodyType =
                next == SmartBodyType.file ? ReplaceBodyType.file.name : ReplaceBodyType.text.name;
          });
        },
        onFileSelected: (picked) => setState(() => rewriteItem.bodyFile = picked?.path),
        extraToolbarActions: [
          const SizedBox(width: 4),
          Text(localizations.enable, style: const TextStyle(fontSize: 12)),
          SwitchWidget(
            value: rewriteItem.enabled,
            scale: 0.65,
            onChanged: (val) => setState(() => rewriteItem.enabled = val),
          ),
        ],
      ),
    );
  }

  Widget headers() {
    final rewriteItem = items.firstWhere(
        (item) => item.type == RewriteType.replaceRequestHeader || item.type == RewriteType.replaceResponseHeader);

    return ListView(physics: const ClampingScrollPhysics(), children: [
      Row(mainAxisAlignment: MainAxisAlignment.start, crossAxisAlignment: CrossAxisAlignment.center, children: [
        const Text('Header'),
        const SizedBox(width: 10),
        Expanded(
          child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            Text(localizations.enable),
            const SizedBox(width: 10),
            SwitchWidget(
              value: rewriteItem.enabled,
              scale: 0.65,
              onChanged: (val) => setState(() => rewriteItem.enabled = val),
            ),
          ]),
        ),
      ]),
      Headers(headers: rewriteItem.headers, key: _headerKey, scrollController: widget.scrollController),
    ]);
  }

  Widget requestLine() {
    final rewriteItem = items.firstWhere((item) => item.type == RewriteType.replaceRequestLine);
    return ListView(
      physics: const ClampingScrollPhysics(),
      children: [
        Row(children: [
          Text(localizations.requestMethod),
          const SizedBox(width: 10),
          SizedBox(
            width: 120,
            child: DropdownButtonFormField<String>(
              initialValue: rewriteItem.method?.name ?? 'GET',
              focusColor: Colors.transparent,
              itemHeight: 48,
              decoration:
                  const InputDecoration(contentPadding: EdgeInsets.all(10), isDense: true, border: InputBorder.none),
              items: ['GET', 'POST', 'PUT', 'DELETE', 'PATCH', 'HEAD', 'OPTIONS']
                  .map((e) => DropdownMenuItem(
                      value: e, child: Text(e, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500))))
                  .toList(),
              onChanged: (val) => setState(() => rewriteItem.values['method'] = val!),
            ),
          ),
          Expanded(
            child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
              Text(localizations.enable),
              const SizedBox(width: 10),
              SwitchWidget(
                value: rewriteItem.enabled,
                scale: 0.65,
                onChanged: (val) => setState(() => rewriteItem.enabled = val),
              ),
            ]),
          ),
        ]),
        const SizedBox(height: 15),
        textField('Path', rewriteItem.path, '${localizations.example} /api/v1/user',
            onChanged: (val) => rewriteItem.path = val),
        const SizedBox(height: 15),
        textField('URL${localizations.param}', rewriteItem.queryParam, '${localizations.example} id=1&name=2',
            onChanged: (val) => rewriteItem.queryParam = val),
      ],
    );
  }

  Widget redirectEdit(RewriteItem rewriteItem) {
    return TextFormField(
      decoration: InputDecoration(
        labelText: localizations.redirectTo,
        hintText: 'https://www.example.com/api',
        border: const OutlineInputBorder(),
      ),
      maxLines: 5,
      initialValue: rewriteItem.redirectUrl,
      onChanged: (val) => rewriteItem.redirectUrl = val,
      validator: (val) {
        if (val == null || val.trim().isEmpty) {
          return '${localizations.redirect} URL ${localizations.cannotBeEmpty}';
        }
        return null;
      },
    );
  }

  Widget textField(String label, dynamic value, String hint, {ValueChanged<String>? onChanged}) {
    return Row(children: [
      SizedBox(width: 80, child: Text(label)),
      Expanded(
        child: TextFormField(
          initialValue: value,
          onChanged: onChanged,
          decoration: InputDecoration(
            hintText: hint,
            hintStyle: TextStyle(color: Colors.grey.shade500),
            contentPadding: const EdgeInsets.all(10),
            errorStyle: const TextStyle(height: 0, fontSize: 0),
            border: const OutlineInputBorder(),
          ),
        ),
      ),
    ]);
  }

  Widget statusCodeEdit() {
    final rewriteItem = items.firstWhere((item) => item.type == RewriteType.replaceResponseStatus);
    return ListView(physics: const ClampingScrollPhysics(), children: [
      Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
        Text(localizations.statusCode),
        const SizedBox(width: 10),
        SizedBox(
          width: 100,
          child: TextFormField(
            style: const TextStyle(fontSize: 14),
            initialValue: rewriteItem.statusCode?.toString(),
            onChanged: (val) => rewriteItem.statusCode = int.tryParse(val),
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: const InputDecoration(
              contentPadding: EdgeInsets.all(10),
              isDense: true,
              border: OutlineInputBorder(),
            ),
          ),
        ),
        Expanded(
          child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            Text(localizations.enable),
            const SizedBox(width: 10),
            SwitchWidget(
              value: rewriteItem.enabled,
              scale: 0.65,
              onChanged: (val) => setState(() => rewriteItem.enabled = val),
            ),
          ]),
        ),
        const SizedBox(width: 10),
      ]),
    ]);
  }
}

/// نفس محرر الهيدرز الأصلي في ProxyPin.
class Headers extends StatefulWidget {
  final Map<String, dynamic>? headers;
  final ScrollController? scrollController;

  const Headers({super.key, this.headers, this.scrollController});

  @override
  State<StatefulWidget> createState() => HeadersState();
}

class HeadersState extends State<Headers> with AutomaticKeepAliveClientMixin {
  final List<MapEntry<TextEditingController, TextEditingController>> _headers = [];

  AppLocalizations get localizations => AppLocalizations.of(context)!;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    if (widget.headers != null) {
      setHeaders(widget.headers);
    }
  }

  void setHeaders(Map<String, dynamic>? headers) {
    _clear();
    headers?.forEach((name, value) {
      if (value is List) {
        for (final v in value) {
          _headers.add(MapEntry(TextEditingController(text: name), TextEditingController(text: v.toString())));
        }
      } else {
        _headers.add(MapEntry(TextEditingController(text: name), TextEditingController(text: value.toString())));
      }
    });
  }

  Map<String, dynamic> getHeaders() {
    final headers = <String, dynamic>{};
    for (final entry in _headers) {
      final name = entry.key.text;
      if (name.isEmpty) continue;
      final existing = headers[name];
      if (existing == null) {
        headers[name] = entry.value.text;
      } else if (existing is List) {
        existing.add(entry.value.text);
      } else {
        headers[name] = [existing, entry.value.text];
      }
    }
    return headers;
  }

  @override
  void dispose() {
    _clear();
    super.dispose();
  }

  void _clear() {
    for (final entry in _headers) {
      entry.key.dispose();
      entry.value.dispose();
    }
    _headers.clear();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: ListView.separated(
        shrinkWrap: true,
        physics: const ClampingScrollPhysics(),
        separatorBuilder: (_, index) => index == _headers.length ? const SizedBox() : const Divider(thickness: 0.2),
        itemCount: _headers.length + 1,
        itemBuilder: (_, index) {
          if (index == _headers.length) {
            return TextButton(
              child: Text('${localizations.add}Header', textAlign: TextAlign.center),
              onPressed: () => setState(() => _headers.add(MapEntry(TextEditingController(), TextEditingController()))),
            );
          }
          final entry = _headers[index];
          return Row(children: [
            Expanded(flex: 4, child: _cell(entry.key, isKey: true)),
            const Text(': ', style: TextStyle(color: Colors.deepOrangeAccent)),
            Expanded(flex: 6, child: _cell(entry.value)),
            Padding(
              padding: const EdgeInsets.only(right: 15),
              child: InkWell(
                onTap: () => setState(() => _headers.remove(entry)),
                child: const Icon(Icons.remove_circle, size: 16),
              ),
            ),
          ]);
        },
      ),
    );
  }

  Widget _cell(TextEditingController val, {bool isKey = false}) {
    return Container(
      padding: const EdgeInsets.only(right: 5),
      child: TextFormField(
        style: TextStyle(fontSize: 12, fontWeight: isKey ? FontWeight.w500 : null),
        controller: val,
        minLines: 1,
        maxLines: 3,
        decoration: InputDecoration(
          isDense: true,
          border: InputBorder.none,
          hintStyle: const TextStyle(fontSize: 12, color: Colors.grey),
          hintText: isKey ? 'Key' : 'Value',
        ),
      ),
    );
  }
}
