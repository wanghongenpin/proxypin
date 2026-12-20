import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proxypin/network/http/http.dart';
import 'package:proxypin/ui/component/http_method_popup.dart';

void main() {
  testWidgets('OPTIONS is available and can be the selected value', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: MethodPopupMenu(value: HttpMethod.options, onChanged: _noop),
        ),
      ),
    );

    expect(tester.takeException(), isNull);

    await tester.tap(find.byType(DropdownButton<HttpMethod?>));
    await tester.pumpAndSettle();

    expect(find.text('OPTIONS'), findsWidgets);
  });
}

void _noop(HttpMethod? value) {}
