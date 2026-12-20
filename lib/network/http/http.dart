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
import 'dart:io' show zlib;
import 'dart:isolate';

import 'package:proxypin/network/channel/host_port.dart';
import 'package:proxypin/network/http/content_type.dart';
import 'package:proxypin/network/http/websocket.dart';
import 'package:proxypin/network/util/compress.dart';
import 'package:proxypin/network/util/logger.dart';
import 'package:proxypin/network/util/process_info.dart';
import 'package:proxypin/network/util/random.dart';

import 'http_headers.dart';

///定义HTTP消息的接口，为HttpRequest和HttpResponse提供公共属性。
///@author WangHongEn
abstract class HttpMessage {
  /// HTTP/1.1
  static const String http1Version = "HTTP/1.1";

  ///内容类型
  static final Map<String, ContentType> contentTypes = {
    "javascript": ContentType.js,
    "text/css": ContentType.css,
    "font-woff": ContentType.font,
    "text/html": ContentType.html,
    "application/xhtml+xml": ContentType.html,
    "+xml": ContentType.xml,
    "application/xml": ContentType.xml,
    "text/xml": ContentType.xml,
    "text/plain": ContentType.text,
    "application/x-www-form-urlencoded": ContentType.formUrl,
    "form-data": ContentType.formData,
    "image": ContentType.image,
    "video": ContentType.video,
    "application/json": ContentType.json,
    "text/event-stream": ContentType.sse,
  };

  String protocolVersion;

  final HttpHeaders headers = HttpHeaders();

  /// HTTP/2 尾随头部（如 gRPC 的 grpc-status / grpc-message）。
  /// 没有 trailers 时为 null；与初始 [headers] 分开保存，避免污染响应头。
  HttpHeaders? trailers;

  int get contentLength => headers.contentLength;

  String? get requestUrl;

  //报文大小
  int? packageSize;

  List<int>? _body;
  String? _bodyString;

  String? remoteHost;
  int? remotePort;

  String requestId = (DateTime.now().millisecondsSinceEpoch).toRadixString(36) + RandomUtil.randomString(8); //请求id
  int? streamId; // http2 streamId

  /// 大 body 流式转发模式：为 true 时 encoder 只输出 headers，
  /// body 字节由上层通过 raw / forward 透传，避免累积到内存。
  bool streamingBody = false;

  /// 内部转发标记：本次只编码 trailing HEADERS，不重发初始头和 body。
  /// 用于已经以 [streamingBody] 发出初始 HEADERS 的请求。
  bool encodeTrailersOnly = false;

  HttpMessage(this.protocolVersion);

  //json序列化
  factory HttpMessage.fromJson(Map<String, dynamic> json) {
    if (json["_class"] == "HttpRequest") {
      return HttpRequest.fromJson(json);
    }

    return HttpResponse.fromJson(json);
  }

  Map<String, dynamic> toJson();

  /// 是否是websocket协议
  bool get isWebSocket => headers.get("Upgrade") == 'websocket';

  ContentType get contentType => contentTypes.entries
      .firstWhere((element) => headers.contentType.contains(element.key),
          orElse: () => const MapEntry("unknown", ContentType.http))
      .value;

  List<int>? get body => _body;

  set body(List<int>? body) {
    _body = body;
    _bodyString = null;
  }

  ///获取消息体编码
  String? get charset {
    var contentType = headers.contentType;
    if (contentType.isEmpty) {
      return 'utf-8';
    }

    MediaType? mediaType = MediaType.valueOf(contentType);
    if (mediaType == null) {
      return 'utf-8';
    }
    return mediaType.charset ?? MediaType.defaultCharset(mediaType);
  }

  /// Safe UI preview string avoiding synchronous freezes on payloads > 2MB (#701, #986, #839).
  String getBodyPreviewString({int maxBytes = 2 * 1024 * 1024, String? charset}) {
    if (body != null && body!.length > maxBytes) {
      return '[Large body: ${(body!.length / 1024 / 1024).toStringAsFixed(2)} MB — use export/download to view full content]';
    }
    return getBodyString(charset: charset);
  }

  ///获取消息
  String get bodyAsString {
    return getBodyString(charset: 'utf-8');
  }

  String getBodyString({String? charset}) {
    if (body == null || body?.isEmpty == true) {
      return "";
    }

    if (_bodyString != null) {
      return _bodyString!;
    }

    charset ??= this.charset;
    try {
      List<int> rawBody = body!;

      if (headers.isGzip) {
        rawBody = gzipDecode(body!);
      } else if (headers.contentEncoding == 'br') {
        rawBody = brDecode(body!);
      } else if (headers.contentEncoding == 'deflate') {
        rawBody = zlibDecode(body!);
      }

      if (charset == 'utf-8' || charset == 'utf8') {
        return utf8.decode(rawBody);
      }

      return String.fromCharCodes(rawBody);
    } catch (e) {
      return String.fromCharCodes(body!);
    }
  }

