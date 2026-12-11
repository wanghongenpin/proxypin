/*
 * Copyright 2026 Hongen Wang All rights reserved.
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

import 'crypto.dart';

/// TLS ClientHello 中用于客户端识别的字段。
///
/// 这里的指纹只能说明“客户端可能是什么”，不能读取客户端信任库，也不能证明它信任某条兼容链。
class TlsClientHello {
  final int version;
  final List<int> cipherSuites;
  final List<int> extensions;
  final List<int> supportedGroups;
  final List<int> ecPointFormats;

  TlsClientHello({
    required this.version,
    required this.cipherSuites,
    required this.extensions,
    required this.supportedGroups,
    required this.ecPointFormats,
  });

  /// 标准 JA3 文本：TLS 版本、密码套件、扩展、椭圆曲线和 EC 点格式，均使用十进制编号。
  late final String ja3 = [
    version,
    cipherSuites.join('-'),
    extensions.join('-'),
    supportedGroups.join('-'),
    ecPointFormats.join('-'),
  ].join(',');

  /// 小写 MD5 JA3 指纹，便于规则表和日志使用。
  late final String ja3Hash = CryptoUtils.getHash(
    Uint8List.fromList(ja3.codeUnits),
    algorithmName: 'MD5',
  ).toLowerCase();

  /// 解析完整的首个 TLS ClientHello；数据不完整或格式异常时返回 null，不阻断正常握手。
  static TlsClientHello? parse(Uint8List data) {
    try {
      if (data.length < 9 || data[0] != 0x16 || data[5] != 0x01) {
        return null;
      }

      var recordLength = (data[3] << 8) | data[4];
      var handshakeLength = (data[6] << 16) | (data[7] << 8) | data[8];
      var bodyStart = 9;
      var bodyEnd = bodyStart + handshakeLength;
      if (5 + recordLength > data.length || bodyEnd > 5 + recordLength) {
        return null;
      }

      var reader = _HelloReader(data, bodyStart, bodyEnd);
      var version = reader.readUint16();
      reader.skip(32); // random
      reader.readVector(1); // session_id

      var cipherReader = reader.readVector(2);
      if (cipherReader.remaining.isOdd) {
        return null;
      }
      var cipherSuites = <int>[];
      while (cipherReader.hasRemaining) {
        cipherSuites.add(cipherReader.readUint16());
      }

      reader.readVector(1); // compression_methods

      var extensionTypes = <int>[];
      var supportedGroups = <int>[];
      var ecPointFormats = <int>[];
      if (reader.hasRemaining) {
        var extensionReader = reader.readVector(2);
        if (reader.hasRemaining) {
          return null;
        }

        while (extensionReader.hasRemaining) {
          var extensionType = extensionReader.readUint16();
          var extensionLength = extensionReader.readUint16();
          var valueStart = extensionReader.position;
          extensionReader.skip(extensionLength);
          var value = _HelloReader(data, valueStart, extensionReader.position);

          if (!_isGrease(extensionType)) {
            extensionTypes.add(extensionType);
          }
          if (extensionType == 10 /* supported_groups */ ) {
            supportedGroups = _readUint16Vector(value, vectorLengthBytes: 2, filterGrease: true);
          } else if (extensionType == 11 /* ec_point_formats */ ) {
            ecPointFormats = _readUint8Vector(value);
          }
        }
      }

      return TlsClientHello(
        version: version,
        cipherSuites: cipherSuites.where((value) => !_isGrease(value)).toList(),
        extensions: extensionTypes,
        supportedGroups: supportedGroups,
        ecPointFormats: ecPointFormats,
      );
    } on FormatException {
      return null;
    } on RangeError {
      return null;
    }
  }

  static List<int> _readUint16Vector(_HelloReader input, {required int vectorLengthBytes, required bool filterGrease}) {
    var vector = input.readVector(vectorLengthBytes);
    if (input.hasRemaining || vector.remaining.isOdd) {
      throw const FormatException('Invalid supported groups extension');
    }

    var values = <int>[];
    while (vector.hasRemaining) {
      var value = vector.readUint16();
      if (!filterGrease || !_isGrease(value)) {
        values.add(value);
      }
    }
    return values;
  }

  static List<int> _readUint8Vector(_HelloReader input) {
    var vector = input.readVector(1);
    if (input.hasRemaining) {
      throw const FormatException('Invalid EC point formats extension');
    }

    var values = <int>[];
    while (vector.hasRemaining) {
      values.add(vector.readUint8());
    }
    return values;
  }

  /// GREASE 值会随客户端每次连接变化，不应进入稳定指纹。
  static bool _isGrease(int value) {
    var low = value & 0xff;
    return low == (value >> 8) && (low & 0x0f) == 0x0a;
  }
}

class _HelloReader {
  final Uint8List _data;
  int position;
  final int end;

  _HelloReader(this._data, this.position, this.end);

  int get remaining => end - position;

  bool get hasRemaining => position < end;

  int readUint8() {
    _ensure(1);
    return _data[position++];
  }

  int readUint16() {
    _ensure(2);
    var value = (_data[position] << 8) | _data[position + 1];
    position += 2;
    return value;
  }

  void skip(int length) {
    _ensure(length);
    position += length;
  }

  _HelloReader readVector(int lengthBytes) {
    var length = lengthBytes == 1 ? readUint8() : readUint16();
    var start = position;
    skip(length);
    return _HelloReader(_data, start, position);
  }

  void _ensure(int length) {
    if (length < 0 || position + length > end) {
      throw const FormatException('Truncated ClientHello');
    }
  }
}
