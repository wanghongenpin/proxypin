import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:proxypin/network/http/http.dart';
import 'package:proxypin/network/http/websocket.dart';

HttpResponse _upgradeResponse(String? upgradeValue) {
  final response = HttpResponse(HttpStatus(101, 'Switching Protocols'));
  if (upgradeValue != null) response.headers.set('Upgrade', upgradeValue);
  return response;
}

/// Builds an unmasked server-to-client frame with explicit first byte and payload.
Uint8List _frame(int firstByte, List<int> payload) {
  assert(payload.length < 126);
  return Uint8List.fromList([firstByte, payload.length, ...payload]);
}

void main() {
  group('WebSocket upgrade detection (isWebSocket)', () {
    test('lowercase token', () => expect(_upgradeResponse('websocket').isWebSocket, isTrue));

    test('mixed-case token (Upgrade: WebSocket) is still a WebSocket', () {
      expect(_upgradeResponse('WebSocket').isWebSocket, isTrue);
      expect(_upgradeResponse('WEBSOCKET').isWebSocket, isTrue);
    });

    test('token inside a comma separated list', () {
      expect(_upgradeResponse('h2c, WebSocket').isWebSocket, isTrue);
    });

    test('header name lookup is case-insensitive', () {
      final response = HttpResponse(HttpStatus(101, 'Switching Protocols'));
      response.headers.set('upgrade', 'websocket');
      expect(response.isWebSocket, isTrue);
    });

    test('missing header or other protocols are not WebSocket', () {
      expect(_upgradeResponse(null).isWebSocket, isFalse);
      expect(_upgradeResponse('h2c').isWebSocket, isFalse);
      expect(_upgradeResponse('websockets-not').isWebSocket, isFalse);
    });
  });

  group('WebSocket frames', () {
    test('plain text frame is decoded', () {
      final decoder = WebSocketDecoder();
      final frame = decoder.decode(_frame(0x81, utf8.encode('{"rid":"1"}')));
      expect(frame, isNotNull);
      expect(frame!.isText, isTrue);
      expect(frame.payloadDataAsString, '{"rid":"1"}');
    });

    test('permessage-deflate text frame (RFC 7692 example "Hello") is inflated', () {
      // RSV1=1, FIN=1, opcode=text. Payload from RFC 7692 section 7.2.3.1 (trailing 00 00 ff ff removed).
      final decoder = WebSocketDecoder();
      final frame = decoder.decode(_frame(0xC1, [0xf2, 0x48, 0xcd, 0xc9, 0xc9, 0x07, 0x00]));
      expect(frame, isNotNull);
      expect(frame!.payloadDataAsString, 'Hello');
    });
  });
}
