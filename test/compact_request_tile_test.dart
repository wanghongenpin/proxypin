import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proxypin/network/http/http.dart';
import 'package:proxypin/network/http/http_headers.dart';
import 'package:proxypin/network/util/cache.dart';
import 'package:proxypin/ui/component/utils.dart';
import 'package:proxypin/ui/mobile/request/compact_request_tile.dart';

Widget _wrapTile(Widget child, {Brightness brightness = Brightness.light}) {
  return MaterialApp(
    theme: ThemeData(brightness: brightness, colorSchemeSeed: const Color(0xFF4A6CF7)),
    home: Scaffold(body: child),
  );
}

HttpRequest _buildRequest({
  HttpMethod method = HttpMethod.get,
  String url = 'https://api.example.com/v1/users?page=2',
  int? packageSize = 512,
  DateTime? requestTime,
}) {
  final req = HttpRequest(method, url);
  req.packageSize = packageSize;
  req.requestTime = requestTime ?? DateTime(2026, 1, 1, 14, 5, 9);
  return req;
}

HttpResponse _buildResponse(
  HttpRequest req, {
  int code = 200,
  String reason = 'OK',
  int? packageSize = 2048,
  String contentType = 'application/json',
  Duration latency = const Duration(milliseconds: 120),
}) {
  final res = HttpResponse(HttpStatus(code, reason));
  res.request = req;
  res.packageSize = packageSize;
  res.headers.set(HttpHeaders.CONTENT_TYPE, contentType);
  res.responseTime = req.requestTime.add(latency);
  req.response = res;
  return res;
}

