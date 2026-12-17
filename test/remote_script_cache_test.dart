import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:device_info_plus/device_info_plus.dart';
import 'package:http/testing.dart';
import 'package:proxypin/network/components/manager/script_manager.dart';

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  late Directory home;
  late ScriptManager scriptManager;

  setUpAll(() async {
    if (Platform.isWindows) {
      // device_info_plus 10.x 的 Windows 实现直接读取系统信息，不经过 MethodChannel。
      DeviceInfoPlusWindowsPlugin.registerWith();
    } else if (!Platform.isLinux) {
      messenger.setMockMethodCallHandler(const MethodChannel('dev.fluttercommunity.plus/device_info'), (call) async {
        return {
          'computerName': 'test',
          'hostName': 'test',
          'arch': 'test',
          'model': 'test',
          'modelName': 'test',
          'kernelVersion': 'test',
          'osRelease': 'test',
          'majorVersion': 1,
          'minorVersion': 0,
          'patchVersion': 0,
          'activeCPUs': 1,
          'memorySize': 1024,
          'cpuFrequency': 1,
          'systemGUID': 'test',
        };
      });
    }

    home = await Directory.systemTemp.createTemp('proxypin_remote_script_test');
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => home.path,
    );
    scriptManager = await ScriptManager.instance;
  });

  setUp(() async {
    await scriptManager.clean();
  });

  tearDownAll(() async {
    messenger.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), null);
    messenger.setMockMethodCallHandler(const MethodChannel('dev.fluttercommunity.plus/device_info'), null);
    if (await home.exists()) {
      await home.delete(recursive: true);
    }
  });

  ScriptItem remoteItem() => ScriptItem(true, 'remote', 'example.com/*', remoteUrl: 'https://example.com/script.js');

  Future<String> cachedContent(ScriptItem item) => File(home.path + item.scriptPath!).readAsString();

  Future<T> withClient<T>(MockClient mockClient, Future<T> Function() action) async {
    final previous = HttpOverrides.current;
    HttpOverrides.global = _MockHttpOverrides(mockClient);
    try {
      return await action();
    } finally {
      HttpOverrides.global = previous;
      mockClient.close();
    }
  }

  test('saved remote script survives reload when network is unavailable', () async {
    const content = '// 中文缓存 😀\nasync function onRequest(context, request) => request;';
    final offlineClient = MockClient((_) async => throw http.ClientException('offline'));
    final item = remoteItem();

    await withClient(offlineClient, () async {
      await scriptManager.addScript(item, content);
      await scriptManager.flushConfig();
      await scriptManager.reloadScript();

      expect(scriptManager.list, hasLength(1));
      final restored = scriptManager.list.single;
      expect(restored.remoteUrl, item.remoteUrl);
      expect(restored.scriptPath, isNotNull);
      expect(await scriptManager.getScript(restored), content);
      expect(await cachedContent(restored), content);
    });
    offlineClient.close();
  });

  test('successful download persists and HTTP or network errors keep last content', () async {
    await scriptManager.clean();
    final offlineClient = MockClient((_) async => throw http.ClientException('offline'));
    final legacy = remoteItem();
    await withClient(offlineClient, () async {
      await scriptManager.addScript(legacy, null);
      await scriptManager.flushConfig();
      await scriptManager.reloadScript();
      expect(await scriptManager.getScript(scriptManager.list.single), isEmpty);
    });
    await scriptManager.clean();

    var response = http.Response.bytes(utf8.encode('// 最新脚本'), 200);
    final downloadClient = MockClient((_) async => response);
    final item = remoteItem();
    await withClient(downloadClient, () async {
      await scriptManager.addScript(item, '// 首次下载');
      await scriptManager.flushConfig();
      await scriptManager.reloadScript();
      final restored = scriptManager.list.single;
      expect(await scriptManager.getScript(restored, refresh: true), '// 最新脚本');
      expect(await cachedContent(restored), '// 最新脚本');

      response = http.Response('error page', 503);
      expect(await scriptManager.getScript(restored, refresh: true), '// 最新脚本');
      expect(await cachedContent(restored), '// 最新脚本');
    });
    downloadClient.close();

    await withClient(offlineClient, () async {
      await scriptManager.reloadScript();
      expect(await scriptManager.getScript(scriptManager.list.single), '// 最新脚本');
    });
    offlineClient.close();
  });

  test('first automatic download persists config for a restart', () async {
    final item = remoteItem();
    final downloadClient = MockClient((_) async => http.Response.bytes(utf8.encode('// downloaded'), 200));
    scriptManager.list.add(item);

    expect(await withClient(downloadClient, () => scriptManager.getScript(item)), '// downloaded');
    expect(item.scriptPath, isNotNull);

    await scriptManager.reloadScript();
    expect(scriptManager.list, hasLength(1));
    expect(scriptManager.list.single.scriptPath, item.scriptPath);
    expect(await cachedContent(scriptManager.list.single), '// downloaded');
  });

  test('execution and editor share cache while manual refresh fetches latest', () async {
    var requests = 0;
    final downloadClient = MockClient((_) async {
      requests++;
      return http.Response('// version $requests', 200);
    });
    final item = remoteItem();
    await withClient(downloadClient, () async {
      await scriptManager.addScript(item, '// initial');
      await scriptManager.flushConfig();
      await scriptManager.reloadScript();
      final restored = scriptManager.list.single;

      expect(await scriptManager.getScript(restored), '// version 1');
      expect(await scriptManager.getScript(restored), '// version 1');
      expect(requests, 1);
      expect(await cachedContent(restored), '// version 1');

      expect(await scriptManager.getScript(restored, refresh: true), '// version 2');
      expect(requests, 2);
      expect(await cachedContent(restored), '// version 2');
    });
    downloadClient.close();
  });

  test('switching local and remote mode reuses the same script file', () async {
    final item = remoteItem();
    await scriptManager.addScript(item, '// remote');
    final scriptPath = item.scriptPath;

    item.remoteUrl = null;
    await scriptManager.updateScript(item, '// local');
    expect(item.scriptPath, scriptPath);
    expect(await cachedContent(item), '// local');

    item.remoteUrl = 'https://example.com/script.js';
    await scriptManager.updateScript(item, '// remote edited');
    expect(item.scriptPath, scriptPath);
    expect(await cachedContent(item), '// remote edited');
    final downloaded = await withClient(
      MockClient((_) async => http.Response('// fetched remote', 200)),
      () => scriptManager.getScript(item),
    );
    expect(downloaded, '// fetched remote');
    expect(await Directory('${home.path}${Platform.pathSeparator}scripts').list().length, 1);
  });
}

