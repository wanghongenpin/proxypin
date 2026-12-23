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
import 'dart:io';

import 'package:get/get.dart';
import 'package:proxypin/network/http/content_type.dart';
import 'package:proxypin/network/http/http.dart';

/// @author wanghongen
/// 2023/8/4
class SearchModel {
  String? keyword;

  //是否区分大小写
  RxBool caseSensitive = RxBool(false);

  //是否使用正则表达式
  RxBool isRegExp = RxBool(false);

  //搜索范围
  Set<Option> searchOptions = {Option.url};

  //请求方法
  HttpMethod? requestMethod;

  //请求类型
  ContentType? requestContentType;

  //响应类型（空集合表示不过滤，支持多选）
  Set<ContentType> responseContentTypes = {};

  // 状态码范围（包含两端）
  int? statusCodeFrom;
  int? statusCodeTo;

  // 耗时范围，单位毫秒（包含两端）
  int? durationFromMs;
  int? durationToMs;

  // 协议过滤，可选：HTTP (any), WS, SSE, HTTP1, H2. 如果为空则不过滤
  Set<Protocol> protocols = {};

  // 客户端设备来源；clientHost 非空时进一步限定到具体客户端 IP
  ClientSource clientSource = ClientSource.all;
  String? clientHost;

  // 应用进程 ID，unknownApplicationId 表示未识别到应用的请求
  String? applicationId;

  static const String unknownApplicationId = '__unknown_application__';

  SearchModel([this.keyword]);

  // Only persist the keyword and how it is matched, not temporary traffic filters.
  Map<String, dynamic> toSearchPreferences() => {
        'keyword': keyword,
        'options': searchOptions.map((option) => option.name).toList(),
        'caseSensitive': caseSensitive.value,
        'isRegExp': isRegExp.value,
      };

  factory SearchModel.fromSearchPreferences(Map<String, dynamic> json) {
    final keyword = json['keyword'];
    final model = SearchModel(keyword is String ? keyword : null);
    final names = json['options'];
    if (names is List) {
      final options = Option.values.where((option) => names.contains(option.name)).toSet();
      // An explicitly empty scope is valid. Fall back to URL for unknown names.
      if (names.isEmpty || options.isNotEmpty) model.searchOptions = options;
    }
    model.caseSensitive.value = json['caseSensitive'] == true;
    model.isRegExp.value = json['isRegExp'] == true;
    return model;
  }

  bool get isNotEmpty {
    return keyword?.trim().isNotEmpty == true ||
        requestMethod != null ||
        requestContentType != null ||
        responseContentTypes.isNotEmpty ||
        statusCodeFrom != null ||
        statusCodeTo != null ||
        durationFromMs != null ||
        durationToMs != null ||
        protocols.isNotEmpty ||
        clientSource != ClientSource.all ||
        clientHost != null ||
        applicationId != null;
  }

  bool get isEmpty {
    return !isNotEmpty;
  }

  ///复制对象
  SearchModel clone() {
    var searchModel = SearchModel(keyword);
    searchModel.searchOptions = Set.from(searchOptions);
    searchModel.requestMethod = requestMethod;
    searchModel.requestContentType = requestContentType;
    searchModel.responseContentTypes = Set.from(responseContentTypes);
    searchModel.statusCodeFrom = statusCodeFrom;
    searchModel.statusCodeTo = statusCodeTo;
    searchModel.durationFromMs = durationFromMs;
    searchModel.durationToMs = durationToMs;
    searchModel.protocols = Set.from(protocols);
    searchModel.clientSource = clientSource;
    searchModel.clientHost = clientHost;
    searchModel.applicationId = applicationId;
    searchModel.caseSensitive = RxBool(caseSensitive.value);
    searchModel.isRegExp = RxBool(isRegExp.value);
    return searchModel;
  }

  @override
  String toString() {
    return 'SearchModel{keyword: $keyword, isRegExp: ${isRegExp.value}, searchOptions: $searchOptions, responseContentTypes: $responseContentTypes, requestMethod: $requestMethod, requestContentType: $requestContentType, statusRange: [$statusCodeFrom-$statusCodeTo], durationRangeMs: [$durationFromMs-$durationToMs], protocols: $protocols}';
  }

  /// 根据 keyword、caseSensitive、isRegExp 构造一个文本匹配函数。
  /// keyword 为空时返回 null，调用方应自行处理（视作不过滤）。
  /// 正则编译失败时返回一个永远不匹配的 matcher，避免输入半截正则时一直抛异常。
  bool Function(String) buildMatcher() {
    final pattern = keyword;
    if (pattern == null || pattern.isEmpty) {
      return (_) => true;
    }

    if (isRegExp.value) {
      try {
        final regex = RegExp(pattern, caseSensitive: caseSensitive.value);
        return regex.hasMatch;
      } catch (_) {
        return (_) => false;
      }
    }

    if (caseSensitive.value) {
      return (text) => text.contains(pattern);
    }
    final lowered = pattern.toLowerCase();
    return (text) => text.toLowerCase().contains(lowered);
  }

