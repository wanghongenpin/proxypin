import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:proxypin/network/http/websocket.dart';
import 'package:proxypin/ui/content/web_socket.dart';

WebSocketFrame _frame({
  required int opcode,
  required bool isFromClient,
  required int timeMillis,
  List<int> payload = const [],
}) {
  final data = Uint8List.fromList(payload);
  final frame = WebSocketFrame(
    fin: true,
    opcode: opcode,
    mask: false,
    payloadLength: data.length,
    maskingKey: 0,
    payloadData: data,
    time: DateTime.fromMillisecondsSinceEpoch(timeMillis),
  )..isFromClient = isFromClient;
  return frame;
}

void main() {
  test('binary (protobuf) frame exports with .bin extension', () {
    final frame = _frame(opcode: 0x02, isFromClient: true, timeMillis: 1710000000000, payload: [0x08, 0x96, 0x01]);

    final name = webSocketExportFileName(frame);

    expect(name.endsWith('.bin'), isTrue);
    expect(name, 'websocket_C_1710000000000.bin');
  });

  test('text frame exports with .txt extension', () {
    final frame = _frame(opcode: 0x01, isFromClient: false, timeMillis: 1710000001000, payload: 'hi'.codeUnits);

    final name = webSocketExportFileName(frame);

    expect(name.endsWith('.txt'), isTrue);
    expect(name, 'websocket_S_1710000001000.txt');
  });

  test('direction is encoded as C for client and S for server', () {
    final client = _frame(opcode: 0x02, isFromClient: true, timeMillis: 1);
    final server = _frame(opcode: 0x02, isFromClient: false, timeMillis: 1);

    expect(webSocketExportFileName(client).contains('_C_'), isTrue);
    expect(webSocketExportFileName(server).contains('_S_'), isTrue);
  });

  test('frames with different timestamps produce distinct file names', () {
    final first = _frame(opcode: 0x02, isFromClient: true, timeMillis: 1710000000000);
    final second = _frame(opcode: 0x02, isFromClient: true, timeMillis: 1710000000500);

    expect(webSocketExportFileName(first) == webSocketExportFileName(second), isFalse);
  });
}
