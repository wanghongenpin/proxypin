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

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_toastr/flutter_toastr.dart';
import 'package:proxypin/l10n/app_localizations.dart';
import 'package:proxypin/network/bin/server.dart';
import 'package:proxypin/network/channel/host_port.dart';
import 'package:proxypin/network/components/manager/environment_manager.dart';
import 'package:proxypin/network/http/http.dart';
import 'package:proxypin/network/http/http_client.dart';
import 'package:proxypin/network/http/http_headers.dart';
import 'package:proxypin/ui/component/env_var_highlight.dart';
import 'package:proxypin/ui/component/form_body_editor.dart';
import 'package:proxypin/ui/component/http_method_popup.dart';
import 'package:proxypin/ui/component/state_component.dart';
import 'package:proxypin/ui/configuration.dart';
import 'package:proxypin/ui/content/body.dart';
import 'package:proxypin/ui/mobile/request/request_editor_source.dart';
import 'package:proxypin/ui/mobile/widgets/smart_body_field.dart';
import 'package:proxypin/utils/curl.dart';
import 'package:proxypin/utils/form_url.dart';
import 'package:proxypin/utils/lang.dart';
import 'package:proxypin/utils/multipart.dart';

/// @author wanghongen
class MobileRequestEditor extends StatefulWidget {
  final HttpRequest? request;
  final ProxyServer? proxyServer;
  final RequestEditorSource source;
  final Function(HttpRequest? request)? onExecuteRequest;
  final Function(HttpResponse? response)? onExecuteResponse;
  final HttpResponse? response;

  const MobileRequestEditor({
    super.key,
    this.request,
    this.response,
    required this.proxyServer,
    this.source = RequestEditorSource.editor,
    this.onExecuteRequest,
    this.onExecuteResponse,
  });

  @override
  State<StatefulWidget> createState() => RequestEditorState();
}

class RequestEditorState extends State<MobileRequestEditor> with SingleTickerProviderStateMixin {
  final UrlQueryNotifier _queryNotifier = UrlQueryNotifier();
  final requestLineKey = GlobalKey<_RequestLineState>();
  final requestKey = GlobalKey<_HttpState>();
  final responseKey = GlobalKey<_HttpState>();

  ValueNotifier<int> responseChange = ValueNotifier<int>(-1);
  late TabController tabController;

  HttpRequest? request;
  HttpResponse? response;
  bool executed = false;

  AppLocalizations get localizations => AppLocalizations.of(context)!;

  var tabs = const [Tab(text: '请求'), Tab(text: '响应')];

  @override
  void dispose() {
    if ((widget.source == RequestEditorSource.breakpointRequest ||
            widget.source == RequestEditorSource.breakpointResponse) &&
        !executed) {
      if (widget.source == RequestEditorSource.breakpointRequest) {
        widget.onExecuteRequest?.call(null);
      } else {
        widget.onExecuteResponse?.call(null);
      }
    }
    tabController.dispose();
    responseChange.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    tabController = TabController(
      length: tabs.length,
      vsync: this,
      initialIndex: widget.source == RequestEditorSource.breakpointResponse ? 1 : 0,
    );
    request = widget.request;
    response = widget.response;
    if (widget.request == null) {
      curlParse();
    }
  }