  ///是否匹配
  bool filter(HttpRequest request, HttpResponse? response) {
    if (isEmpty) {
      return true;
    }

    if (!matchesClient(request.remoteHost)) {
      return false;
    }
    if (applicationId != null) {
      final appId = request.processInfo?.id;
      if (applicationId == unknownApplicationId) {
        if (appId != null && appId.isNotEmpty) return false;
      } else if (appId != applicationId) {
        return false;
      }
    }
    if (requestMethod != null && requestMethod != request.method) {
      return false;
    }
    if (requestContentType != null && request.contentType != requestContentType) {
      return false;
    }

    if (responseContentTypes.isNotEmpty && !responseContentTypes.contains(response?.contentType)) {
      return false;
    }

    // status range
    if ((statusCodeFrom != null || statusCodeTo != null) && response != null) {
      var code = response.status.code;
      if (statusCodeFrom != null && code < statusCodeFrom!) {
        return false;
      }
      if (statusCodeTo != null && code > statusCodeTo!) {
        return false;
      }
    }

    // duration range
    if ((durationFromMs != null || durationToMs != null) && response != null) {
      var cost = response.responseTime.difference(request.requestTime).inMilliseconds;
      if (durationFromMs != null && cost < durationFromMs!) {
        return false;
      }
      if (durationToMs != null && cost > durationToMs!) {
        return false;
      }
    }

    // protocol filters
    if (protocols.isNotEmpty) {
      bool matched = false;
      for (var p in protocols) {
        if (_matchProtocol(p, request, response)) {
          matched = true;
          break;
        }
      }
      if (!matched) {
        return false;
      }
    }

    if (keyword == null || keyword?.isEmpty == true || searchOptions.isEmpty) {
      return true;
    }

    final matches = buildMatcher();
    for (var option in searchOptions) {
      if (keywordFilter(matches, option, request, response)) {
        return true;
      }
    }

    return false;
  }

  /// 按接入代理的客户端地址筛选；指定 [clientHost] 时优先匹配具体设备。
  bool matchesClient(String? host) {
    if (clientHost != null) return host == clientHost;
    switch (clientSource) {
      case ClientSource.all:
        return true;
      case ClientSource.local:
        return isLocalClient(host);
      case ClientSource.remote:
        return isRemoteClient(host);
    }
  }

  static bool isLocalClient(String? host) => host != null && host.isNotEmpty && !isRemoteClient(host);

  /// [remoteHost] 是接入代理的客户端地址。缺少该信息的历史请求不匹配。
  static bool isRemoteClient(String? host) {
    if (host == null || host.isEmpty || host.toLowerCase() == 'localhost') {
      return false;
    }
    final address = InternetAddress.tryParse(host.split('%').first);
    if (address == null) {
      return false;
    }
    final normalizedHost = address.address.toLowerCase();
    if ((address.type == InternetAddressType.IPv4 && normalizedHost.startsWith('127.')) ||
        normalizedHost.startsWith('::ffff:127.')) {
      return false;
    }
    return !address.isLoopback;
  }

  bool _matchProtocol(Protocol p, HttpRequest request, HttpResponse? response) {
    switch (p) {
      case Protocol.https:
        return request.hostAndPort?.scheme == 'https://';
      case Protocol.http:
        return request.requestUrl.startsWith('http://');
      case Protocol.ws:
        return request.isWebSocket || (response != null && response.isWebSocket == true);
      case Protocol.sse:
        return response?.contentType == ContentType.sse;
      case Protocol.http1:
        return request.protocolVersion == 'HTTP/1.1';
      case Protocol.h2:
        return request.protocolVersion == 'HTTP/2' || request.protocolVersion == 'h2';
    }
  }

  ///关键字过滤
  bool keywordFilter(
      bool Function(String) matches, Option option, HttpRequest request, HttpResponse? response) {
    if (option == Option.url) {
      return matches(request.requestUrl);
    }

    if (option == Option.method) {
      return matches(request.method.name);
    }
    if (option == Option.responseContentType && response != null && matches(response.headers.contentType)) {
      return true;
    }

    if (option == Option.requestBody) {
      if (matches(request.bodyAsString)) {
        return true;
      }
      // 仅在用户明确勾选了 WS 协议筛选时才扫描 WebSocket/SSE 等流式消息帧，避免大连接搜索卡顿
      if (protocols.contains(Protocol.ws) &&
          request.messages.isNotEmpty &&
          request.messages.any((m) => matches(m.payloadDataAsString))) {
        return true;
      }
    }
    if (option == Option.responseBody && response != null) {
      if (matches(response.bodyAsString)) {
        return true;
      }
      // 仅在用户明确勾选了 WS 协议筛选时才扫描 WebSocket/SSE 等流式消息帧，避免大连接搜索卡顿
      if (protocols.contains(Protocol.ws) &&
          response.messages.isNotEmpty &&
          response.messages.any((m) => matches(m.payloadDataAsString))) {
        return true;
      }
    }

    if (option == Option.requestHeader || option == Option.responseHeader) {
      var entries = option == Option.requestHeader ? request.headers.entries : response?.headers.entries ?? [];

      for (var entry in entries) {
        if (matches(entry.key) || entry.value.any(matches)) {
          return true;
        }
      }
    }
    return false;
  }
}

enum Option {
  url,
  method,
  responseContentType,
  requestHeader,
  requestBody,
  responseHeader,
  responseBody,
}

/// 协议快速筛选
enum Protocol { http, https, ws, sse, http1, h2 }

/// 接入代理的客户端来源
enum ClientSource { all, local, remote }