  Future<String> decodeBodyString() async {
    if (body == null || body?.isEmpty == true) {
      return "";
    }

    if (_bodyString != null) {
      return _bodyString!;
    }

    List<int> rawBody = body!;
    if (headers.contentEncoding == 'zstd') {
      rawBody = await zstdDecode(body!) ?? [];
      final decoded = (charset == 'utf-8' || charset == 'utf8')
          ? utf8.decode(rawBody)
          : String.fromCharCodes(rawBody);
      if (rawBody.length <= 2 * 1024 * 1024) {
        _bodyString = decoded;
      }
      return decoded;
    }

    return getBodyString();
  }

  Future<List<int>?> decodeBodyBytes() async {
    final bytes = body;
    if (bytes == null || bytes.isEmpty) return bytes;
    final encoding = headers.contentEncoding;
    if (encoding == null || encoding.isEmpty || encoding == 'identity') return bytes;

    final decoded = encoding == 'zstd' ? await zstdDecode(bytes) : await _decodeBodyInIsolate(bytes, encoding);
    return identical(decoded, bytes) ? null : decoded;
  }

  static Future<List<int>?> _decodeBodyInIsolate(List<int> bytes, String encoding) => Isolate.run(() {
        return switch (encoding) {
          'gzip' => gzipDecode(bytes),
          'br' => brDecode(bytes),
          'deflate' => _decodeDeflate(bytes),
          _ => null,
        };
      });

  static List<int> _decodeDeflate(List<int> bytes) {
    try {
      return zlib.decode(bytes);
    } on FormatException {
      return zlibDecode(bytes);
    }
  }

  List<String> get cookies => headers.cookies;

  List<WebSocketFrame> messages = [];

  /// SSE and websocket frames are not stored in [body].
  String? get messagesText {
    if (messages.isEmpty || (!isWebSocket && contentType != ContentType.sse)) return null;
    return messages.map((e) => e.payloadDataAsString).join('\n');
  }
}

///HTTP请求。
class HttpRequest extends HttpMessage {
  String _uri;
  HttpMethod method;

  HostAndPort? hostAndPort;
  DateTime requestTime = DateTime.now(); //请求时间
  HttpResponse? response;
  Map<String, dynamic> attributes = {};
  ProcessInfo? processInfo;

  String get uri => _uri;

  set uri(String uri) {
    _uri = uri;
    _requestUri = null;
  }

  HttpRequest(this.method, this._uri, {String protocolVersion = "HTTP/1.1"}) : super(protocolVersion);

  String? remoteDomain() {
    if (protocolVersion == 'MQTT') {
      final target = Uri.tryParse(uri);
      return target == null ? null : 'mqtts://${target.host}:${target.port}';
    }
    if (hostAndPort == null && HostAndPort.startsWithScheme(uri)) {
      try {
        var uri = Uri.parse(this.uri);
        return '${uri.scheme}://${uri.host}${uri.hasPort ? ':${uri.port}' : ''}';
      } catch (e) {
        return null;
      }
    }

    return hostAndPort?.domain;
  }

  @override
  String get requestUrl {
    if (protocolVersion == 'MQTT') return uri;
    if (HostAndPort.startsWithScheme(uri)) {
      return uri;
    }

    if (method == HttpMethod.connect) {
      return "${hostAndPort?.scheme ?? 'http://'}$uri";
    }

    return '${remoteDomain()}$uri';
  }

  /// 请求的uri
  Uri? _requestUri;

  Uri? get requestUri {
    try {
      _requestUri ??= Uri.parse(requestUrl);
      return _requestUri;
    } catch (e) {
      logger.w('parse uri error $requestUrl  ${hostAndPort?.scheme} ${hostAndPort?.host}: $e');
      return null;
    }
  }

  ///域名+路径
  String get domainPath => '${remoteDomain()}$path';

  /// 请求的path
  String get path => requestUri?.path ?? '';

  /// path and query
  String get pathAndQuery => '${requestUri?.path}${requestUri?.hasQuery == true ? '?${requestUri?.query}' : ''}';

  Map<String, String> get queries => requestUri?.queryParameters ?? {};

  /// GraphQL operationName，懒解析并缓存
  String? get graphqlOperationName {
    _parseGraphql();
    return attributes['_graphqlOperationName'] as String?;
  }

  /// GraphQL 操作类型：query / mutation / subscription，懒解析并缓存
  String? get graphqlOperationType {
    _parseGraphql();
    return attributes['_graphqlOperationType'] as String?;
  }

