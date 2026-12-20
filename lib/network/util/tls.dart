/*
 * Copyright 2023 Hongen Wang All rights reserved.
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *      https://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

import 'dart:typed_data';

class TLS {
  static ByteData _view(Uint8List data) =>
      data.buffer.asByteData(data.offsetInBytes, data.lengthInBytes);

  /// Returns true if [data] starts with a TLS Handshake ClientHello record,
  /// even when fragmented across multiple TCP segments (< 43 bytes).
  static bool looksLikeTLSHandshake(Uint8List data) {
    if (data.isEmpty) return false;
    if (data[0] != 0x16) return false;
    if (data.length >= 2 && data[1] != 0x03) return false;
    if (data.length >= 3 && data[2] > 0x03) return false;
    if (data.length >= 6 && data[5] != 0x01 /* client_hello */) return false;
    return true;
  }

  /// True once the complete first TLS record (header + payload) has arrived.
  static bool isCompleteClientHelloRecord(Uint8List data) {
    if (data.length < 5) return false;
    final recordLen = (data[3] << 8) | data[4];
    return data.length >= 5 + recordLen;
  }

  ///获取协议
  static List<String>? supportProtocols(Uint8List data) {
    try {
      if (data.length < 44) return null;
      final bd = _view(data);
      int sessionLength = data[43];
      int pos = 44 + sessionLength;
      if (data.length < pos + 2) return null;

      int cipherSuitesLength = bd.getUint16(pos);
      pos += 2 + cipherSuitesLength;
      if (data.length < pos + 1) return null;

      int compressionMethodsLength = data[pos];
      pos += 1 + compressionMethodsLength;
      if (data.length < pos + 2) return null;

      int extensionsLength = bd.getUint16(pos);
      pos += 2;
      if (data.length < pos + extensionsLength) return null;

      List<String> protocols = [];
      int end = pos + extensionsLength;
      while (pos + 4 <= end) {
        int extensionType = bd.getUint16(pos);
        int extensionLength = bd.getUint16(pos + 2);
        pos += 4;
        if (extensionType == 16 /* ALPN */) {
          if (pos + 2 > end) return protocols;
          int alpnExtensionLength = bd.getUint16(pos);
          pos += 2;
          if (pos + alpnExtensionLength > end) return protocols;
          int alpnEnd = pos + alpnExtensionLength;
          while (pos + 1 <= alpnEnd) {
            int protocolLength = data[pos];
            pos += 1;
            if (pos + protocolLength > alpnEnd) return protocols;
            protocols.add(String.fromCharCodes(data.sublist(pos, pos + protocolLength)));
            pos += protocolLength;
          }
        } else {
          pos += extensionLength;
        }
      }
      return protocols;
    } catch (_) {
      return null;
    }
  }

  ///判断是否TLS ClientHello
  static bool isTLSClientHello(Uint8List data) {
    if (data.length < 43) return false;
    if (data[0] != 0x16) return false;
    if (data[1] != 0x03 || data[2] > 0x03) return false;
    if (data[5] != 0x01) return false;
    if (data[9] != 0x03 || data[10] > 0x03) return false;
    return true;
  }

  ///解析SNI域名
  static String? getDomain(Uint8List data) {
    try {
      if (data.length < 44) return null;
      final bd = _view(data);
      int sessionLength = data[43];
      int pos = 44 + sessionLength;
      if (data.length < pos + 2) return null;

      int cipherSuitesLength = bd.getUint16(pos);
      pos += 2 + cipherSuitesLength;
      if (data.length < pos + 1) return null;

      int compressionMethodsLength = data[pos];
      pos += 1 + compressionMethodsLength;
      if (data.length < pos + 2) return null;

      int extensionsLength = bd.getUint16(pos);
      pos += 2;
      if (data.length < pos + extensionsLength) return null;

      int end = pos + extensionsLength;
      while (pos + 4 <= end) {
        int extensionType = bd.getUint16(pos);
        int extensionLength = bd.getUint16(pos + 2);
        pos += 4;
        if (extensionType == 0 /* server_name */) {
          if (pos + 5 > end) return null;
          int serverNameListLength = bd.getUint16(pos);
          pos += 2;
          if (pos + serverNameListLength > end) return null;
          int serverNameType = data[pos];
          int serverNameLength = bd.getUint16(pos + 1);
          pos += 3;
          if (serverNameType != 0) return null;
          if (pos + serverNameLength > end) return null;
          return String.fromCharCodes(data.sublist(pos, pos + serverNameLength));
        } else {
          pos += extensionLength;
        }
      }
    } catch (_) {
      return null;
    }
    return null;
  }
}