void main() {
  testWidgets('renders compact row with split package sizes and neutral 2xx status', (tester) async {
    final cache = ExpiringCache<String, Image>(const Duration(minutes: 1));
    final req = _buildRequest();
    final res = _buildResponse(req);
    var tapped = false;

    await tester.pumpWidget(
      _wrapTile(
        CompactRequestTile(
          index: 7,
          request: req,
          response: res,
          displayDomain: true,
          selected: false,
          isSelectionMode: false,
          isChecked: false,
          isRead: false,
          highlightColor: null,
          imageCache: cache,
          onTap: () => tapped = true,
          onLongPressStart: (_) {},
        ),
      ),
    );

    expect(find.text('GET'), findsOneWidget);
    expect(find.text('200'), findsOneWidget);
    expect(find.text('JSON'), findsOneWidget);
    expect(find.byIcon(Icons.data_object), findsOneWidget);
    expect(find.text('#7'), findsOneWidget);
    expect(find.text('120ms'), findsOneWidget);

    final richTexts = tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => (t.textSpan?.toPlainText() ?? t.data ?? '').replaceAll('\u200B', ''));
    expect(richTexts.any((s) => s.contains('/v1/users') && s.contains('?page=2')), isTrue);
    expect(richTexts.any((s) => s.contains('512 B / 2.00 K') && s.contains('14:05:09')), isTrue);

    await tester.tap(find.byType(CompactRequestTile));
    expect(tapped, isTrue);
  });

  testWidgets('shows em-dash for pending response and highlights 5xx/4xx and slow latency', (tester) async {
    final cache = ExpiringCache<String, Image>(const Duration(minutes: 1));
    final pendingReq = _buildRequest(packageSize: null);

    await tester.pumpWidget(
      _wrapTile(
        CompactRequestTile(
          index: 1,
          request: pendingReq,
          response: null,
          displayDomain: true,
          selected: false,
          isSelectionMode: false,
          isChecked: false,
          isRead: false,
          highlightColor: null,
          imageCache: cache,
          onTap: () {},
          onLongPressStart: (_) {},
        ),
      ),
    );

    expect(find.text('—'), findsNWidgets(2));

    final errReq = _buildRequest(method: HttpMethod.post);
    final errRes = _buildResponse(
      errReq,
      code: 502,
      reason: 'Bad Gateway',
      latency: const Duration(milliseconds: 2500),
    );

    await tester.pumpWidget(
      _wrapTile(
        CompactRequestTile(
          index: 2,
          request: errReq,
          response: errRes,
          displayDomain: true,
          selected: false,
          isSelectionMode: false,
          isChecked: false,
          isRead: false,
          highlightColor: null,
          imageCache: cache,
          onTap: () {},
          onLongPressStart: (_) {},
        ),
        brightness: Brightness.dark,
      ),
    );
    await tester.pumpAndSettle();

    final statusWidget = tester.widget<Text>(find.text('502'));
    final durationWidget = tester.widget<Text>(find.text('2.50s'));
    expect(statusWidget.style?.color, DarkPalette.err);
    expect(durationWidget.style?.color, DarkPalette.err);
  });

  testWidgets('renders selection checkbox in selection mode and respects titleOverride', (tester) async {
    final cache = ExpiringCache<String, Image>(const Duration(minutes: 1));
    final req = _buildRequest();
    final res = _buildResponse(req, code: 404, reason: 'Not Found');

    await tester.pumpWidget(
      _wrapTile(
        CompactRequestTile(
          index: 3,
          request: req,
          response: res,
          displayDomain: true,
          includeDateInTime: true,
          titleOverride: 'My Favorite Call',
          selected: false,
          isSelectionMode: true,
          isChecked: true,
          isRead: false,
          highlightColor: null,
          imageCache: cache,
          onTap: () {},
          onLongPressStart: (_) {},
        ),
      ),
    );

    expect(find.byIcon(Icons.check_box_outlined), findsOneWidget);
    expect(find.text('My Favorite Call'), findsOneWidget);
    final statusWidget = tester.widget<Text>(find.text('404'));
    final ctx = tester.element(find.text('404'));
    expect(statusWidget.style?.color, warnBadgeText(Theme.of(ctx)));
  });

  testWidgets('formats request timestamp in 12h AM/PM when use12HourFormat is enabled', (tester) async {
    final cache = ExpiringCache<String, Image>(const Duration(minutes: 1));
    final req = _buildRequest(requestTime: DateTime(2026, 1, 1, 14, 5, 9));
    final res = _buildResponse(req);

    await tester.pumpWidget(
      _wrapTile(
        CompactRequestTile(
          index: 4,
          request: req,
          response: res,
          displayDomain: true,
          use12HourFormat: true,
          selected: false,
          isSelectionMode: false,
          isChecked: false,
          isRead: false,
          highlightColor: null,
          imageCache: cache,
          onTap: () {},
          onLongPressStart: (_) {},
        ),
      ),
    );

    final richTexts = tester.widgetList<Text>(find.byType(Text)).map((t) => t.textSpan?.toPlainText() ?? t.data ?? '');
    expect(richTexts.any((s) => s.contains('02:05:09 PM')), isTrue);
  });

  testWidgets('falls back to request content type while response is pending', (tester) async {
    final cache = ExpiringCache<String, Image>(const Duration(minutes: 1));
    final req = _buildRequest(method: HttpMethod.post);
    req.headers.set(HttpHeaders.CONTENT_TYPE, 'application/x-www-form-urlencoded');

    await tester.pumpWidget(
      _wrapTile(
        CompactRequestTile(
          index: 5,
          request: req,
          response: null,
          displayDomain: true,
          selected: false,
          isSelectionMode: false,
          isChecked: false,
          isRead: false,
          highlightColor: null,
          imageCache: cache,
          onTap: () {},
          onLongPressStart: (_) {},
        ),
      ),
    );

    expect(find.text('FORM'), findsOneWidget);
    expect(find.byIcon(Icons.list_alt), findsOneWidget);
  });

  testWidgets('method labels use semantic colors and MQTT stays neutral', (tester) async {
    final cache = ExpiringCache<String, Image>(const Duration(minutes: 1));

    Future<void> pumpMethod(HttpMethod method, String url, {String? protocol}) async {
      final req = HttpRequest(method, url, protocolVersion: protocol ?? 'HTTP/1.1');
      req.requestTime = DateTime(2026, 1, 1, 14, 5, 9);
      if (protocol == null) {
        _buildResponse(req);
      }
      await tester.pumpWidget(
        _wrapTile(
          CompactRequestTile(
            index: 1,
            request: req,
            response: req.response,
            displayDomain: true,
            selected: false,
            isSelectionMode: false,
            isChecked: false,
            isRead: false,
            highlightColor: null,
            imageCache: cache,
            onTap: () {},
            onLongPressStart: (_) {},
          ),
        ),
      );
    }

    await pumpMethod(HttpMethod.get, 'https://api.example.com/v1/users');
    var ctx = tester.element(find.text('GET'));
    expect(tester.widget<Text>(find.text('GET')).style?.color, okColor(Theme.of(ctx)));

    await pumpMethod(HttpMethod.post, 'https://api.example.com/v1/orders');
    ctx = tester.element(find.text('POST'));
    expect(tester.widget<Text>(find.text('POST')).style?.color, warnBadgeText(Theme.of(ctx)));

    await pumpMethod(HttpMethod.put, 'https://api.example.com/v1/settings');
    ctx = tester.element(find.text('PUT'));
    expect(tester.widget<Text>(find.text('PUT')).style?.color, Theme.of(ctx).colorScheme.primary);

    await pumpMethod(HttpMethod.delete, 'https://api.example.com/v1/items/88');
    ctx = tester.element(find.text('DEL'));
    expect(tester.widget<Text>(find.text('DEL')).style?.color, Theme.of(ctx).colorScheme.error);

    await pumpMethod(HttpMethod.mqtt, 'mqtt://broker.example.com/device', protocol: 'MQTT');
    ctx = tester.element(find.text('MQTT'));
    expect(tester.widget<Text>(find.text('MQTT')).style?.color, Theme.of(ctx).colorScheme.onSurfaceVariant);
  });
}