  /// 解析 GraphQL 请求体，提取 operationName 与操作类型，结果缓存到 attributes
  void _parseGraphql() {
    if (attributes.containsKey('_graphqlOperationName')) {
      return;
    }

    String? name;
    String? type;
    try {
      if (body != null && body!.isNotEmpty) {
        // 兼容 application/json、application/graphql、application/graphql+json 等
        var isGraphqlContentType = contentType == ContentType.json || headers.contentType.contains('graphql');
        if (isGraphqlContentType) {
          var bodyStr = bodyAsString;
          if (bodyStr.startsWith('{')) {
            var json = jsonDecode(bodyStr);
            if (json is Map) {
              if (json['operationName'] is String && (json['operationName'] as String).isNotEmpty) {
                name = json['operationName'] as String;
              }
              if (json['query'] is String) {
                type = _parseGraphqlOperationType(json['query'] as String);
              }
            }
          }
        }
      }
    } catch (_) {}

    attributes['_graphqlOperationName'] = name;
    attributes['_graphqlOperationType'] = type;
  }

  /// 从 GraphQL query 文本判断操作类型；匿名简写 `{ ... }` 视为 query
  static String? _parseGraphqlOperationType(String query) {
    var trimmed = query.trimLeft();
    var match = RegExp(r'^(query|mutation|subscription)\b').firstMatch(trimmed);
    if (match != null) {
      return match.group(1);
    }
    if (trimmed.startsWith('{')) {
      return 'query';
    }
    return null;
  }

  ///获取消息体编码
  @override
  String? get charset {
    return super.charset ?? 'utf-8';
  }

  ///复制请求
  HttpRequest copy({String? uri}) {
    var request = HttpRequest(method, uri ?? this.uri, protocolVersion: protocolVersion);
    request.headers.addAll(headers);
    if (uri != null && !uri.startsWith('/')) {
      request.hostAndPort = HostAndPort.of(uri);
    }
    request.hostAndPort ??= hostAndPort;
    request.streamId = streamId;
    request.body = body;
    request.messages = messages;
    if (trailers != null) request.trailers = HttpHeaders()..addAll(trailers);
    return request;
  }

  @override
  Map<String, dynamic> toJson() {
    return {
      '_class': 'HttpRequest',
      '_id': requestId,
      'uri': requestUrl,
      'method': method.name,
      'protocolVersion': protocolVersion,
      'packageSize': packageSize,
      'headers': headers.toJson(),
      if (trailers != null) 'trailers': trailers!.toJson(),
      'body': body == null ? null : String.fromCharCodes(body!),
      'requestTime': requestTime.millisecondsSinceEpoch,
      'messages': messages.map((e) => e.toJson()).toList(),
    };
  }

  factory HttpRequest.fromJson(Map<String, dynamic> json) {
    var request = HttpRequest(HttpMethod.valueOf(json['method']), json['uri'],
        protocolVersion: json['protocolVersion'] ?? "HTTP/1.1");

    request.requestId = json['_id'] ?? request.requestId;
    request.headers.addAll(HttpHeaders.fromJson(json['headers']));
    if (json['trailers'] is Map) {
      request.trailers = HttpHeaders.fromJson(Map<String, dynamic>.from(json['trailers']));
    }
    request.body = json['body']?.toString().codeUnits;
    if (json['requestTime'] != null) {
      request.requestTime = DateTime.fromMillisecondsSinceEpoch(json['requestTime']);
    }

    if (json['messages'] is List) {
      request.messages = (json['messages'] as List)
          .whereType<Map>()
          .map((e) => WebSocketFrame.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    }
    request.packageSize = json['packageSize'];
    return request;
  }

  @override
  String toString() {
    return 'HttpRequest{version: $protocolVersion, uri: $uri, method: ${method.name}, headers: $headers, contentLength: $contentLength, bodyLength: ${body?.length}}';
  }
}

///HTTP响应。
class HttpResponse extends HttpMessage {
  HttpStatus status;
  DateTime responseTime = DateTime.now();
  HttpRequest? request;
  String? _requestUrl;

  @override
  String? get requestUrl => request?.requestUrl ?? _requestUrl;

  HttpResponse(this.status, {String protocolVersion = "HTTP/1.1"}) : super(protocolVersion);

  /// 复制响应
  HttpResponse copy() {
    var response = HttpResponse(status, protocolVersion: protocolVersion);
    response.headers.addAll(headers);
    if (trailers != null) response.trailers = HttpHeaders()..addAll(trailers);
    response.body = body;
    response.request = request;
    response.messages = messages;
    return response;
  }

  String costTime() {
    if (request == null) {
      return '';
    }
    var cost = responseTime.difference(request!.requestTime).inMilliseconds;
    if (cost > 1000) {
      return '${(cost / 1000).toStringAsFixed(2)}s';
    }
    return '${cost}ms';
  }

