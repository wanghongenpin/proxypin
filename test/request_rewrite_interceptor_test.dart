import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:proxypin/network/components/manager/request_rewrite_manager.dart';
import 'package:proxypin/network/components/manager/rewrite_rule.dart';
import 'package:proxypin/network/components/request_rewrite.dart';
import 'package:proxypin/network/http/http.dart';

void main() {
  test('responseRewrite applies response replacement rules', () async {
    final manager = await RequestRewriteManager.instance;
    final previousEnabled = manager.enabled;
    final previousRules = List<RequestRewriteRule>.from(manager.rules);
    final previousCache = Map<RequestRewriteRule, List<RewriteItem>>.from(manager.rewriteItemsCache);

    addTearDown(() {
      manager.enabled = previousEnabled;
      manager.rules
        ..clear()
        ..addAll(previousRules);
      manager.rewriteItemsCache
        ..clear()
        ..addAll(previousCache);
    });

    final rule = RequestRewriteRule(
      enabled: true,
      url: 'https://example.com/api',
      type: RuleType.responseReplace,
    );
    final item = RewriteItem(RewriteType.replaceResponseBody, true)..body = '{"ok":true}';

    manager.enabled = true;
    manager.rules
      ..clear()
      ..add(rule);
    manager.rewriteItemsCache
      ..clear()
      ..[rule] = [item];

    final request = HttpRequest(HttpMethod.get, 'https://example.com/api');
    final response = HttpResponse(HttpStatus.badGateway)
      ..request = request
      ..body = utf8.encode('upstream failed');

    final matched = await RequestRewriteInterceptor.instance.responseRewrite(request.requestUrl, response);

    expect(matched, isTrue);
    expect(response.getBodyString(), '{"ok":true}');
  });

  group('method scoped rewrite rules', () {
    late RequestRewriteManager manager;
    late RequestRewriteInterceptor interceptor;
    late bool previousEnabled;
    late List<RequestRewriteRule> previousRules;
    late Map<RequestRewriteRule, List<RewriteItem>> previousCache;

    setUp(() async {
      manager = await RequestRewriteManager.instance;
      interceptor = RequestRewriteInterceptor.instance;
      previousEnabled = manager.enabled;
      previousRules = List<RequestRewriteRule>.from(manager.rules);
      previousCache = Map<RequestRewriteRule, List<RewriteItem>>.from(manager.rewriteItemsCache);
      manager.enabled = true;
      manager.rules.clear();
      manager.rewriteItemsCache.clear();
    });

    tearDown(() {
      manager.enabled = previousEnabled;
      manager.rules
        ..clear()
        ..addAll(previousRules);
      manager.rewriteItemsCache
        ..clear()
        ..addAll(previousCache);
    });

    void installRule(RequestRewriteRule rule, List<RewriteItem> items) {
      manager.rules.add(rule);
      manager.rewriteItemsCache[rule] = items;
    }

    const url = 'https://example.com/api/users';

    test('#1038 redirect rule only applies to the configured method', () async {
      final rule = RequestRewriteRule(
        enabled: true,
        url: 'https://example.com/api/*',
        type: RuleType.redirect,
        method: HttpMethod.post,
      );
      installRule(rule, [RewriteItem(RewriteType.redirect, true)..redirectUrl = 'https://target.example.com/new']);

      expect(await interceptor.getRedirectRule(url, method: HttpMethod.post), 'https://target.example.com/new');
      expect(await interceptor.getRedirectRule(url, method: HttpMethod.options), isNull);
    });

    test('redirect rule without a method still matches every request method', () async {
      final rule = RequestRewriteRule(enabled: true, url: 'https://example.com/api/*', type: RuleType.redirect);
      installRule(rule, [RewriteItem(RewriteType.redirect, true)..redirectUrl = 'https://target.example.com/new']);

      expect(await interceptor.getRedirectRule(url, method: HttpMethod.post), 'https://target.example.com/new');
      expect(await interceptor.getRedirectRule(url, method: HttpMethod.options), 'https://target.example.com/new');
    });

    test('request replacement only applies to the configured method', () async {
      final rule = RequestRewriteRule(
        enabled: true,
        url: 'https://example.com/api/*',
        type: RuleType.requestReplace,
        method: HttpMethod.post,
      );
      installRule(rule, [RewriteItem(RewriteType.replaceRequestBody, true)..body = 'rewritten']);

      final optionsRequest = HttpRequest(HttpMethod.options, url)..body = 'original'.codeUnits;
      await interceptor.requestRewrite(optionsRequest.requestUrl, optionsRequest);
      expect(optionsRequest.getBodyString(), 'original');

      final postRequest = HttpRequest(HttpMethod.post, url)..body = 'original'.codeUnits;
      await interceptor.requestRewrite(postRequest.requestUrl, postRequest);
      expect(postRequest.getBodyString(), 'rewritten');
    });

    test('response replacement only applies to the configured method', () async {
      final rule = RequestRewriteRule(
        enabled: true,
        url: 'https://example.com/api/*',
        type: RuleType.responseReplace,
        method: HttpMethod.post,
      );
      installRule(rule, [RewriteItem(RewriteType.replaceResponseBody, true)..body = 'rewritten']);

      HttpResponse buildResponse(HttpMethod method) =>
          HttpResponse(HttpStatus.ok)..request = HttpRequest(method, url)..body = utf8.encode('original');

      final optionsResponse = buildResponse(HttpMethod.options);
      final optionsMatched =
          await interceptor.responseRewrite(optionsResponse.request!.requestUrl, optionsResponse,
              method: HttpMethod.options);
      expect(optionsMatched, isFalse);
      expect(optionsResponse.getBodyString(), 'original');

      final postResponse = buildResponse(HttpMethod.post);
      final postMatched =
          await interceptor.responseRewrite(postResponse.request!.requestUrl, postResponse, method: HttpMethod.post);
      expect(postMatched, isTrue);
      expect(postResponse.getBodyString(), 'rewritten');
    });
  });
}

