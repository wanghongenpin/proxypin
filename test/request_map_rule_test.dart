import 'package:flutter_test/flutter_test.dart';
import 'package:proxypin/network/components/manager/request_map_manager.dart';
import 'package:proxypin/network/http/http.dart';

void main() {
  group('RequestMapRule method matching', () {
    RequestMapRule buildRule({HttpMethod? method, bool enabled = true}) {
      return RequestMapRule(
        url: 'https://example.com/api/*',
        type: RequestMapType.local,
        method: method,
        enabled: enabled,
      );
    }

    test('null method matches any request method', () {
      final rule = buildRule();

      expect(rule.match('https://example.com/api/users', method: HttpMethod.get), isTrue);
      expect(rule.match('https://example.com/api/users', method: HttpMethod.options), isTrue);
    });

    test('configured method only matches that request method', () {
      final rule = buildRule(method: HttpMethod.options);

      expect(rule.match('https://example.com/api/users', method: HttpMethod.options), isTrue);
      expect(rule.match('https://example.com/api/users', method: HttpMethod.get), isFalse);
      expect(
        rule.match('https://example.com/api/users'),
        isTrue,
        reason: 'callers without a method keep legacy behavior',
      );
    });

    test('disabled rule never matches', () {
      final rule = buildRule(method: HttpMethod.options, enabled: false);

      expect(rule.match('https://example.com/api/users', method: HttpMethod.options), isFalse);
    });

    test('method survives JSON round-trip', () {
      final rule = buildRule(method: HttpMethod.options);
      final json = rule.toJson();

      expect(json['method'], 'OPTIONS');

      final restored = RequestMapRule.fromJson({...json, 'type': 'local'});
      expect(restored.method, HttpMethod.options);
    });

    test('legacy JSON without method still matches all methods', () {
      final rule = RequestMapRule.fromJson({'enabled': true, 'url': 'https://example.com/api/*', 'type': 'local'});

      expect(rule.method, isNull);
      expect(rule.match('https://example.com/api/users', method: HttpMethod.post), isTrue);
    });
  });
}
