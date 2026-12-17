import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:proxypin/network/bin/configuration.dart';
import 'package:proxypin/network/components/manager/request_rewrite_manager.dart';
import 'package:proxypin/network/components/manager/rewrite_rule.dart';
import 'package:proxypin/network/channel/network.dart';
import 'package:proxypin/network/handle/http_proxy_handle.dart';
import 'package:proxypin/network/http/codec.dart';
import 'package:proxypin/network/http/http.dart';
import 'package:proxypin/network/util/file_read.dart';

/// Regression for #1058: a request redirected to another origin must not
/// leave its upstream channel in [ChannelContext.serverChannel], where the
/// next request on the same client connection would reuse it regardless of
/// the next request's target host.
void main() {
  late Directory work;
  late HttpServer originA;
  late HttpServer originB;
  late Server proxy;
  late int proxyPort;
  late RequestRewriteManager rewriteManager;

  final requestsA = <HttpRequestRecord>[];
  final requestsB = <HttpRequestRecord>[];

  setUpAll(() async {
    final previousHome = FileRead.userHome;
    work = await Directory.systemTemp.createTemp('proxypin-redirect-reuse-');
    FileRead.userHome = work.path;
    addTearDown(() async {
      FileRead.userHome = previousHome;
      await work.delete(recursive: true);
    });

    originA = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    originB = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);

    void serve(HttpServer server, String name, List<HttpRequestRecord> records) {
      server.listen((request) async {
        records.add(HttpRequestRecord(request.method, request.uri.path, request.headers.host));
        if (name == 'B' && request.method == 'OPTIONS') {
          request.response.statusCode = 405;
        }
        request.response.headers.set('Connection', 'keep-alive');
        request.response.write(name);
        await request.response.close();
      });
    }

    serve(originA, 'A', requestsA);
    serve(originB, 'B', requestsB);

    rewriteManager = await RequestRewriteManager.instance;
    final previousEnabled = rewriteManager.enabled;
    final previousRules = List<RequestRewriteRule>.from(rewriteManager.rules);
    final previousItems = Map<RequestRewriteRule, List<RewriteItem>>.from(rewriteManager.rewriteItemsCache);
    addTearDown(() {
      rewriteManager.enabled = previousEnabled;
      rewriteManager.rules
        ..clear()
        ..addAll(previousRules);
      rewriteManager.rewriteItemsCache
        ..clear()
        ..addAll(previousItems);
    });

    final rule = RequestRewriteRule(
      enabled: true,
      url: 'http://127.0.0.1:${originA.port}/api/redirect',
      type: RuleType.redirect,
      method: HttpMethod.post,
    );
    final item = RewriteItem(RewriteType.redirect, true)..redirectUrl = 'http://127.0.0.1:${originB.port}/redirected';
    rewriteManager.enabled = true;
    rewriteManager.rules
      ..clear()
      ..add(rule);
    rewriteManager.rewriteItemsCache
      ..clear()
      ..[rule] = [item];

    final config = Configuration.fromJson({
      'enableSsl': false,
      'enableSocks5': false,
      'enableSystemProxy': false,
      'enabledHttp2': false,
    });
    proxy = Server(config);
    proxy.initChannel((channel) {
      channel.dispatcher.handle(
        HttpRequestCodec(),
        HttpResponseCodec(),
        HttpProxyChannelHandler(listener: null, interceptors: const []),
      );
    });
    proxyPort = (await proxy.bind(0)).port;
    addTearDown(() async {
      await proxy.stop();
      await originA.close(force: true);
      await originB.close(force: true);
    });
  });

  setUp(() {
    requestsA.clear();
    requestsB.clear();
  });

  test('OPTIONS after a cross-origin POST redirect stays on its own origin', () async {
    final client = await _ProxyClient.connect(proxyPort);
    addTearDown(client.close);

    final post = await client.send('POST', originA.port, '/api/redirect');
    expect(post.statusCode, 200);
    expect(post.body, 'B');
    expect(requestsB.single.path, '/redirected');

    // 等临时上游关闭事件走完，确认它不会连带关闭仍需复用的客户端连接。
    await Future<void>.delayed(const Duration(milliseconds: 200));

    final options = await client.send('OPTIONS', originA.port, '/api/redirect');
    expect(options.statusCode, 200, reason: 'OPTIONS must be answered by A, not B');
    expect(options.body, 'A');
    expect(requestsA.where((r) => r.method == 'OPTIONS'), hasLength(1));
    expect(requestsB.where((r) => r.method == 'OPTIONS'), isEmpty);
  });
}

