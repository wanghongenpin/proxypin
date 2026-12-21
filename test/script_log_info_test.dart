import 'package:flutter_test/flutter_test.dart';
import 'package:proxypin/network/components/manager/script_manager.dart';

void main() {
  test('console.qr creates a QR log and preserves it in JSON', () async {
    LogInfo? received;
    final handler = LogHandler(channelId: 'console-qr-test', handle: (log) => received = log);
    ScriptManager.registerLogHandler(handler);
    addTearDown(() => ScriptManager.removeLogHandler('console-qr-test'));

    await ScriptManager.consoleLog(['qr', 'https://example.com']);

    expect(received, isNotNull);
    expect(received!.level, 'log');
    expect(received!.output, 'https://example.com');
    expect(received!.isQr, isTrue);

    final restored = LogInfo.fromJson(received!.toJson());
    expect(restored.level, 'log');
    expect(restored.output, 'https://example.com');
    expect(restored.isQr, isTrue);
  });

  test('ordinary console logs are not marked as QR', () async {
    LogInfo? received;
    final handler = LogHandler(channelId: 'console-log-test', handle: (log) => received = log);
    ScriptManager.registerLogHandler(handler);
    addTearDown(() => ScriptManager.removeLogHandler('console-log-test'));

    await ScriptManager.consoleLog(['log', 'qr:https://example.com']);

    expect(received, isNotNull);
    expect(received!.isQr, isFalse);
    expect(received!.output, 'qr:https://example.com');
  });
}