  //json序列化
  factory HttpResponse.fromJson(Map<String, dynamic> json) {
    var httpResponse = HttpResponse(HttpStatus(json['status']['code'], json['status']['reasonPhrase']),
        protocolVersion: json['protocolVersion'])
      ..headers.addAll(HttpHeaders.fromJson(json['headers']))
      ..body = json['body']?.toString().codeUnits;
    if (json['trailers'] is Map) {
      httpResponse.trailers = HttpHeaders.fromJson(Map<String, dynamic>.from(json['trailers']));
    }
    if (json['responseTime'] != null) {
      httpResponse.responseTime = DateTime.fromMillisecondsSinceEpoch(json['responseTime']);
    }
    if (json['messages'] is List) {
      httpResponse.messages = (json['messages'] as List)
          .where((e) => e is Map)
          .map((e) => WebSocketFrame.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    }
    httpResponse.packageSize = json['packageSize'];
    httpResponse._requestUrl = json['requestUrl'];
    return httpResponse;
  }

  @override
  Map<String, dynamic> toJson() {
    return {
      '_class': 'HttpResponse',
      'requestUrl': request?.requestUrl ?? _requestUrl,
      'protocolVersion': protocolVersion,
      'packageSize': packageSize,
      'status': {
        'code': status.code,
        'reasonPhrase': status.reasonPhrase,
      },
      'headers': headers.toJson(),
      if (trailers != null) 'trailers': trailers!.toJson(),
      'body': body == null ? null : String.fromCharCodes(body!),
      'responseTime': responseTime.millisecondsSinceEpoch,
      'messages': messages.map((e) => e.toJson()).toList(),
    };
  }

  @override
  String toString() {
    return 'HttpResponse{status: ${status.code}, protocolVersion: $protocolVersion headers: $headers, contentLength: $contentLength, bodyLength: ${body?.length}}';
  }
}

///HTTP请求方法。
enum HttpMethod {
  mqtt("MQTT"),
  get("GET"),
  post("POST"),
  put("PUT"),
  patch("PATCH"),
  delete("DELETE"),
  options("OPTIONS"),
  head("HEAD"),
  trace("TRACE"),
  connect("CONNECT"),
  propfind("PROPFIND"),
  report("REPORT"),
  ;

  final String name;

  const HttpMethod(this.name);

  static HttpMethod valueOf(String name) {
    try {
      return HttpMethod.values.firstWhere((element) => element.name == name.toUpperCase());
    } catch (error) {
      logger.e("HttpMethod error $name :$error");
      rethrow;
    }
  }

  static List<HttpMethod> methods() {
    return values
        .where((method) => method != HttpMethod.propfind && method != HttpMethod.report && method != HttpMethod.mqtt)
        .toList();
  }
}

///HTTP响应状态。
class HttpStatus {
  /// 200 OK
  static final HttpStatus ok = newStatus(200, "OK");

  /// 400 Bad Request
  static final HttpStatus badRequest = newStatus(400, "Bad Request");

  /// 401 Unauthorized
  static final HttpStatus unauthorized = newStatus(401, "Unauthorized");

  /// 403 Forbidden
  static final HttpStatus forbidden = newStatus(403, "Forbidden");

  /// 404 Not Found
  static final HttpStatus notFound = newStatus(404, "Not Found");

  /// 500 Internal Server Error
  static final HttpStatus internalServerError = newStatus(500, "Internal Server Error");

  /// 502 Bad Gateway
  static final HttpStatus badGateway = newStatus(502, "Bad Gateway");

  /// 503 Service Unavailable
  static final HttpStatus serviceUnavailable = newStatus(503, "Service Unavailable");

  /// 504 Gateway Timeout
  static final HttpStatus gatewayTimeout = newStatus(504, "Gateway Timeout");

  static HttpStatus newStatus(int statusCode, String? reasonPhrase) {
    if (reasonPhrase == null) {
      return HttpStatus.valueOf(statusCode);
    }

    return HttpStatus(statusCode, reasonPhrase);
  }

  static HttpStatus valueOf(int code) {
    switch (code) {
      case 200:
        return ok;
      case 400:
        return badRequest;
      case 401:
        return unauthorized;
      case 403:
        return forbidden;
      case 404:
        return notFound;
      case 500:
        return internalServerError;
      case 502:
        return badGateway;
      case 503:
        return serviceUnavailable;
      case 504:
        return gatewayTimeout;
    }
    return HttpStatus(code, "");
  }

  final int code;
  String reasonPhrase;

  HttpStatus reason(String reasonPhrase) {
    this.reasonPhrase = reasonPhrase;
    return this;
  }

  HttpStatus(this.code, this.reasonPhrase);

  bool isSuccessful() {
    return code >= 200 && code < 300;
  }

  @override
  String toString() {
    return '$code  $reasonPhrase';
  }
}