class HttpRequestRecord {
  final String method;
  final String path;
  final String? host;

  HttpRequestRecord(this.method, this.path, this.host);
}

class _ProxyClient {
  final Socket _socket;
  final BytesBuilder _buffer = BytesBuilder();
  final List<Completer<_RawResponse>> _pending = [];
  final List<_RawResponse> _responses = [];
  bool _closed = false;

  _ProxyClient(this._socket) {
    _socket.listen(
      _onData,
      onError: (Object error, StackTrace trace) {
        _failPending(error);
      },
      onDone: () {
        _closed = true;
        _failPending(StateError('proxy connection closed'));
      },
    );
  }

  static Future<_ProxyClient> connect(int port) async {
    final socket = await Socket.connect(InternetAddress.loopbackIPv4, port);
    return _ProxyClient(socket);
  }

  Future<_RawResponse> send(String method, int originPort, String path) async {
    final completer = Completer<_RawResponse>();
    _pending.add(completer);
    _socket.add(
      utf8.encode(
        '$method http://127.0.0.1:$originPort$path HTTP/1.1\r\n'
        'Host: 127.0.0.1:$originPort\r\n'
        'Content-Length: 0\r\n'
        'Connection: keep-alive\r\n'
        '\r\n',
      ),
    );
    await _socket.flush();
    return completer.future.timeout(const Duration(seconds: 8));
  }

  void _onData(List<int> data) {
    _buffer.add(data);
    final bytes = _buffer.takeBytes();
    var offset = 0;

    while (true) {
      final headerEnd = _indexOfHeaderEnd(bytes, offset);
      if (headerEnd < 0) break;
      final headerText = utf8.decode(bytes.sublist(offset, headerEnd));
      final lengthMatch = RegExp(r'content-length:\s*(\d+)', caseSensitive: false).firstMatch(headerText);
      final contentLength = int.tryParse(lengthMatch?.group(1) ?? '') ?? 0;
      final bodyStart = headerEnd + 4;
      if (bytes.length < bodyStart + contentLength) break;

      final statusLine = headerText.split('\r\n').first;
      final statusCode = int.parse(statusLine.split(' ')[1]);
      final body = utf8.decode(bytes.sublist(bodyStart, bodyStart + contentLength));
      final response = _RawResponse(statusCode, body);
      offset = bodyStart + contentLength;

      if (_pending.isNotEmpty) {
        final completer = _pending.removeAt(0);
        if (!completer.isCompleted) completer.complete(response);
      } else {
        _responses.add(response);
      }
    }

    if (offset < bytes.length) _buffer.add(bytes.sublist(offset));
  }

  static int _indexOfHeaderEnd(List<int> bytes, int offset) {
    for (var i = offset; i < bytes.length - 3; i++) {
      if (bytes[i] == 13 && bytes[i + 1] == 10 && bytes[i + 2] == 13 && bytes[i + 3] == 10) {
        return i;
      }
    }
    return -1;
  }

  void _failPending(Object error) {
    for (final completer in _pending) {
      if (!completer.isCompleted) completer.completeError(error);
    }
    _pending.clear();
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _socket.destroy();
  }
}

class _RawResponse {
  final int statusCode;
  final String body;

  _RawResponse(this.statusCode, this.body);
}
