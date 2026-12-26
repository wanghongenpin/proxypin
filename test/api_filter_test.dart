import 'package:flutter_test/flutter_test.dart';
import 'package:proxypin/network/bin/configuration.dart';
import 'package:proxypin/network/bin/listener.dart';
import 'package:proxypin/network/channel/channel.dart';
import 'package:proxypin/network/channel/channel_context.dart';
import 'package:proxypin/network/components/api_filter.dart';
import 'package:proxypin/network/http/http.dart';
import 'package:proxypin/network/http/websocket.dart';
import 'package:proxypin/network/util/url_pattern.dart';

void resetApiFilters() {
  ApiFilter.whitelist
    ..enabled = false
    ..list.clear();
  ApiFilter.blacklist
    ..enabled = false
    ..list.clear();
}

void main() {
  setUp(resetApiFilters);

  group('ApiFilter blacklist', () {
    test('matches bare path wildcards as substring rules', () {
      ApiFilter.blacklist
        ..enabled = true
        ..add('/v1/orders/*');

      expect(ApiFilter.filter('https://api.example.com/v1/orders/123'), isTrue);
      // 不带 ^ 锚定，路径规则也能命中 URL 中段
      expect(ApiFilter.filter('https://api.example.com/gateway/v1/orders/9'), isTrue);
      expect(ApiFilter.filter('https://api.example.com/v1/products/1'), isFalse);
    });

    test('matches full URL rules including scheme and host', () {
      ApiFilter.blacklist
        ..enabled = true
        ..add('https://api.example.com/v1/*');

      expect(ApiFilter.filter('https://api.example.com/v1/users?page=1'), isTrue);
      expect(ApiFilter.filter('http://api.example.com/v1/users'), isFalse);
      expect(ApiFilter.filter('https://other.example.com/v1/users'), isFalse);
    });

    test('expands * across segments and escapes the first ? literally', () {
      ApiFilter.blacklist
        ..enabled = true
        ..add('https://api.example.com/v1/*?token=*');

      expect(ApiFilter.blacklist.list.single.pattern, r'https://api.example.com/v1/.*\?token=.*');
      expect(ApiFilter.filter('https://api.example.com/v1/users?token=abc'), isTrue);
      // 缺少字面查询段的 URL 不匹配
      expect(ApiFilter.filter('https://api.example.com/v1/users'), isFalse);
    });

    test('any enabled blacklist rule can match', () {
      ApiFilter.blacklist
        ..enabled = true
        ..add('/internal/*')
        ..add('*/admin/*');

      expect(ApiFilter.filter('https://example.com/internal/health'), isTrue);
      expect(ApiFilter.filter('https://example.com/api/admin/users'), isTrue);
      expect(ApiFilter.filter('https://example.com/public/news'), isFalse);
    });

    test('disabled blacklist never filters', () {
      ApiFilter.blacklist
        ..enabled = false
        ..add('*');

      expect(ApiFilter.filter('https://anything.example/'), isFalse);
    });
  });

  group('ApiFilter whitelist', () {
    test('only whitelisted URLs are kept (filter returns false)', () {
      ApiFilter.whitelist
        ..enabled = true
        ..add('https://api.example.com/v1/*');

      expect(ApiFilter.filter('https://api.example.com/v1/orders'), isFalse);
      expect(ApiFilter.filter('https://cdn.example.com/app.js'), isTrue);
    });

    test('blacklist is ignored while whitelist is enabled', () {
      ApiFilter.whitelist
        ..enabled = true
        ..add('https://api.example.com/*');
      ApiFilter.blacklist
        ..enabled = true
        ..add('*');

      // 命中白名单：即使黑名单是全匹配也不过滤
      expect(ApiFilter.filter('https://api.example.com/v1/x'), isFalse);
      // 未命中白名单：一律过滤，与黑名单无关
      expect(ApiFilter.filter('https://other.example.com/'), isTrue);
    });

    test('enabled but empty whitelist filters every non-null URL', () {
      ApiFilter.whitelist.enabled = true;

      expect(ApiFilter.filter('https://anything.example/'), isTrue);
      expect(ApiFilter.filter('/relative/path'), isTrue);
    });

    test('null URL is never filtered even with an enabled empty whitelist', () {
      ApiFilter.whitelist.enabled = true;
      ApiFilter.blacklist.enabled = true;

      expect(ApiFilter.filter(null), isFalse);
    });
  });

  group('ApiRuleList', () {
    test('add deduplicates by compiled source and remove accepts the wildcard text', () {
      final list = ApiRuleList();

      list.add('/v1/*');
      list.add('/v1/*');
      expect(list.list, hasLength(1));

      list.add('/v2/*');
      expect(list.list, hasLength(2));

      list.remove('/v1/*');
      expect(list.list, hasLength(1));
      expect(list.list.single.pattern, UrlPattern.toRegExpString('/v2/*'));
    });

    test('toJson/load round trips enabled flag and regex sources', () {
      ApiFilter.blacklist
        ..enabled = true
        ..add('https://api.example.com/v1/*');

      final json = ApiFilter.blacklist.toJson();
      expect(json['enabled'], isTrue);
      expect(json['list'], [UrlPattern.toRegExpString('https://api.example.com/v1/*')]);

      final restored = ApiRuleList()..load(json);
      expect(restored.enabled, isTrue);
      expect(restored.list.single.hasMatch('https://api.example.com/v1/orders'), isTrue);
    });
  });

  group('Configuration api filter keys', () {
    test('fromJson loads apiWhitelist/apiBlacklist and toJson keeps them', () {
      final config = Configuration.fromJson({
        'apiWhitelist': {
          'enabled': true,
          'list': [UrlPattern.toRegExpString('https://api.example.com/v1/*')],
        },
        'apiBlacklist': {
          'enabled': true,
          'list': [UrlPattern.toRegExpString('/internal/*')],
        },
      });

      expect(config, isA<Configuration>());
      expect(ApiFilter.whitelist.enabled, isTrue);
      expect(ApiFilter.whitelist.list.single.hasMatch('https://api.example.com/v1/x'), isTrue);
      expect(ApiFilter.blacklist.enabled, isTrue);
      expect(ApiFilter.blacklist.list.single.hasMatch('https://x/internal/y'), isTrue);

      final json = config.toJson();
      expect(json['apiWhitelist']['enabled'], isTrue);
      expect(json['apiWhitelist']['list'], [UrlPattern.toRegExpString('https://api.example.com/v1/*')]);
      expect(json['apiBlacklist']['list'], [UrlPattern.toRegExpString('/internal/*')]);

      // 用 toJson 的产物再构造一次，确认键名与结构稳定
      Configuration.fromJson(json);
      expect(ApiFilter.whitelist.list.single.pattern, UrlPattern.toRegExpString('https://api.example.com/v1/*'));
    });

    test('missing api keys fall back to disabled empty lists', () {
      Configuration.fromJson({});

      expect(ApiFilter.whitelist.enabled, isFalse);
      expect(ApiFilter.blacklist.enabled, isFalse);
      expect(ApiFilter.whitelist.list, isEmpty);
      expect(ApiFilter.blacklist.list, isEmpty);
    });
  });

  group('CombinedEventListener API gate', () {
    test('onRequest suppresses filtered URLs from every listener', () {
      ApiFilter.blacklist
        ..enabled = true
        ..add('/blocked/*');
      final recorder = RecordingListener();
      final combined = CombinedEventListener([recorder]);

      combined.onRequest(FakeChannel(), FakeHttpRequest('https://example.com/blocked/1'));
      expect(recorder.requestCount, 0);

      combined.onRequest(FakeChannel(), FakeHttpRequest('https://example.com/open'));
      expect(recorder.requestCount, 1);
    });

    test('onResponse prefers response.request and falls back to currentRequest', () {
      ApiFilter.blacklist
        ..enabled = true
        ..add('/blocked/*');
      final recorder = RecordingListener();
      final combined = CombinedEventListener([recorder]);

      // response.request 缺失时，用 channelContext.currentRequest 的 URL 判定
      combined.onResponse(FakeChannelContext(FakeHttpRequest('https://example.com/blocked/1')), FakeHttpResponse());
      expect(recorder.responseCount, 0);

      // response.request 存在时优先使用它
      combined.onResponse(
        FakeChannelContext(null),
        FakeHttpResponse(request: FakeHttpRequest('https://example.com/open')),
      );
      expect(recorder.responseCount, 1);
    });

    test('onMessage suppresses filtered session frames and fails open on null URL', () {
      ApiFilter.blacklist
        ..enabled = true
        ..add('/ws/*');
      final recorder = RecordingListener();
      final combined = CombinedEventListener([recorder]);

      combined.onMessage(FakeChannel(), FakeHttpMessage('https://example.com/ws/1'), FakeWebSocketFrame());
      expect(recorder.messageCount, 0);

      combined.onMessage(FakeChannel(), FakeHttpMessage('https://example.com/api'), FakeWebSocketFrame());
      expect(recorder.messageCount, 1);

      // 无法解析 URL 的消息保持放行，避免误伤孤儿帧
      combined.onMessage(FakeChannel(), FakeHttpMessage(null), FakeWebSocketFrame());
      expect(recorder.messageCount, 2);
    });
  });
}

class RecordingListener extends EventListener {
  int requestCount = 0;
  int responseCount = 0;
  int messageCount = 0;

  @override
  void onRequest(Channel channel, HttpRequest request) => requestCount++;

  @override
  void onResponse(ChannelContext channelContext, HttpResponse response) => responseCount++;

  @override
  void onMessage(Channel channel, HttpMessage message, WebSocketFrame frame) => messageCount++;
}

class FakeChannel implements Channel {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeChannelContext implements ChannelContext {
  FakeChannelContext(this.currentRequest);

  @override
  HttpRequest? currentRequest;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeHttpRequest implements HttpRequest {
  FakeHttpRequest(this.url);

  final String url;

  @override
  String get requestUrl => url;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeHttpResponse implements HttpResponse {
  FakeHttpResponse({this.request});

  @override
  HttpRequest? request;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeHttpMessage implements HttpMessage {
  FakeHttpMessage(this.requestUrl);

  @override
  final String? requestUrl;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeWebSocketFrame implements WebSocketFrame {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
