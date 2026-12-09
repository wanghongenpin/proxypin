import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proxypin/storage/histories.dart';

Map<String, dynamic> _sampleHarEntry({
  required String url,
  String method = 'GET',
  String? requestBody,
  String? responseBody,
  Map<String, String> requestHeaders = const {},
  Map<String, String> responseHeaders = const {},
}) {
  return {
    'startedDateTime': '2026-01-01T12:00:00.000Z',
    'time': 42,
    'request': {
      'method': method,
      'url': url,
      'httpVersion': 'HTTP/1.1',
      'headers': [
        for (final e in requestHeaders.entries) {'name': e.key, 'value': e.value},
      ],
      if (requestBody != null) 'postData': {'mimeType': 'application/json', 'text': requestBody},
    },
    'response': {
      'status': 200,
      'statusText': 'OK',
      'httpVersion': 'HTTP/1.1',
      'headers': [
        for (final e in responseHeaders.entries) {'name': e.key, 'value': e.value},
      ],
      'content': {'size': responseBody?.length ?? 0, 'mimeType': 'application/json', 'text': responseBody ?? ''},
    },
  };
}

Future<File> _writeRawHistoryTxt(Directory dir, String fileName, List<Map<String, dynamic>> entries) async {
  final file = File('${dir.path}${Platform.pathSeparator}$fileName');
  final sink = file.openWrite();
  for (final entry in entries) {
    sink.write(jsonEncode(entry));
    sink.write(',\n');
  }
  await sink.flush();
  await sink.close();
  return file;
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('proxypin_history_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('History streaming search', () {
    test('detects URL, Body, Header, and Name matches accurately', () async {
      final f1 = await _writeRawHistoryTxt(tempDir, '1001.txt', [
        _sampleHarEntry(url: 'https://api.example.com/v1/orders', responseBody: '{"status":"ok"}'),
        _sampleHarEntry(url: 'https://api.example.com/v1/orders/42', responseBody: '{"total":99}'),
      ]);
      final f2 = await _writeRawHistoryTxt(tempDir, '1002.txt', [
        _sampleHarEntry(url: 'https://cdn.example.com/payload', requestBody: '{"secret_token":"alpha-99"}'),
      ]);
      final f3 = await _writeRawHistoryTxt(tempDir, '1003.txt', [
        _sampleHarEntry(url: 'https://auth.example.com/check', requestHeaders: {'X-Trace-Marker': 'trace-xyz-77'}),
      ]);
      final f4 = await _writeRawHistoryTxt(tempDir, '1004.txt', [
        _sampleHarEntry(url: 'https://other.example.com/ping'),
      ]);

      final specs = <HistorySearchSpec>[
        (stableId: 1001, name: 'Checkout Session', filePath: f1.path),
        (stableId: 1002, name: 'Token Session', filePath: f2.path),
        (stableId: 1003, name: 'Auth Session', filePath: f3.path),
        (stableId: 1004, name: 'SpecialOrdersLabel', filePath: f4.path),
      ];

      // URL match + Name match across two histories
      final urlMatches = await searchHistorySpecs(specs, 'orders');
      expect(urlMatches.length, 2);
      final m1 = urlMatches.firstWhere((m) => m.stableId == 1001);
      expect(m1.matchCount, 2);
      expect(m1.matchLocation, HistoryMatchLocation.url);
      expect(m1.sampleUrl, 'https://api.example.com/v1/orders');

      final m4 = urlMatches.firstWhere((m) => m.stableId == 1004);
      expect(m4.nameMatched, isTrue);
      expect(m4.matchCount, 0);
      expect(m4.matchLocation, HistoryMatchLocation.name);

      // Body match
      final bodyMatches = await searchHistorySpecs(specs, 'ALPHA-99');
      expect(bodyMatches.length, 1);
      expect(bodyMatches.first.stableId, 1002);
      expect(bodyMatches.first.matchCount, 1);
      expect(bodyMatches.first.matchLocation, HistoryMatchLocation.body);

      // Header match
      final headerMatches = await searchHistorySpecs(specs, 'trace-xyz-77');
      expect(headerMatches.length, 1);
      expect(headerMatches.first.stableId, 1003);
      expect(headerMatches.first.matchCount, 1);
      expect(headerMatches.first.matchLocation, HistoryMatchLocation.header);
    });

    test('prefix narrowing produces identical results to full scan', () async {
      final f1 = await _writeRawHistoryTxt(tempDir, '2001.txt', [
        _sampleHarEntry(url: 'https://api.example.com/payment/init'),
        _sampleHarEntry(url: 'https://api.example.com/payment/confirm'),
      ]);
      final f2 = await _writeRawHistoryTxt(tempDir, '2002.txt', [
        _sampleHarEntry(url: 'https://api.example.com/payment/refund'),
      ]);
      final f3 = await _writeRawHistoryTxt(tempDir, '2003.txt', [
        _sampleHarEntry(url: 'https://api.example.com/profile'),
      ]);

      final specs = <HistorySearchSpec>[
        (stableId: 2001, name: 'Pay 1', filePath: f1.path),
        (stableId: 2002, name: 'Pay 2', filePath: f2.path),
        (stableId: 2003, name: 'Profile', filePath: f3.path),
      ];

      final broad = await searchHistorySpecs(specs, 'payment');
      expect(broad.map((e) => e.stableId), unorderedEquals([2001, 2002]));

      final narrowedIds = broad.map((e) => e.stableId).toSet();
      final narrowedCandidates = specs.where((s) => narrowedIds.contains(s.stableId)).toList();

      final narrowed = await searchHistorySpecs(narrowedCandidates, 'payment/confirm');
      final fullScan = await searchHistorySpecs(specs, 'payment/confirm');
      expect(narrowed.length, 1);
      expect(narrowed.first.stableId, fullScan.first.stableId);
      expect(narrowed.first.matchCount, fullScan.first.matchCount);
    });
  });

  group('HAR & ZIP streaming export/import round-trip', () {
    test('single HAR export and import preserves entries and title', () async {
      final src = await _writeRawHistoryTxt(tempDir, '3001.txt', [
        _sampleHarEntry(url: 'https://example.com/a', responseBody: '{"a":1}'),
        _sampleHarEntry(url: 'https://example.com/b', responseBody: '{"b":2}'),
      ]);
      final outHar = File('${tempDir.path}${Platform.pathSeparator}single.har');
      await exportRawHistoryHarToFile(src.path, outHar.path, 'My Session', '1.4.1');

      final parsed = jsonDecode(await outHar.readAsString()) as Map<String, dynamic>;
      expect(parsed['log']['version'], '1.2');
      expect((parsed['log']['entries'] as List).length, 2);

      final importDir = Directory('${tempDir.path}${Platform.pathSeparator}import_har');
      final meta = await extractHarFileToDir(outHar.path, importDir.path);
      expect(meta.name, '[ProxyPin]My Session');
      expect(meta.count, 2);
      expect(await File(meta.filePath).exists(), isTrue);

      final lines = (await File(meta.filePath).readAsLines()).where((l) => l.trim().isNotEmpty).toList();
      expect(lines.length, 2);
      expect(lines.first, contains('https://example.com/a'));
      expect(lines.last, contains('https://example.com/b'));
    });

    test('ZIP batch export and import round-trip preserves names, timestamps, counts, and payloads', () async {
      final src1 = await _writeRawHistoryTxt(tempDir, '4001.txt', [
        _sampleHarEntry(url: 'https://shop.example.com/cart', responseBody: '{"items":3}'),
      ]);
      final src2 = await _writeRawHistoryTxt(tempDir, '4002.txt', [
        _sampleHarEntry(url: 'https://shop.example.com/checkout', requestBody: '{"card":"****"}'),
        _sampleHarEntry(url: 'https://shop.example.com/receipt', responseBody: '{"paid":true}'),
      ]);

      final zipPath = '${tempDir.path}${Platform.pathSeparator}batch.zip';
      await exportRawHistoriesZipToFile(
        [
          (filePath: src1.path, name: 'Cart Flow / v1', createTime: 1700000001000),
          (filePath: src2.path, name: 'Checkout: Live', createTime: 1700000002000),
        ],
        '1.4.1',
        zipPath,
      );

      expect(await File(zipPath).exists(), isTrue);

      final importDir = Directory('${tempDir.path}${Platform.pathSeparator}import_zip');
      final imported = await extractZipHistoriesToDir(zipPath, importDir.path);
      expect(imported.length, 2);

      expect(imported[0].name, 'Cart Flow / v1');
      expect(imported[0].count, 1);
      expect(imported[0].createTime, 1700000001000);
      expect(await File(imported[0].filePath).readAsString(), contains('https://shop.example.com/cart'));

      expect(imported[1].name, 'Checkout: Live');
      expect(imported[1].count, 2);
      expect(imported[1].createTime, 1700000002000);
      final secondContent = await File(imported[1].filePath).readAsString();
      expect(secondContent, contains('https://shop.example.com/checkout'));
      expect(secondContent, contains('https://shop.example.com/receipt'));
    });

    test('preserves commas and newlines landing on exact 64KB openRead chunk boundaries', () async {
      // Build entry 1 so that an inner JSON comma between two headers sits at exact byte index 65535 (64KB - 1),
      // and the trailing entry comma sits at exact byte index 131071 (128KB - 1).
      const prefixBeforeFirstHeaderValue =
          '{"startedDateTime":"2026-01-01T12:00:00.000Z","time":10,"request":{"method":"GET","url":"https://boundary.example.com/1","httpVersion":"HTTP/1.1","headers":[{"name":"X-Pad","value":"';
      const middleBetweenHeaderAndBody =
          '"},{"name":"X-Cache","value":"Hit"}]},"response":{"status":200,"statusText":"OK","httpVersion":"HTTP/1.1","headers":[],"content":{"size":0,"mimeType":"text/plain","text":"';
      const suffixEntry1 = '"}}}';

      // Byte index of the comma right after `{"name":"X-Pad","value":"..."}` is:
      // prefixBeforeFirstHeaderValue.length + pad1Len + 2 (for `"}`). We want that index == 65535.
      final pad1Len = 65535 - prefixBeforeFirstHeaderValue.length - 2;
      expect(pad1Len, greaterThan(0));
      final headerCommaPrefixLen = prefixBeforeFirstHeaderValue.length + pad1Len + 2;
      expect(headerCommaPrefixLen, 65535);

      // Next, we want the entry-separator comma `,` at the end of entry 1 to sit at exact byte index 131071 (2 * 65536 - 1).
      final currentLenBeforeBodyPad =
          prefixBeforeFirstHeaderValue.length + pad1Len + middleBetweenHeaderAndBody.length + suffixEntry1.length;
      final pad2Len = 131071 - currentLenBeforeBodyPad;
      expect(pad2Len, greaterThan(0));

      final entry1Raw =
          '$prefixBeforeFirstHeaderValue${'A' * pad1Len}$middleBetweenHeaderAndBody${'B' * pad2Len}$suffixEntry1,\n';
      final entry2Raw = '${jsonEncode(_sampleHarEntry(url: 'https://boundary.example.com/2', responseBody: 'ok'))},\n';

      final src = File('${tempDir.path}${Platform.pathSeparator}chunk_boundary.txt');
      await src.writeAsString('$entry1Raw$entry2Raw', flush: true);

      final rawBytes = await src.readAsBytes();
      expect(rawBytes[65535], 0x2C); // Inner header comma at end of 1st 64KB chunk
      expect(rawBytes[131071], 0x2C); // Entry-separator comma at end of 2nd 64KB chunk
      expect(rawBytes[131072], 0x0A); // Newline at start of 3rd 64KB chunk

      // 1) Single HAR streaming export + import
      final outHar = File('${tempDir.path}${Platform.pathSeparator}boundary.har');
      await exportRawHistoryHarToFile(src.path, outHar.path, 'Boundary Session', '1.4.1');
      final decodedHar = jsonDecode(await outHar.readAsString()) as Map<String, dynamic>;
      final harEntries = decodedHar['log']['entries'] as List;
      expect(harEntries.length, 2);
      expect((harEntries.first['request']['headers'] as List).length, 2);
      expect(harEntries.first['request']['headers'][1]['name'], 'X-Cache');

      // 2) Batch ZIP streaming export + import
      final zipPath = '${tempDir.path}${Platform.pathSeparator}boundary.zip';
      await exportRawHistoriesZipToFile(
        [(filePath: src.path, name: 'Boundary Session', createTime: 1700000099000)],
        '1.4.1',
        zipPath,
      );
      final importDir = Directory('${tempDir.path}${Platform.pathSeparator}boundary_import');
      final imported = await extractZipHistoriesToDir(zipPath, importDir.path);
      expect(imported.length, 1);
      expect(imported.first.count, 2);
      expect(imported.first.name, 'Boundary Session');
    });

    test('skips crash-truncated lines, BOM, and multi-byte UTF-8 across 64KB boundaries cleanly', () async {
      final valid1 = jsonEncode(
        _sampleHarEntry(
          url: 'https://utf8.example.com/1',
          responseBody: '${'أ' * 22000}🔥مرحبا_你好_1', // > 64KB UTF-8 bytes with Arabic, Chinese, emoji
        ),
      );
      const truncatedMidWriteLine = '{"startedDateTime":"2026-01-01T12:00:00Z","request":{"url":"https://cut.off';
      final valid2 = jsonEncode(
        _sampleHarEntry(url: 'https://utf8.example.com/2', responseBody: 'escaped \\"quote\\" and \\\\slash\\\\'),
      );

      final src = File('${tempDir.path}${Platform.pathSeparator}bom_truncated.txt');
      await src.writeAsString('\uFEFF$valid1,\n\n$truncatedMidWriteLine\n$valid2,\n', flush: true);

      final zipPath = '${tempDir.path}${Platform.pathSeparator}resilient.zip';
      await exportRawHistoriesZipToFile(
        [(filePath: src.path, name: 'Resilient UTF8', createTime: 1700000123000)],
        '1.4.1',
        zipPath,
      );

      final importDir = Directory('${tempDir.path}${Platform.pathSeparator}resilient_import');
      final imported = await extractZipHistoriesToDir(zipPath, importDir.path);
      expect(imported.length, 1);
      expect(imported.first.count, 2);
      final savedTxt = await File(imported.first.filePath).readAsString();
      expect(savedTxt, contains('🔥مرحبا_你好_1'));
      expect(savedTxt, contains('https://utf8.example.com/2'));
      expect(savedTxt, isNot(contains('https://cut.off')));
    });

    test('streams pretty-printed external HAR with entries before pages and ignores macOS __MACOSX entries', () async {
      final prettyHar = const JsonEncoder.withIndent('  ').convert({
        'log': {
          'version': '1.2',
          'creator': {
            'name': 'ExternalTool',
            'entries': ['decoy_not_har_entries'],
          },
          'comment': 'entries decoy string with "quotes" and {braces}',
          'entries': [
            _sampleHarEntry(
              url: 'https://external.example.com/pretty?x=1',
              responseBody: '{"nested":[1,2,{"k":"v\\"escaped\\""}]}',
            ),
            _sampleHarEntry(url: 'https://external.example.com/pretty?x=2', responseBody: 'done'),
          ],
          'pages': [
            {'title': 'Pretty External Title', 'id': 'page_1'},
          ],
        },
      });

      final archive = Archive()
        ..addFile(ArchiveFile.bytes('__MACOSX/._01_external.har', [0x00, 0x05, 0x16, 0x07, 0xFF, 0xFE]))
        ..addFile(ArchiveFile.bytes('sub/._01_external.har', [0x00, 0x05, 0x16, 0x07]))
        ..addFile(ArchiveFile.string('sub/01_external.har', prettyHar));

      final zipPath = '${tempDir.path}${Platform.pathSeparator}macos_external.zip';
      await File(zipPath).writeAsBytes(ZipEncoder().encode(archive));

      final importDir = Directory('${tempDir.path}${Platform.pathSeparator}macos_external_out');
      final imported = await extractZipHistoriesToDir(zipPath, importDir.path);
      expect(imported.length, 1);
      expect(imported.first.name, 'Pretty External Title');
      expect(imported.first.count, 2);
    });
  });

  group('Malformed, unsafe, and oversized archives', () {
    test('rejects corrupted ZIP archive cleanly', () async {
      final corrupt = File('${tempDir.path}${Platform.pathSeparator}corrupt.zip');
      await corrupt.writeAsBytes([0x50, 0x4B, 0x03, 0x04, 0xFF, 0x00, 0x12, 0x34]);

      final importDir = Directory('${tempDir.path}${Platform.pathSeparator}corrupt_out');
      await expectLater(
        () => extractZipHistoriesToDir(corrupt.path, importDir.path),
        throwsA(isA<HistoryArchiveException>().having((e) => e.code, 'code', HistoryArchiveErrorCode.invalidArchive)),
      );
    });

    test('rejects invalid HAR inside ZIP and cleans up any partial files', () async {
      final zipPath = '${tempDir.path}${Platform.pathSeparator}bad_har.zip';
      final archive = Archive()
        ..addFile(ArchiveFile.string('01_ok.har', '{"log":{"version":"1.2","entries":[]}}'))
        ..addFile(ArchiveFile.string('02_broken.har', '{not valid json'));
      await File(zipPath).writeAsBytes(ZipEncoder().encode(archive));

      final importDir = Directory('${tempDir.path}${Platform.pathSeparator}bad_har_out');
      await expectLater(
        () => extractZipHistoriesToDir(zipPath, importDir.path),
        throwsA(isA<HistoryArchiveException>().having((e) => e.code, 'code', HistoryArchiveErrorCode.invalidHar)),
      );

      // Verify rollback removed 01_ok.txt
      final leftovers = await importDir.list().toList();
      expect(leftovers, isEmpty);
    });

    test('rejects path traversal entries in ZIP', () async {
      final zipPath = '${tempDir.path}${Platform.pathSeparator}traversal.zip';
      final archive = Archive()..addFile(ArchiveFile.string('../evil.har', '{"log":{"version":"1.2","entries":[]}}'));
      await File(zipPath).writeAsBytes(ZipEncoder().encode(archive));

      final importDir = Directory('${tempDir.path}${Platform.pathSeparator}traversal_out');
      await expectLater(
        () => extractZipHistoriesToDir(zipPath, importDir.path),
        throwsA(isA<HistoryArchiveException>().having((e) => e.code, 'code', HistoryArchiveErrorCode.invalidArchive)),
      );
    });

    test('enforces maxImportEntries and maxArchiveBytes limits', () async {
      final zipPath = '${tempDir.path}${Platform.pathSeparator}many.zip';
      final archive = Archive();
      for (int i = 0; i < 6; i++) {
        archive.addFile(ArchiveFile.string('0$i.har', '{"log":{"version":"1.2","entries":[]}}'));
      }
      await File(zipPath).writeAsBytes(ZipEncoder().encode(archive));

      final importDir = Directory('${tempDir.path}${Platform.pathSeparator}limit_out');
      await expectLater(
        () => extractZipHistoriesToDir(zipPath, importDir.path, maxEntries: 3),
        throwsA(isA<HistoryArchiveException>().having((e) => e.code, 'code', HistoryArchiveErrorCode.tooManyEntries)),
      );

      // Uncompressed size limit
      final bigBody = 'x' * 50000;
      final zipBigPath = '${tempDir.path}${Platform.pathSeparator}big.zip';
      final bigArchive = Archive()
        ..addFile(ArchiveFile.string('01.har', '{"log":{"version":"1.2","entries":[{"body":"$bigBody"}]}}'));
      await File(zipBigPath).writeAsBytes(ZipEncoder().encode(bigArchive));

      await expectLater(
        () => extractZipHistoriesToDir(zipBigPath, importDir.path, maxArchiveBytes: 4096),
        throwsA(isA<HistoryArchiveException>().having((e) => e.code, 'code', HistoryArchiveErrorCode.archiveTooLarge)),
      );

      // Single-HAR limit even when total archive budget is larger
      await expectLater(
        () =>
            extractZipHistoriesToDir(zipBigPath, importDir.path, maxArchiveBytes: 1024 * 1024, maxSingleHarBytes: 4096),
        throwsA(isA<HistoryArchiveException>().having((e) => e.code, 'code', HistoryArchiveErrorCode.archiveTooLarge)),
      );
    });

    test('enforces maxExportBatchBytes limit on export', () async {
      final src = await _writeRawHistoryTxt(tempDir, '5001.txt', [
        _sampleHarEntry(url: 'https://example.com/big', responseBody: 'A' * 10000),
      ]);
      final outHar = '${tempDir.path}${Platform.pathSeparator}too_big.har';

      await expectLater(
        () => exportRawHistoryHarToFile(src.path, outHar, 'Big', '1.4.1', maxBytes: 1024),
        throwsA(isA<HistoryArchiveException>().having((e) => e.code, 'code', HistoryArchiveErrorCode.exportTooLarge)),
      );
    });
  });

  group('Large multi-MB dataset streaming', () {
    test('searches, exports, and imports multi-MB histories accurately', () async {
      final specs = <({String filePath, String name, int createTime})>[];
      final searchSpecs = <HistorySearchSpec>[];
      final largePayload = 'Z' * (80 * 1024); // > 64KB chunk boundary for _containsIgnoreCase

      for (int h = 0; h < 4; h++) {
        final entries = <Map<String, dynamic>>[];
        for (int i = 0; i < 15; i++) {
          final marker = (h == 2 && i == 10) ? 'NEEDLE_IN_LARGE_BODY_999' : '';
          entries.add(
            _sampleHarEntry(url: 'https://large.example.com/session_$h/req_$i', responseBody: '$largePayload$marker'),
          );
        }
        final f = await _writeRawHistoryTxt(tempDir, '600$h.txt', entries);
        specs.add((filePath: f.path, name: 'Large Session $h', createTime: 1700001000000 + h));
        searchSpecs.add((stableId: 6000 + h, name: 'Large Session $h', filePath: f.path));
      }

      // Search needle placed past 64KB chunk boundary
      final matches = await searchHistorySpecs(searchSpecs, 'needle_in_large_body_999');
      expect(matches.length, 1);
      expect(matches.first.stableId, 6002);
      expect(matches.first.matchCount, 1);
      expect(matches.first.matchLocation, HistoryMatchLocation.body);

      // Very large pasted query (>= 20KB) terminates cleanly without chunk-overlap loop
      final hugeMiss = await searchHistorySpecs(searchSpecs, 'Q' * 20000);
      expect(hugeMiss, isEmpty);

      // Streaming ZIP export + streaming ZIP import with live progress reporting
      final zipPath = '${tempDir.path}${Platform.pathSeparator}large_batch.zip';
      final exportEvents = <List<int>>[];
      final exportPort = ReceivePort();
      final exportSub = exportPort.listen((msg) {
        if (msg is List && msg.length == 2) {
          exportEvents.add([msg[0] as int, msg[1] as int]);
        }
      });
      await exportRawHistoriesZipToFile(specs, '1.4.1', zipPath, progressPort: exportPort.sendPort);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await exportSub.cancel();
      exportPort.close();
      expect(exportEvents.last, [4, 4]);
      expect(await File(zipPath).length(), greaterThan(0));

      final importDir = Directory('${tempDir.path}${Platform.pathSeparator}large_import');
      final importEvents = <List<int>>[];
      final importPort = ReceivePort();
      final importSub = importPort.listen((msg) {
        if (msg is List && msg.length == 2) {
          importEvents.add([msg[0] as int, msg[1] as int]);
        }
      });
      final imported = await extractZipHistoriesToDir(zipPath, importDir.path, progressPort: importPort.sendPort);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await importSub.cancel();
      importPort.close();
      expect(importEvents.first, [0, 4]);
      expect(importEvents.last, [4, 4]);
      expect(imported.length, 4);
      for (int h = 0; h < 4; h++) {
        expect(imported[h].name, 'Large Session $h');
        expect(imported[h].count, 15);
      }
    });
  });
}