  Future<void> curlParse() async {
    final data = await Clipboard.getData('text/plain');
    final text = data?.text;
    if (text == null || text.isEmpty) return;

    if (text.startsWith('http://') || text.startsWith('https://')) {
      requestLineKey.currentState?.requestUrl.text = text;
      return;
    }
    if (text.trimLeft().startsWith('curl') && mounted) {
      showDialog(
        context: context,
        builder: (BuildContext context) {
          return AlertDialog(
            title: Text(localizations.prompt),
            content: Text(localizations.curlSchemeRequest),
            actions: [
              TextButton(child: Text(localizations.cancel), onPressed: () => Navigator.of(context).pop()),
              TextButton(
                child: Text(localizations.confirm),
                onPressed: () {
                  try {
                    setState(() {
                      request = Curl.parse(text);
                      requestKey.currentState?.change(request!);
                      requestLineKey.currentState?.change(request?.requestUrl, request?.method);
                    });
                  } catch (_) {
                    FlutterToastr.show(localizations.fail, context);
                  }
                  Navigator.of(context).pop();
                },
              ),
            ],
          );
        },
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final isCN = Localizations.localeOf(context) == const Locale.fromSubtags(languageCode: 'zh');
    if (!isCN) {
      tabs = [Tab(text: localizations.request), Tab(text: localizations.response)];
    }

    var buttonText = localizations.send;
    IconData icon = Icons.send;
    if (widget.source == RequestEditorSource.breakpointRequest ||
        widget.source == RequestEditorSource.breakpointResponse) {
      buttonText = localizations.execute;
      icon = Icons.play_arrow;
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(localizations.httpRequest, style: const TextStyle(fontSize: 16)),
        centerTitle: true,
        leadingWidth: 72,
        leading: TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(localizations.cancel, style: Theme.of(context).textTheme.bodyMedium),
        ),
        actions: [
          TextButton.icon(
            icon: Icon(icon),
            label: Text(buttonText),
            onPressed: () {
              if (widget.source == RequestEditorSource.editor) {
                sendRequest();
              } else {
                executeBreakpoint();
              }
            },
          ),
        ],
        bottom: TabBar(controller: tabController, tabs: tabs),
      ),
      body: GestureDetector(
        onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
        child: TabBarView(
          controller: tabController,
          children: [
            _HttpWidget(
              title: _RequestLine(request: request, key: requestLineKey, urlQueryNotifier: _queryNotifier),
              message: request,
              key: requestKey,
              urlQueryNotifier: _queryNotifier,
              readOnly: widget.source == RequestEditorSource.breakpointResponse,
            ),
            ValueListenableBuilder(
              valueListenable: responseChange,
              builder: (_, value, __) {
                if (value == 0) {
                  return const Center(child: CircularProgressIndicator());
                }
                return _HttpWidget(
                  key: responseKey,
                  title: Row(children: [
                    Text(response?.protocolVersion ?? '',
                        style: const TextStyle(fontWeight: FontWeight.w500, color: Colors.blue)),
                    const SizedBox(width: 10),
                    Text('${localizations.statusCode}: ', style: const TextStyle(fontWeight: FontWeight.w500)),
                    const SizedBox(width: 10),
                    Text(response?.status.toString() ?? '',
                        style: TextStyle(
                            color: response?.status.isSuccessful() == true ? Colors.blue : Colors.red)),
                  ]),
                  readOnly: widget.source != RequestEditorSource.breakpointResponse,
                  message: response,
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> sendRequest() async {
    final currentState = requestLineKey.currentState!;
    final bodyBytes = requestKey.currentState?.getBodyBytes();
    final headers = requestKey.currentState?.getHeaders();
    final url = _renderEnv(currentState.requestUrl.text);
    _renderHeadersInPlace(headers);

    final outReq = HttpRequest(currentState.requestMethod, Uri.parse(url).toString(),
        protocolVersion: request?.protocolVersion ?? 'HTTP/1.1');
    outReq.headers.addAll(headers);
    outReq.body = bodyBytes;

    final proxyInfo =
        widget.proxyServer?.isRunning == true ? ProxyInfo.of('127.0.0.1', widget.proxyServer?.port) : null;

    responseKey.currentState?.change(null);
    responseChange.value = 0;

    HttpClients.proxyRequest(outReq, proxyInfo: proxyInfo, timeout: const Duration(seconds: 30)).then((resp) {
      response = resp;
      response?.request = outReq;
      responseKey.currentState?.change(resp);
      responseChange.value = 1;
    }).catchError((e) {
      responseChange.value = -1;
      if (mounted) FlutterToastr.show('${localizations.fail}$e', context);
    });

    tabController.animateTo(1);
  }

  void executeBreakpoint() {
    executed = true;
    if (widget.source == RequestEditorSource.breakpointRequest) {
      final currentState = requestLineKey.currentState!;
      final bodyBytes = requestKey.currentState?.getBodyBytes();
      final headers = requestKey.currentState?.getHeaders();
      final url = _renderEnv(currentState.requestUrl.text);
      _renderHeadersInPlace(headers);

      final newRequest = request!.copy(uri: url);
      newRequest.method = currentState.requestMethod;
      newRequest.headers.clear();
      newRequest.headers.addAll(headers);
      newRequest.body = bodyBytes;
      widget.onExecuteRequest?.call(newRequest);
    } else if (widget.source == RequestEditorSource.breakpointResponse) {
      final bodyBytes = responseKey.currentState?.getBodyBytes();
      final headers = responseKey.currentState?.getHeaders();
      _renderHeadersInPlace(headers);

      if (response == null) return;
      final newResponse = response!.copy();
      newResponse.headers.clear();
      newResponse.headers.addAll(headers);
      newResponse.body = bodyBytes;
      widget.onExecuteResponse?.call(newResponse);
    }
  }

  static String _renderEnv(String input) => EnvironmentManager.tryRender(input) ?? input;

  static void _renderHeadersInPlace(HttpHeaders? headers) {
    headers?.forEach((_, values) {
      for (int i = 0; i < values.length; i++) {
        values[i] = _renderEnv(values[i]);
      }
    });
  }
}

typedef ParamCallback = void Function(String param);

class UrlQueryNotifier {
  ParamCallback? _urlNotifier;
  ParamCallback? _paramNotifier;

  ParamCallback urlListener(ParamCallback listener) => _urlNotifier = listener;

  ParamCallback paramListener(ParamCallback listener) => _paramNotifier = listener;

  void onUrlChange(String url) => _urlNotifier?.call(url);

  void onParamChange(String param) => _paramNotifier?.call(param);
}

class _HttpWidget extends StatefulWidget {
  final HttpMessage? message;
  final bool readOnly;
  final Widget title;
  final UrlQueryNotifier? urlQueryNotifier;

  const _HttpWidget({this.message, this.readOnly = false, super.key, required this.title, this.urlQueryNotifier});

  @override
  State<StatefulWidget> createState() => _HttpState();
}

class _HttpState extends State<_HttpWidget> with SingleTickerProviderStateMixin, AutomaticKeepAliveClientMixin {
  final headerKey = GlobalKey<KeyValState>();
  final formEditorKey = GlobalKey<FormBodyEditorState>();

  Map<String, List<String>> initHeader = {};
  HttpMessage? message;
  late final SmartSyntaxController body;

  FormBody formData = FormBody();
  String _boundary = Multipart.newBoundary();
  String? _filePath;
  Uint8List? _fileBytes;

  TabController? _innerTab;
  SmartBodyType _bodyType = SmartBodyType.none;

  AppLocalizations get localizations => AppLocalizations.of(context)!;

  @override
  bool get wantKeepAlive => true;

  bool get _hasParamsTab => widget.urlQueryNotifier != null;

  List<int>? getBodyBytes() {
    switch (_bodyType) {
      case SmartBodyType.none:
        return null;
      case SmartBodyType.file:
        return _fileBytes;
      case SmartBodyType.urlencoded:
        return FormUrl.buildBytes(formData);
      case SmartBodyType.formData:
        headerKey.currentState?.setParam('Content-Type', 'multipart/form-data; boundary=$_boundary');
        return Multipart.buildBytes(formData, boundary: _boundary);
      default:
        final text = body.text;
        return utf8.encode(EnvironmentManager.tryRender(text) ?? text);
    }
  }

  HttpHeaders getHeaders() {
    final headers = HttpHeaders();
    final map = headerKey.currentState?.getParams() ?? message?.headers.getHeaders() ?? initHeader;
    map.forEach((k, v) => headers.addValues(k, v));
    return headers;
  }

  @override
  void initState() {
    super.initState();
    message = widget.message;
    _bodyType = _resolveBodyType(widget.message);
    body = SmartSyntaxController(text: widget.message?.bodyAsString ?? '', language: _bodyType);
    _loadFormData(widget.message);
    _innerTab = TabController(length: _hasParamsTab ? 3 : 2, vsync: this, initialIndex: _hasParamsTab ? 1 : 0);
    if (widget.message?.headers == null && !widget.readOnly) {
      initHeader['User-Agent'] = ['ProxyPin/${AppConfiguration.version}'];
      initHeader['Accept'] = ['*/*'];
    }
  }

  @override
  void dispose() {
    body.dispose();
    _innerTab?.dispose();
    super.dispose();
  }

  void change(HttpMessage? message) {
    this.message = message;
    _bodyType = _resolveBodyType(message);
    body.language = _bodyType;
    body.text = message?.bodyAsString ?? '';
    _loadFormData(message);
    _filePath = null;
    _fileBytes = null;
    headerKey.currentState?.refreshParam(message?.headers.getHeaders());
    setState(() {});
  }

  void _loadFormData(HttpMessage? msg) {
    final ct = msg?.headers.contentType.toLowerCase() ?? '';
    final msgBody = msg?.body;
    if (msgBody != null && msgBody.isNotEmpty) {
      if (ct.contains('multipart/form-data')) {
        formData = Multipart.parse(msgBody, ct);
        _boundary = Multipart.boundaryFromContentType(ct) ?? Multipart.newBoundary();
        return;
      }
      if (ct.contains('application/x-www-form-urlencoded')) {
        formData = FormUrl.parse(msgBody);
        return;
      }
    }
    formData = FormBody();
    _boundary = Multipart.newBoundary();
  }

  SmartBodyType _resolveBodyType(HttpMessage? msg) {
    if (msg == null) return SmartBodyType.json;
    final ctHeader = msg.headers.contentType.toLowerCase();
    final bodyEmpty = msg.bodyAsString.isEmpty;

    if (bodyEmpty && msg is HttpRequest) {
      const noBodyMethods = {HttpMethod.get, HttpMethod.head, HttpMethod.delete, HttpMethod.options};
      if (noBodyMethods.contains(msg.method) || ctHeader.isEmpty) {
        return SmartBodyType.none;
      }
    } else if (bodyEmpty && ctHeader.isEmpty) {
      return SmartBodyType.none;
    }

    if (ctHeader.contains('multipart/form-data')) return SmartBodyType.formData;
    if (ctHeader.contains('x-www-form-urlencoded')) return SmartBodyType.urlencoded;
    if (ctHeader.contains('json')) return SmartBodyType.json;
    if (ctHeader.contains('xml') || ctHeader.contains('html')) return SmartBodyType.xml;
    if (ctHeader.contains('yaml') || ctHeader.contains('yml')) return SmartBodyType.yaml;
    if (ctHeader.contains('text/plain')) return SmartBodyType.text;

    final trimmed = msg.bodyAsString.trimLeft();
    if (trimmed.startsWith('{') || trimmed.startsWith('[')) return SmartBodyType.json;
    if (trimmed.startsWith('<')) return SmartBodyType.xml;
    return SmartBodyType.json;
  }

  void _syncContentTypeHeader(SmartBodyType type) {
    if (type == SmartBodyType.raw) return;
    final headerState = headerKey.currentState;
    if (headerState == null) return;
    if (type == SmartBodyType.formData) {
      headerState.setParam('Content-Type', 'multipart/form-data; boundary=$_boundary');
      return;
    }
    if (type == SmartBodyType.none) {
      headerState.removeParam('Content-Type');
      return;
    }
    if (type.defaultMime != null) {
      headerState.setParam('Content-Type', type.defaultMime!);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (message == null && widget.readOnly) {
      return Center(child: Text(localizations.emptyData));
    }

    final theme = Theme.of(context);
    final paramsTab = _hasParamsTab
        ? KeyValWidget(
            title: 'URL${localizations.param}',
            paramNotifier: widget.urlQueryNotifier,
            params: message is HttpRequest ? (message as HttpRequest).requestUri?.queryParametersAll : null,
            showTitle: false,
          )
        : null;

    final headersTab = KeyValWidget(
      title: 'Headers',
      params: message?.headers.getHeaders() ?? initHeader,
      key: headerKey,
      suggestions: HttpHeaders.commonHeaderKeys,
      readOnly: widget.readOnly,
      showTitle: false,
    );

    return Padding(
      padding: const EdgeInsets.fromLTRB(15, 10, 15, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          widget.title,
          const SizedBox(height: 8),
          TabBar(
            controller: _innerTab,
            isScrollable: false,
            labelStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
            unselectedLabelStyle: const TextStyle(fontSize: 13),
            labelColor: theme.colorScheme.primary,
            indicatorSize: TabBarIndicatorSize.label,
            tabs: [
              if (_hasParamsTab) const Tab(text: 'Params', height: 36),
              const Tab(text: 'Headers', height: 36),
              const Tab(text: 'Body', height: 36),
            ],
          ),
          const SizedBox(height: 6),
          Expanded(
            child: AnimatedBuilder(
              animation: _innerTab!,
              builder: (_, __) => IndexedStack(
                index: _innerTab!.index,
                children: [
                  if (paramsTab != null) SingleChildScrollView(child: paramsTab),
                  SingleChildScrollView(child: headersTab),
                  _buildBodyTab(),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBodyTab() {
    if (widget.readOnly) {
      return KeepAliveWrapper(child: SingleChildScrollView(child: HttpBodyWidget(httpMessage: message)));
    }

    return SmartBodyField(
      controller: body,
      bodyType: _bodyType,
      formBody: formData,
      formEditorKey: formEditorKey,
      selectedFilePath: _filePath,
      selectedFileBytesLength: _fileBytes?.length,
      onBodyTypeChanged: (next) {
        setState(() => _bodyType = next);
        _syncContentTypeHeader(next);
      },
      onFileSelected: (picked) {
        setState(() {
          _filePath = picked?.path;
          _fileBytes = picked?.bytes;
        });
      },
    );
  }
}

class _RequestLine extends StatefulWidget {
  final HttpRequest? request;
  final UrlQueryNotifier? urlQueryNotifier;

  const _RequestLine({this.request, super.key, this.urlQueryNotifier});

  @override
  State<StatefulWidget> createState() => _RequestLineState();
}

class _RequestLineState extends State<_RequestLine> {
  EnvHighlightTextEditingController requestUrl = EnvHighlightTextEditingController(text: '');
  HttpMethod requestMethod = HttpMethod.get;

  @override
  void initState() {
    super.initState();
    widget.urlQueryNotifier?.paramListener((param) => onQueryChange(param));
    if (widget.request == null) {
      requestUrl.text = 'https://';
      return;
    }
    requestUrl.text = widget.request!.requestUrl;
    requestMethod = widget.request!.method;
  }

  @override
  void dispose() {
    requestUrl.dispose();
    super.dispose();
  }

  void change(String? url, HttpMethod? method) {
    requestUrl.text = url ?? requestUrl.text;
    requestMethod = method ?? requestMethod;
    urlNotifier();
  }

  void urlNotifier() {
    final splitFirst = requestUrl.text.splitFirst('?'.codeUnits.first);
    widget.urlQueryNotifier?.onUrlChange(splitFirst.length > 1 ? splitFirst.last : '');
  }

  void onQueryChange(String query) {
    final url = requestUrl.text;
    final indexOf = url.indexOf('?');
    if (indexOf == -1) {
      requestUrl.text = '$url?$query';
    } else {
      requestUrl.text = '${url.substring(0, indexOf)}?$query';
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      style: const TextStyle(fontSize: 14),
      minLines: 1,
      maxLines: 3,
      autofocus: false,
      controller: requestUrl,
      decoration: InputDecoration(
        prefixIcon: Padding(
          padding: const EdgeInsets.only(left: 6, right: 6),
          child: MethodPopupMenu(
            value: requestMethod,
            showSeparator: true,
            onChanged: (val) {
              if (val != null) setState(() => requestMethod = val);
            },
          ),
        ),
        isDense: true,
        border: const OutlineInputBorder(borderSide: BorderSide()),
        enabledBorder: const OutlineInputBorder(borderSide: BorderSide(color: Colors.grey, width: 0.3)),
      ),
      onChanged: (_) => urlNotifier(),
    );
  }
}

class KeyVal {
  bool enabled = true;
  String key;
  String value;

  KeyVal(this.key, this.value);
}

/// نفس KeyValWidget الأصلي في ProxyPin لتعديل Params و Headers بهوية التطبيق الأصلية.
class KeyValWidget extends StatefulWidget {
  final String title;
  final Map<String, List<String>>? params;
  final bool readOnly;
  final UrlQueryNotifier? paramNotifier;
  final bool expanded;
  final List<String>? suggestions;
  final bool showTitle;

  const KeyValWidget({
    super.key,
    this.params,
    this.readOnly = false,
    this.paramNotifier,
    required this.title,
    this.expanded = true,
    this.suggestions,
    this.showTitle = true,
  });

  @override
  State<StatefulWidget> createState() => KeyValState();
}

class KeyValState extends State<KeyValWidget> with AutomaticKeepAliveClientMixin {
  final List<KeyVal> _params = [];

  AppLocalizations get localizations => AppLocalizations.of(context)!;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    widget.params?.forEach((name, values) {
      for (final val in values) {
        _params.add(KeyVal(name, val));
      }
    });
    widget.paramNotifier?.urlListener((url) => onChange(url));
  }

  void onChange(String value) {
    if (value.isEmpty) {
      _params.clear();
      setState(() {});
      return;
    }
    final query = value.split('&');
    int index = 0;
    while (index < query.length) {
      final splitFirst = query[index].splitFirst('='.codeUnits.first);
      final key = splitFirst.first;
      final val = splitFirst.length == 1 ? '' : splitFirst.last;
      if (_params.length <= index) {
        _params.add(KeyVal(key, val));
        index++;
        continue;
      }
      final keyVal = _params[index++];
      keyVal.key = key;
      keyVal.value = val;
    }
    _params.length = index;
    setState(() {});
  }

  void notifierChange() {
    if (widget.paramNotifier == null) return;
    final query = _params
        .where((e) => e.enabled && e.key.isNotEmpty)
        .map((e) => '${e.key}=${e.value}'.replaceAll('&', '%26'))
        .join('&');
    widget.paramNotifier?.onParamChange(query);
  }

  Map<String, List<String>> getParams() {
    final map = <String, List<String>>{};
    for (final kv in _params) {
      if (kv.key.isEmpty || !kv.enabled) continue;
      (map[kv.key] ??= []).add(kv.value);
    }
    return map;
  }

  void refreshParam(Map<String, List<String>>? headers) {
    _params.clear();
    setState(() {
      headers?.forEach((name, values) {
        for (final val in values) {
          _params.add(KeyVal(name, val));
        }
      });
    });
  }

  void setParam(String name, String value) {
    KeyVal? matched;
    for (final kv in _params) {
      if (kv.key.toLowerCase() == name.toLowerCase()) {
        matched = kv;
        break;
      }
    }
    setState(() {
      if (matched != null) {
        matched.enabled = true;
        matched.key = name;
        matched.value = value;
      } else {
        _params.add(KeyVal(name, value));
      }
    });
    notifierChange();
  }

  void removeParam(String name) {
    final before = _params.length;
    setState(() => _params.removeWhere((kv) => kv.key.toLowerCase() == name.toLowerCase()));
    if (_params.length != before) notifierChange();
  }

  Future<void> _modifyParam(KeyVal keyVal, {bool isNew = false}) async {
    final keyCtrl = TextEditingController(text: keyVal.key);
    final valCtrl = EnvHighlightTextEditingController(text: keyVal.value);
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(widget.title, style: const TextStyle(fontSize: 15)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: keyCtrl,
              decoration: const InputDecoration(labelText: 'Key', border: OutlineInputBorder(), isDense: true),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: valCtrl,
              minLines: 1,
              maxLines: 5,
              decoration: const InputDecoration(labelText: 'Value', border: OutlineInputBorder(), isDense: true),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(localizations.cancel)),
          TextButton(onPressed: () => Navigator.of(ctx).pop(true), child: Text(localizations.confirm)),
        ],
      ),
    );
    if (saved == true) {
      setState(() {
        keyVal.key = keyCtrl.text;
        keyVal.value = valCtrl.text;
        if (isNew && keyVal.key.isNotEmpty) _params.add(keyVal);
      });
      notifierChange();
    }
    keyCtrl.dispose();
    valCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ..._params.map((kv) {
          return Column(
            children: [
              InkWell(
                onTap: widget.readOnly ? null : () => _modifyParam(kv),
                onLongPress: () {
                  Clipboard.setData(ClipboardData(text: '${kv.key}: ${kv.value}'));
                  FlutterToastr.show(localizations.copied, context);
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
                  child: Row(
                    children: [
                      if (!widget.readOnly)
                        Checkbox(
                          value: kv.enabled,
                          visualDensity: const VisualDensity(horizontal: -4, vertical: -4),
                          onChanged: (v) {
                            setState(() => kv.enabled = v ?? true);
                            notifierChange();
                          },
                        ),
                      Expanded(
                        flex: 4,
                        child: Text(
                          kv.key,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            color: kv.enabled ? null : Theme.of(context).hintColor,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 6,
                        child: buildEnvHighlightText(
                          context,
                          kv.value,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            color: kv.enabled ? null : Theme.of(context).hintColor,
                          ),
                        ),
                      ),
                      if (!widget.readOnly)
                        IconButton(
                          iconSize: 18,
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(Icons.remove_circle_outline),
                          onPressed: () {
                            setState(() => _params.remove(kv));
                            notifierChange();
                          },
                        ),
                    ],
                  ),
                ),
              ),
              const Divider(height: 1, thickness: 0.3),
            ],
          );
        }),
        if (!widget.readOnly)
          TextButton.icon(
            icon: const Icon(Icons.add, size: 18),
            label: Text('${localizations.add} ${widget.title}'),
            onPressed: () => _modifyParam(KeyVal('', ''), isNew: true),
          ),
      ],
    );
  }
}