class _MockHttpOverrides extends HttpOverrides {
  final MockClient client;

  _MockHttpOverrides(this.client);

  @override
  HttpClient createHttpClient(SecurityContext? context) => _MockHttpClient(client);
}

class _MockHttpClient implements HttpClient {
  final MockClient client;

  _MockHttpClient(this.client);

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    final streamedResponse = await client.send(http.Request(method, url));
    return _MockHttpClientRequest(method, url, streamedResponse);
  }

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MockHttpClientRequest implements HttpClientRequest {
  @override
  final String method;
  @override
  final Uri uri;
  final _MockHttpClientResponse response;

  _MockHttpClientRequest(this.method, this.uri, http.StreamedResponse streamedResponse)
      : response = _MockHttpClientResponse(streamedResponse);

  @override
  Future<HttpClientResponse> close() => Future.value(response);

  @override
  Future<void> addStream(Stream<List<int>> stream) => stream.drain();

  @override
  Future<void> add(List<int> data) => Future.value();

  @override
  void write(Object? object) {}

  @override
  bool followRedirects = true;

  @override
  int maxRedirects = 5;

  @override
  bool persistentConnection = true;

  @override
  final HttpHeaders headers = _MockHttpHeaders({});

  @override
  int contentLength = -1;

  @override
  Future<bool> flush() => Future.value(true);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MockHttpClientResponse extends Stream<List<int>> implements HttpClientResponse {
  final http.StreamedResponse response;

  _MockHttpClientResponse(this.response);

  @override
  StreamSubscription<List<int>> listen(void Function(List<int> event)? onData,
          {Function? onError, void Function()? onDone, bool? cancelOnError}) =>
      response.stream.listen(onData, onError: onError, onDone: onDone, cancelOnError: cancelOnError);

  @override
  HttpClientResponseCompressionState get compressionState => HttpClientResponseCompressionState.notCompressed;

  @override
  int get contentLength => response.contentLength ?? -1;

  @override
  HttpHeaders get headers => _MockHttpHeaders(response.headers);

  @override
  bool get isRedirect => response.isRedirect;

  @override
  bool get persistentConnection => response.persistentConnection;

  @override
  String get reasonPhrase => response.reasonPhrase ?? '';

  @override
  List<RedirectInfo> get redirects => const [];

  @override
  int get statusCode => response.statusCode;

  @override
  X509Certificate? get certificate => null;

  @override
  HttpConnectionInfo? get connectionInfo => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MockHttpHeaders implements HttpHeaders {
  final Map<String, String> values;

  _MockHttpHeaders(this.values);

  @override
  List<String>? operator [](String name) => values[name]?.split(',');

  @override
  String? value(String name) => values[name];

  @override
  void forEach(void Function(String name, List<String> values) action) {
    values.forEach((name, value) => action(name, [value]));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
