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
import 'package:proxypin/network/components/manager/request_map_manager.dart';
import 'package:proxypin/network/components/manager/rewrite_rule.dart';
import 'package:proxypin/ui/component/state_component.dart';
import 'package:proxypin/ui/mobile/widgets/smart_body_field.dart';

/// Map Local بنفس تصميم ProxyPin الأصلي، مع ترقية مربع الـ Body فقط بـ SmartBodyField.
class MobileMapLocal extends StatefulWidget {
  final RequestMapItem? item;
  final ScrollController? scrollController;
  final ValueChanged<bool>? onBodyFocusChanged;

  const MobileMapLocal({super.key, this.item, this.scrollController, this.onBodyFocusChanged});

  @override
  State<MobileMapLocal> createState() => MobileMapLocaleState();
}

class MobileMapLocaleState extends State<MobileMapLocal> {
  final _headerKey = GlobalKey<HeadersState>();
  late final SmartSyntaxController bodyTextController;
  final TextEditingController statusCodeController = TextEditingController(text: '200');

  SmartBodyType _bodyType = SmartBodyType.json;
  String? _bodyFile;

  AppLocalizations get localizations => AppLocalizations.of(context)!;

  @override
  void initState() {
    super.initState();
    bodyTextController = SmartSyntaxController();
    initItem(widget.item);
  }

  @override
  void dispose() {
    bodyTextController.dispose();
    statusCodeController.dispose();
    super.dispose();
  }

  void initItem(RequestMapItem? item) {
    if (item == null) {
      _bodyType = SmartBodyType.json;
      bodyTextController.language = _bodyType;
      return;
    }
    statusCodeController.text = item.statusCode?.toString() ?? '200';
    bodyTextController.text = item.body ?? '';
    if (item.bodyType == ReplaceBodyType.file.name) {
      _bodyType = SmartBodyType.file;
      _bodyFile = item.bodyFile;
    } else {
      final trimmed = (item.body ?? '').trimLeft();
      if (trimmed.startsWith('<')) {
        _bodyType = SmartBodyType.xml;
      } else if (trimmed.startsWith('{') || trimmed.startsWith('[') || trimmed.isEmpty) {
        _bodyType = SmartBodyType.json;
      } else {
        _bodyType = SmartBodyType.text;
      }
    }
    bodyTextController.language = _bodyType;
  }

  RequestMapItem getRequestMapItem() {
    final item = widget.item ?? RequestMapItem();
    final headers = _headerKey.currentState?.getHeaders() ?? widget.item?.headers;
    item.statusCode = int.tryParse(statusCodeController.text) ?? 200;
    item.headers = headers;
    item.body = bodyTextController.text;
    if (_bodyType == SmartBodyType.file) {
      item.bodyType = ReplaceBodyType.file.name;
      item.bodyFile = _bodyFile;
    } else {
      item.bodyType = ReplaceBodyType.text.name;
      item.bodyFile = null;
    }
    return item;
  }

  @override
  Widget build(BuildContext context) {
    final tabs = [localizations.statusCode, localizations.responseHeader, localizations.responseBody];

    return DefaultTabController(
      length: tabs.length,
      initialIndex: tabs.length - 1,
      child: Scaffold(
        appBar: TabBar(
          onTap: (_) => FocusScope.of(context).unfocus(),
          tabs: tabs
              .map((label) => Tab(
                    height: 38,
                    child: Text(label, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
                  ))
              .toList(),
        ),
        body: TabBarView(children: [
          KeepAliveWrapper(child: statusCodeEdit()),
          KeepAliveWrapper(child: Headers(headers: widget.item?.headers, key: _headerKey)),
          KeepAliveWrapper(
            child: Padding(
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
                selectedFilePath: _bodyFile,
                onFocusChanged: widget.onBodyFocusChanged,
                onBodyTypeChanged: (next) => setState(() => _bodyType = next),
                onFileSelected: (picked) => setState(() => _bodyFile = picked?.path),
              ),
            ),
          ),
        ]),
      ),
    );
  }

  Widget statusCodeEdit() {
    return ListView(
      physics: const ClampingScrollPhysics(),
      padding: const EdgeInsets.all(10),
      children: [
        Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
          Text(localizations.statusCode),
          const SizedBox(width: 10),
          SizedBox(
            width: 100,
            child: TextFormField(
              style: const TextStyle(fontSize: 14),
              controller: statusCodeController,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: const InputDecoration(
                contentPadding: EdgeInsets.all(10),
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
          ),
        ]),
      ],
    );
  }
}

/// نفس محرر الهيدرز الأصلي في ProxyPin.
class Headers extends StatefulWidget {
  final Map<String, String>? headers;

  const Headers({super.key, this.headers});

  @override
  State<StatefulWidget> createState() => HeadersState();
}

class HeadersState extends State<Headers> with AutomaticKeepAliveClientMixin {
  final Map<TextEditingController, TextEditingController> _headers = {};

  @override
  bool get wantKeepAlive => true;

  AppLocalizations get localizations => AppLocalizations.of(context)!;

  @override
  void initState() {
    super.initState();
    if (widget.headers == null) {
      _headers[TextEditingController()] = TextEditingController();
      return;
    }
    setHeaders(widget.headers);
  }

  void setHeaders(Map<String, String>? headers) {
    _clear();
    headers?.forEach((name, value) {
      _headers[TextEditingController(text: name)] = TextEditingController(text: value);
    });
    _headers[TextEditingController()] = TextEditingController();
  }

  Map<String, String> getHeaders() {
    final headers = <String, String>{};
    _headers.forEach((name, value) {
      if (name.text.isEmpty) return;
      headers[name.text] = value.text;
    });
    return headers;
  }

  @override
  void dispose() {
    _clear();
    super.dispose();
  }

  void _clear() {
    _headers.forEach((key, value) {
      key.dispose();
      value.dispose();
    });
    _headers.clear();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final entries = _headers.entries.toList();

    return Column(children: [
      Expanded(
        child: Padding(
          padding: const EdgeInsets.only(top: 10, bottom: 10),
          child: ListView.separated(
            shrinkWrap: true,
            separatorBuilder: (_, idx) => idx == entries.length ? const SizedBox() : const Divider(thickness: 0.2),
            itemCount: entries.length,
            itemBuilder: (_, idx) {
              final entry = entries[idx];
              return Row(children: [
                Expanded(flex: 4, child: _cell(entry.key, isKey: true)),
                const Text(': ', style: TextStyle(color: Colors.deepOrangeAccent)),
                Expanded(flex: 6, child: _cell(entry.value)),
                Padding(
                  padding: const EdgeInsets.only(right: 15),
                  child: InkWell(
                    onTap: () => setState(() => _headers.remove(entry.key)),
                    child: const Icon(Icons.remove_circle_outline, size: 16),
                  ),
                ),
              ]);
            },
          ),
        ),
      ),
      TextButton(
        child: Text('${localizations.add}Header', textAlign: TextAlign.center),
        onPressed: () => setState(() => _headers[TextEditingController()] = TextEditingController()),
      ),
    ]);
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
          border: const OutlineInputBorder(),
          enabledBorder: const OutlineInputBorder(borderSide: BorderSide(width: 0.5, color: Colors.grey)),
          hintStyle: const TextStyle(fontSize: 12, color: Colors.grey),
          hintText: isKey ? 'Key' : 'Value',
        ),
      ),
    );
  }
}
