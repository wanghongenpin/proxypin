import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proxypin/ui/component/script_log_output.dart';
import 'package:qr_flutter/qr_flutter.dart';

void main() {
  group('ScriptLogOutput', () {
    test('validates QR payloads without interpreting a string prefix', () {
      expect(ScriptLogOutput.validQrData('https://example.com'), 'https://example.com');
      expect(ScriptLogOutput.validQrData('  hello world  '), '  hello world  ');
      expect(ScriptLogOutput.validQrData(''), isNull);
    });

    test('falls back to text when data exceeds QR capacity', () {
      expect(ScriptLogOutput.validQrData('a' * 5000), isNull);
    });

    testWidgets('does not turn ordinary qr-prefixed logs into QR codes', (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(body: ScriptLogOutput('qr:https://example.com')),
      ));

      expect(find.byType(QrImageView), findsNothing);
      expect(find.text('qr:https://example.com'), findsOneWidget);
    });

    testWidgets('renders a marked QR entry and enlarges it on a narrow screen', (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(body: ScriptLogOutput('https://example.com', isQr: true)),
      ));

      expect(find.byType(QrImageView), findsOneWidget);

      await tester.tap(find.byType(QrImageView));
      await tester.pumpAndSettle();

      expect(find.byType(QrImageView), findsNWidgets(2));
    });

    testWidgets('falls back to text when a marked QR payload is too long', (tester) async {
      final output = 'a' * 5000;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: ScriptLogOutput(output, isQr: true, maxLines: 1)),
      ));

      expect(find.byType(QrImageView), findsNothing);
      expect(find.text(output), findsOneWidget);
    });

    testWidgets('renders ordinary output as selectable text', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: ScriptLogOutput('plain log'))));

      expect(find.byType(QrImageView), findsNothing);
      expect(find.byType(SelectableText), findsOneWidget);
      expect(find.text('plain log'), findsOneWidget);
    });

    testWidgets('supports truncated text in compact mode', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: ScriptLogOutput('plain log', maxLines: 3, overflow: TextOverflow.ellipsis)),
        ),
      );

      final text = tester.widget<Text>(find.text('plain log'));
      expect(text.maxLines, 3);
      expect(text.overflow, TextOverflow.ellipsis);
    });
  });
}
