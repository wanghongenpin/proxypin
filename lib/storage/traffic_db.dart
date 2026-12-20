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

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:proxypin/network/channel/host_port.dart';
import 'package:proxypin/network/http/http.dart';
import 'package:proxypin/network/http/http_headers.dart';
import 'package:proxypin/network/http/websocket.dart';
import 'package:proxypin/network/util/logger.dart';
import 'package:proxypin/network/util/process_info.dart';
import 'package:sqflite/sqflite.dart';

/// Pinned Compose entry shown in the left side drawer.
class ComposeEntry {
  final String requestId;
  final String label;
  final String method;
  final String url;
  final String host;
  final int pinnedAt;
  final HttpRequest request;

  ComposeEntry({
    required this.requestId,
    required this.label,
    required this.method,
    required this.url,
    required this.host,
    required this.pinnedAt,
    required this.request,
  });
}

/// Summary result of a global find-and-replace operation.
class ReplaceSummary {
  final int matchedRequests;
  final int totalReplacements;
  final int updatedDbRows;

  const ReplaceSummary({
    required this.matchedRequests,
    required this.totalReplacements,
    this.updatedDbRows = 0,
  });
}

/// Persistent SQLite storage for ALL captured traffic and pinned Compose requests.
///
/// Traffic stored here is NEVER automatically purged or expired. Rows are deleted
/// only when the user explicitly removes an item, deletes selected items, or clears all.
class TrafficDb {
  TrafficDb._();

  static final TrafficDb instance = TrafficDb._();

  static const String _dbFileName = 'proxypin_traffic.db';
  static const int _dbVersion = 1;
  static const String _trafficTable = 'traffic_requests';
  static const String _composeTable = 'compose_requests';

  /// Max body size stored verbatim in SQLite BLOB columns (16 MB per message).
  /// Larger payloads keep metadata and headers intact so OOM never occurs.
  static const int maxStoredBodyBytes = 16 * 1024 * 1024;

  Database? _db;
  Future<Database>? _initFuture;
  Future<void> _writeChain = Future.value();

  /// Live list of pinned Compose requests for the left drawer.
  final ValueNotifier<List<ComposeEntry>> pinnedNotifier = ValueNotifier<List<ComposeEntry>>([]);

  Future<Database> get database {
    if (_db != null) return Future.value(_db!);
    return _initFuture ??= _open();
  }

  Future<void> init() async {
    await database;
    await _reloadPinnedCompose();
  }

  Future<Database> _open() async {
    final supportDir = await getApplicationSupportDirectory();
    if (!await supportDir.exists()) {
      await supportDir.create(recursive: true);
    }
    final dbPath = p.join(supportDir.path, _dbFileName);
    logger.i('Opening TrafficDb at $dbPath');
    final db = await openDatabase(
      dbPath,
      version: _dbVersion,
      onCreate: (Database db, int version) async {
        await db.execute('''
          CREATE TABLE $_trafficTable (
            request_id TEXT PRIMARY KEY,
            session_date TEXT NOT NULL,
            method TEXT NOT NULL,
            url TEXT NOT NULL,
            host TEXT NOT NULL,
            path TEXT NOT NULL,
            status_code INTEGER,
            protocol_version TEXT,
            content_type TEXT,
            request_time INTEGER NOT NULL,
            response_time INTEGER,
            duration_ms INTEGER,
            request_size INTEGER,
            response_size INTEGER,
            app_package TEXT,
            request_json TEXT NOT NULL,
            request_body BLOB,
            response_json TEXT,
            response_body BLOB,
            is_websocket INTEGER NOT NULL DEFAULT 0,
            created_at INTEGER NOT NULL
          )
        ''');
        await db.execute('CREATE INDEX idx_traffic_time ON $_trafficTable (request_time ASC)');
        await db.execute('CREATE INDEX idx_traffic_host ON $_trafficTable (host)');
        await db.execute('CREATE INDEX idx_traffic_method ON $_trafficTable (method)');
        await db.execute('CREATE INDEX idx_traffic_status ON $_trafficTable (status_code)');
        await db.execute('CREATE INDEX idx_traffic_date ON $_trafficTable (session_date)');

        await db.execute('''
          CREATE TABLE $_composeTable (
            request_id TEXT PRIMARY KEY,
            label TEXT NOT NULL,
            method TEXT NOT NULL,
            url TEXT NOT NULL,
            host TEXT NOT NULL,
            request_json TEXT NOT NULL,
            request_body BLOB,
            pinned_at INTEGER NOT NULL
          )
        ''');
        await db.execute('CREATE INDEX idx_compose_pinned ON $_composeTable (pinned_at DESC)');
      },
      onOpen: (Database db) async {
        // Better concurrency and crash durability on Android SQLite.
        try {
          await db.rawQuery('PRAGMA journal_mode = WAL');
          await db.rawQuery('PRAGMA synchronous = NORMAL');
        } catch (e) {
          logger.w('SQLite PRAGMA warning: $e');
        }
      },
    );
    _db = db;
    return db;
  }

  /// Serialize write operations to avoid SQLITE_BUSY under high traffic volume.
  Future<void> _enqueueWrite(Future<void> Function(Database db) action) {
    final next = _writeChain.then((_) async {
      try {
        final db = await database;
        await action(db);
      } catch (e, st) {
        logger.e('TrafficDb write failed', error: e, stackTrace: st);
      }
    });
    _writeChain = next;
    return next;
  }

  static String _sessionDateOf(DateTime time) {
    final y = time.year.toString().padLeft(4, '0');
    final m = time.month.toString().padLeft(2, '0');
    final d = time.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  static Uint8List? _safeBlob(List<int>? bytes) {
    if (bytes == null || bytes.isEmpty) return null;
    if (bytes.length > maxStoredBodyBytes) return null;
    return bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
  }

  static Map<String, dynamic> _serializeRequestMeta(HttpRequest request) {
    return {
      '_id': request.requestId,
      'uri': request.requestUrl,
      'method': request.method.name,
      'protocolVersion': request.protocolVersion,
      'packageSize': request.packageSize,
      'headers': request.headers.toJson(),
      if (request.trailers != null) 'trailers': request.trailers!.toJson(),
      'requestTime': request.requestTime.millisecondsSinceEpoch,
      'remoteHost': request.remoteHost,
      'remotePort': request.remotePort,
      if (request.hostAndPort != null) 'scheme': request.hostAndPort!.scheme,
      if (request.hostAndPort != null) 'host': request.hostAndPort!.host,
      if (request.hostAndPort != null) 'port': request.hostAndPort!.port,
      if (request.processInfo != null) 'processInfo': request.processInfo!.toJson(),
      if (request.messages.isNotEmpty) 'messages': request.messages.map((e) => e.toJson()).toList(),
    };
  }

  static Map<String, dynamic> _serializeResponseMeta(HttpResponse response) {
    return {
      'requestUrl': response.requestUrl,
      'protocolVersion': response.protocolVersion,
      'packageSize': response.packageSize,
      'status': {
        'code': response.status.code,
        'reasonPhrase': response.status.reasonPhrase,
      },
      'headers': response.headers.toJson(),
      if (response.trailers != null) 'trailers': response.trailers!.toJson(),
      'responseTime': response.responseTime.millisecondsSinceEpoch,
      if (response.messages.isNotEmpty) 'messages': response.messages.map((e) => e.toJson()).toList(),
    };
  }

  static HttpRequest _deserializeRequest(String metaJson, Uint8List? bodyBytes) {
    final json = jsonDecode(metaJson) as Map<String, dynamic>;
    final method = HttpMethod.valueOf(json['method']?.toString() ?? 'GET');
    final uri = json['uri']?.toString() ?? '';
    final req = HttpRequest(method, uri, protocolVersion: json['protocolVersion']?.toString() ?? 'HTTP/1.1');
    req.requestId = json['_id']?.toString() ?? req.requestId;
    if (json['headers'] is Map) {
      req.headers.addAll(HttpHeaders.fromJson(Map<String, dynamic>.from(json['headers'] as Map)));
    }
    if (json['trailers'] is Map) {
      req.trailers = HttpHeaders.fromJson(Map<String, dynamic>.from(json['trailers'] as Map));
    }
    if (json['host'] is String && json['port'] is int) {
      req.hostAndPort = HostAndPort.host(
        json['host'] as String,
        json['port'] as int,
        scheme: json['scheme']?.toString() ?? HostAndPort.httpScheme,
      );
    } else if (uri.isNotEmpty) {
      try {
        req.hostAndPort = HostAndPort.of(uri);
      } catch (_) {}
    }
    req.remoteHost = json['remoteHost']?.toString();
    req.remotePort = json['remotePort'] is int ? json['remotePort'] as int : null;
    req.packageSize = json['packageSize'] is int ? json['packageSize'] as int : null;
    if (json['requestTime'] is int) {
      req.requestTime = DateTime.fromMillisecondsSinceEpoch(json['requestTime'] as int);
    }
    if (json['processInfo'] is Map) {
      try {
        req.processInfo = ProcessInfo.fromJson(Map<String, dynamic>.from(json['processInfo'] as Map));
      } catch (_) {}
    }
    if (json['messages'] is List) {
      req.messages = (json['messages'] as List)
          .whereType<Map>()
          .map((e) => WebSocketFrame.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    }
    if (bodyBytes != null && bodyBytes.isNotEmpty) {
      req.body = bodyBytes;
    }
    return req;
  }

  static HttpResponse _deserializeResponse(String metaJson, Uint8List? bodyBytes, HttpRequest req) {
    final json = jsonDecode(metaJson) as Map<String, dynamic>;
    final statusMap = json['status'] is Map ? Map<String, dynamic>.from(json['status'] as Map) : const {};
    final code = statusMap['code'] is int ? statusMap['code'] as int : 0;
    final reason = statusMap['reasonPhrase']?.toString() ?? '';
    final res = HttpResponse(HttpStatus(code, reason), protocolVersion: json['protocolVersion']?.toString() ?? 'HTTP/1.1');
    res.requestId = req.requestId;
    res.request = req;
    if (json['headers'] is Map) {
      res.headers.addAll(HttpHeaders.fromJson(Map<String, dynamic>.from(json['headers'] as Map)));
    }
    if (json['trailers'] is Map) {
      res.trailers = HttpHeaders.fromJson(Map<String, dynamic>.from(json['trailers'] as Map));
    }
    res.packageSize = json['packageSize'] is int ? json['packageSize'] as int : null;
    if (json['responseTime'] is int) {
      res.responseTime = DateTime.fromMillisecondsSinceEpoch(json['responseTime'] as int);
    }
    if (json['messages'] is List) {
      res.messages = (json['messages'] as List)
          .whereType<Map>()
          .map((e) => WebSocketFrame.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    }
    if (bodyBytes != null && bodyBytes.isNotEmpty) {
      res.body = bodyBytes;
    }
    return res;
  }

  static HttpRequest _rowToHttpRequest(Map<String, Object?> row) {
    final reqJson = row['request_json'] as String;
    final reqBody = row['request_body'] as Uint8List?;
    final req = _deserializeRequest(reqJson, reqBody);
    final resJson = row['response_json'] as String?;
    if (resJson != null && resJson.isNotEmpty) {
      final resBody = row['response_body'] as Uint8List?;
      req.response = _deserializeResponse(resJson, resBody, req);
    }
    return req;
  }

  /// Persist a captured HTTP request. Never removes other rows.
  Future<void> upsertRequest(HttpRequest request) {
    return _enqueueWrite((db) async {
      final res = request.response;
      final durationMs = res == null ? null : res.responseTime.difference(request.requestTime).inMilliseconds;
      await db.insert(
        _trafficTable,
        {
          'request_id': request.requestId,
          'session_date': _sessionDateOf(request.requestTime),
          'method': request.method.name,
          'url': request.requestUrl,
          'host': request.hostAndPort?.host ?? request.requestUri?.host ?? '',
          'path': request.path,
          'status_code': res?.status.code,
          'protocol_version': request.protocolVersion,
          'content_type': res?.headers.contentType ?? request.headers.contentType,
          'request_time': request.requestTime.millisecondsSinceEpoch,
          'response_time': res?.responseTime.millisecondsSinceEpoch,
          'duration_ms': durationMs,
          'request_size': request.packageSize ?? request.body?.length ?? 0,
          'response_size': res?.packageSize ?? res?.body?.length ?? 0,
          'app_package': request.processInfo?.id,
          'request_json': jsonEncode(_serializeRequestMeta(request)),
          'request_body': _safeBlob(request.body),
          'response_json': res == null ? null : jsonEncode(_serializeResponseMeta(res)),
          'response_body': res == null ? null : _safeBlob(res.body),
          'is_websocket': (request.isWebSocket || (res?.isWebSocket ?? false)) ? 1 : 0,
          'created_at': DateTime.now().millisecondsSinceEpoch,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    });
  }

  /// Persist a batch of modified requests atomically inside one SQLite batch.
  Future<void> upsertRequestsBatch(List<HttpRequest> requests) {
    if (requests.isEmpty) return Future.value();
    return _enqueueWrite((db) async {
      final batch = db.batch();
      for (final req in requests) {
        final res = req.response;
        final durationMs = res == null ? null : res.responseTime.difference(req.requestTime).inMilliseconds;
        batch.insert(
          _trafficTable,
          {
            'request_id': req.requestId,
            'session_date': _sessionDateOf(req.requestTime),
            'method': req.method.name,
            'url': req.requestUrl,
            'host': req.hostAndPort?.host ?? req.requestUri?.host ?? '',
            'path': req.path,
            'status_code': res?.status.code,
            'protocol_version': req.protocolVersion,
            'content_type': res?.headers.contentType ?? req.headers.contentType,
            'request_time': req.requestTime.millisecondsSinceEpoch,
            'response_time': res?.responseTime.millisecondsSinceEpoch,
            'duration_ms': durationMs,
            'request_size': req.packageSize ?? req.body?.length ?? 0,
            'response_size': res?.packageSize ?? res?.body?.length ?? 0,
            'app_package': req.processInfo?.id,
            'request_json': jsonEncode(_serializeRequestMeta(req)),
            'request_body': _safeBlob(req.body),
            'response_json': res == null ? null : jsonEncode(_serializeResponseMeta(res)),
            'response_body': res == null ? null : _safeBlob(res.body),
            'is_websocket': (req.isWebSocket || (res?.isWebSocket ?? false)) ? 1 : 0,
            'created_at': DateTime.now().millisecondsSinceEpoch,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await batch.commit(noResult: true);
    });
  }

  /// Update response columns for an existing captured request (or insert if missing).
  Future<void> updateResponse(HttpResponse response) {
    final req = response.request;
    if (req == null) return Future.value();
    return _enqueueWrite((db) async {
      final durationMs = response.responseTime.difference(req.requestTime).inMilliseconds;
      final updated = await db.update(
        _trafficTable,
        {
          'status_code': response.status.code,
          'content_type': response.headers.contentType,
          'response_time': response.responseTime.millisecondsSinceEpoch,
          'duration_ms': durationMs,
          'response_size': response.packageSize ?? response.body?.length ?? 0,
          'response_json': jsonEncode(_serializeResponseMeta(response)),
          'response_body': _safeBlob(response.body),
          'is_websocket': (req.isWebSocket || response.isWebSocket) ? 1 : 0,
        },
        where: 'request_id = ?',
        whereArgs: [req.requestId],
      );
      if (updated == 0) {
        req.response = response;
        await db.insert(
          _trafficTable,
          {
            'request_id': req.requestId,
            'session_date': _sessionDateOf(req.requestTime),
            'method': req.method.name,
            'url': req.requestUrl,
            'host': req.hostAndPort?.host ?? req.requestUri?.host ?? '',
            'path': req.path,
            'status_code': response.status.code,
            'protocol_version': req.protocolVersion,
            'content_type': response.headers.contentType,
            'request_time': req.requestTime.millisecondsSinceEpoch,
            'response_time': response.responseTime.millisecondsSinceEpoch,
            'duration_ms': durationMs,
            'request_size': req.packageSize ?? req.body?.length ?? 0,
            'response_size': response.packageSize ?? response.body?.length ?? 0,
            'app_package': req.processInfo?.id,
            'request_json': jsonEncode(_serializeRequestMeta(req)),
            'request_body': _safeBlob(req.body),
            'response_json': jsonEncode(_serializeResponseMeta(response)),
            'response_body': _safeBlob(response.body),
            'is_websocket': (req.isWebSocket || response.isWebSocket) ? 1 : 0,
            'created_at': DateTime.now().millisecondsSinceEpoch,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    });
  }

  /// Load all persisted requests ordered chronologically (oldest first).
  Future<List<HttpRequest>> loadAllRequests({int? limit, int offset = 0}) async {
    try {
      final db = await database;
      final rows = await db.query(
        _trafficTable,
        orderBy: 'request_time ASC',
        limit: limit,
        offset: limit != null ? offset : null,
      );
      final result = <HttpRequest>[];
      for (final row in rows) {
        try {
          result.add(_rowToHttpRequest(row));
        } catch (e) {
          logger.w('Skipping corrupted TrafficDb row ${row['request_id']}: $e');
        }
      }
      return result;
    } catch (e, st) {
      logger.e('TrafficDb loadAllRequests failed', error: e, stackTrace: st);
      return [];
    }
  }

  Future<int> countRequests() async {
    try {
      final db = await database;
      final result = await db.rawQuery('SELECT COUNT(*) as cnt FROM $_trafficTable');
      return Sqflite.firstIntValue(result) ?? 0;
    } catch (_) {
      return 0;
    }
  }

  /// Delete a single request explicitly requested by user (e.g. swipe left/right).
  Future<void> deleteRequest(String requestId) {
    return _enqueueWrite((db) async {
      await db.delete(_trafficTable, where: 'request_id = ?', whereArgs: [requestId]);
    });
  }

  /// Delete multiple requests explicitly requested by user.
  Future<void> deleteRequests(Iterable<String> requestIds) {
    final ids = requestIds.toList();
    if (ids.isEmpty) return Future.value();
    return _enqueueWrite((db) async {
      const chunkSize = 500;
      for (int i = 0; i < ids.length; i += chunkSize) {
        final chunk = ids.sublist(i, i + chunkSize > ids.length ? ids.length : i + chunkSize);
        final placeholders = List.filled(chunk.length, '?').join(',');
        await db.delete(_trafficTable, where: 'request_id IN ($placeholders)', whereArgs: chunk);
      }
    });
  }

  /// Clear ALL captured traffic. ONLY call on explicit user confirmation/action.
  Future<void> clearAllRequests() {
    return _enqueueWrite((db) async {
      await db.delete(_trafficTable);
    });
  }

  /// Search across ALL stored requests in SQLite (used by History Search #1055).
  Future<List<HttpRequest>> searchRequests(String query, {int limit = 500}) async {
    final q = query.trim();
    if (q.isEmpty) return loadAllRequests(limit: limit);
    try {
      final db = await database;
      final like = '%$q%';
      final rows = await db.query(
        _trafficTable,
        where: 'url LIKE ? OR host LIKE ? OR path LIKE ? OR method LIKE ? OR CAST(status_code AS TEXT) LIKE ? OR request_json LIKE ? OR response_json LIKE ?',
        whereArgs: [like, like, like, like, like, like, like],
        orderBy: 'request_time DESC',
        limit: limit,
      );
      final results = <HttpRequest>[];
      final seen = <String>{};
      for (final row in rows) {
        final id = row['request_id'] as String?;
        if (id != null) seen.add(id);
        try {
          results.add(_rowToHttpRequest(row));
        } catch (_) {}
      }

      // Also scan text bodies in paginated batches excluding already-matched IDs (#1055)
      if (results.length < limit) {
        final lower = q.toLowerCase();
        int offset = 0;
        const batchSize = 250;
        while (results.length < limit && offset < 2000) {
          final bodyRows = await db.query(
            _trafficTable,
            where: 'request_body IS NOT NULL OR response_body IS NOT NULL',
            orderBy: 'request_time DESC',
            limit: batchSize,
            offset: offset,
          );
          if (bodyRows.isEmpty) break;
          offset += bodyRows.length;
          for (final row in bodyRows) {
            if (results.length >= limit) break;
            final id = row['request_id'] as String?;
            if (id == null || seen.contains(id)) continue;
            try {
              final req = _rowToHttpRequest(row);
              final reqText = _isTextEditable(req) ? req.bodyAsString.toLowerCase() : '';
              final res = req.response;
              final resText = (res != null && _isTextEditable(res)) ? res.bodyAsString.toLowerCase() : '';
              if (reqText.contains(lower) || resText.contains(lower)) {
                results.add(req);
                seen.add(id);
              }
            } catch (_) {}
          }
        }
      }
      return results;
    } catch (e, st) {
      logger.e('TrafficDb searchRequests failed', error: e, stackTrace: st);
      return [];
    }
  }

  /// Replace one value with another across ALL requests in memory and in SQLite DB.
  Future<ReplaceSummary> replaceAcrossRequests({
    required List<HttpRequest> requests,
    required String findValue,
    required String replaceValue,
    bool useRegex = false,
    bool caseSensitive = true,
    bool includeUrl = true,
    bool includeHeaders = true,
    bool includeRequestBody = true,
    bool includeResponseBody = true,
    bool dryRun = false,
  }) async {
    if (findValue.isEmpty) {
      return const ReplaceSummary(matchedRequests: 0, totalReplacements: 0);
    }

    final pattern = useRegex
        ? RegExp(findValue, caseSensitive: caseSensitive)
        : RegExp(RegExp.escape(findValue), caseSensitive: caseSensitive);

    int matchedRequests = 0;
    int totalReplacements = 0;
    final modified = <HttpRequest>[];

    String applyReplace(String input, void Function(int count) onCount) {
      int count = 0;
      final out = input.replaceAllMapped(pattern, (match) {
        count++;
        if (useRegex && replaceValue.contains(r'$')) {
          return replaceValue.replaceAllMapped(RegExp(r'\$(\d+)'), (g) {
            final idx = int.tryParse(g.group(1)!);
            if (idx != null && idx <= match.groupCount) {
              return match.group(idx) ?? '';
            }
            return g.group(0)!;
          });
        }
        return replaceValue;
      });
      if (count > 0) onCount(count);
      return out;
    }

    for (final req in requests) {
      int reqCount = 0;

      // URL
      if (includeUrl) {
        final originalUrl = req.requestUrl;
        final replacedUrl = applyReplace(originalUrl, (c) => reqCount += c);
        if (replacedUrl != originalUrl) {
          if (!dryRun) {
            req.uri = replacedUrl;
            try {
              req.hostAndPort = HostAndPort.of(replacedUrl);
            } catch (_) {}
          }
        }
      }

      // Headers (request & response) — collision-free rebuild
      if (includeHeaders) {
        void replaceHeaders(HttpHeaders headers) {
          final snapshot = Map<String, List<String>>.from(headers.getHeaders());
          final rebuilt = HttpHeaders();
          bool changed = false;
          for (final entry in snapshot.entries) {
            final newKey = applyReplace(entry.key, (c) => reqCount += c);
            final newValues = entry.value.map((v) => applyReplace(v, (c) => reqCount += c)).toList();
            if (newKey != entry.key || !_listEquals(entry.value, newValues)) {
              changed = true;
            }
            for (final nv in newValues) {
              rebuilt.add(newKey, nv);
            }
          }
          if (!dryRun && changed) {
            headers.clear();
            headers.addAll(rebuilt);
          }
        }

        replaceHeaders(req.headers);
        if (req.response != null) {
          replaceHeaders(req.response!.headers);
        }
      }

      // Request body (skip binary / zstd / >2MB)
      if (includeRequestBody && _isTextEditable(req)) {
        final original = req.bodyAsString;
        if (original.isNotEmpty) {
          final replaced = applyReplace(original, (c) => reqCount += c);
          if (replaced != original && !dryRun) {
            req.body = utf8.encode(replaced);
            req.headers.remove(HttpHeaders.CONTENT_ENCODING);
            req.headers.remove('Transfer-Encoding');
            req.headers.contentLength = req.body!.length;
            req.packageSize = req.body!.length;
          }
        }
      }

      // Response body (skip binary / zstd / >2MB)
      final res = req.response;
      if (includeResponseBody && res != null && _isTextEditable(res)) {
        final original = res.bodyAsString;
        if (original.isNotEmpty) {
          final replaced = applyReplace(original, (c) => reqCount += c);
          if (replaced != original && !dryRun) {
            res.body = utf8.encode(replaced);
            res.headers.remove(HttpHeaders.CONTENT_ENCODING);
            res.headers.remove('Transfer-Encoding');
            res.headers.contentLength = res.body!.length;
            res.packageSize = res.body!.length;
          }
        }
      }

      if (reqCount > 0) {
        matchedRequests++;
        totalReplacements += reqCount;
        if (!dryRun) modified.add(req);
      }
    }

    int updatedDbRows = 0;
    if (!dryRun && modified.isNotEmpty) {
      await _enqueueWrite((db) async {
        final batch = db.batch();
        for (final req in modified) {
          final res = req.response;
          final durationMs = res == null ? null : res.responseTime.difference(req.requestTime).inMilliseconds;
          batch.insert(
            _trafficTable,
            {
              'request_id': req.requestId,
              'session_date': _sessionDateOf(req.requestTime),
              'method': req.method.name,
              'url': req.requestUrl,
              'host': req.hostAndPort?.host ?? req.requestUri?.host ?? '',
              'path': req.path,
              'status_code': res?.status.code,
              'protocol_version': req.protocolVersion,
              'content_type': res?.headers.contentType ?? req.headers.contentType,
              'request_time': req.requestTime.millisecondsSinceEpoch,
              'response_time': res?.responseTime.millisecondsSinceEpoch,
              'duration_ms': durationMs,
              'request_size': req.packageSize ?? req.body?.length ?? 0,
              'response_size': res?.packageSize ?? res?.body?.length ?? 0,
              'app_package': req.processInfo?.id,
              'request_json': jsonEncode(_serializeRequestMeta(req)),
              'request_body': _safeBlob(req.body),
              'response_json': res == null ? null : jsonEncode(_serializeResponseMeta(res)),
              'response_body': res == null ? null : _safeBlob(res.body),
              'is_websocket': (req.isWebSocket || (res?.isWebSocket ?? false)) ? 1 : 0,
              'created_at': DateTime.now().millisecondsSinceEpoch,
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
          updatedDbRows++;
        }
        await batch.commit(noResult: true);
      });
    }

    return ReplaceSummary(
      matchedRequests: matchedRequests,
      totalReplacements: totalReplacements,
      updatedDbRows: updatedDbRows,
    );
  }

  static bool _isTextEditable(HttpMessage m) {
    final b = m.body;
    if (b == null || b.isEmpty || b.length > 2 * 1024 * 1024) return false;
    final enc = (m.headers.contentEncoding ?? '').toLowerCase();
    if (enc == 'zstd') return false;
    final ct = m.headers.contentType.toLowerCase();
    if (ct.startsWith('image/') ||
        ct.startsWith('video/') ||
        ct.startsWith('audio/') ||
        ct.startsWith('font/') ||
        ct.contains('octet-stream') ||
        ct.contains('application/pdf') ||
        ct.contains('application/zip') ||
        ct.contains('protobuf')) {
      return false;
    }
    return true;
  }

  static bool _listEquals(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  // ==================== Compose (Pinned Requests) ====================

  Future<void> _reloadPinnedCompose() async {
    try {
      final db = await database;
      final rows = await db.query(_composeTable, orderBy: 'pinned_at DESC');
      final entries = <ComposeEntry>[];
      for (final row in rows) {
        try {
          final req = _deserializeRequest(
            row['request_json'] as String,
            row['request_body'] as Uint8List?,
          );
          entries.add(ComposeEntry(
            requestId: row['request_id'] as String,
            label: row['label'] as String,
            method: row['method'] as String,
            url: row['url'] as String,
            host: row['host'] as String,
            pinnedAt: row['pinned_at'] as int,
            request: req,
          ));
        } catch (e) {
          logger.w('Skipping corrupted compose row ${row['request_id']}: $e');
        }
      }
      pinnedNotifier.value = entries;
    } catch (e, st) {
      logger.e('TrafficDb _reloadPinnedCompose failed', error: e, stackTrace: st);
    }
  }

  bool isComposePinned(String requestId) {
    return pinnedNotifier.value.any((e) => e.requestId == requestId);
  }

  /// Pin a request into the left side drawer's Compose section.
  Future<void> pinCompose(HttpRequest request, {String? label}) async {
    final host = request.hostAndPort?.host ?? request.requestUri?.host ?? '';
    final path = request.path.isNotEmpty ? request.path : '/';
    final entryLabel = (label != null && label.trim().isNotEmpty) ? label.trim() : '${request.method.name} $path';
    final now = DateTime.now().millisecondsSinceEpoch;

    await _enqueueWrite((db) async {
      await db.insert(
        _composeTable,
        {
          'request_id': request.requestId,
          'label': entryLabel,
          'method': request.method.name,
          'url': request.requestUrl,
          'host': host,
          'request_json': jsonEncode(_serializeRequestMeta(request)),
          'request_body': _safeBlob(request.body),
          'pinned_at': now,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    });
    await _reloadPinnedCompose();
  }

  /// Remove a pinned Compose request from the drawer and DB.
  Future<void> unpinCompose(String requestId) async {
    await _enqueueWrite((db) async {
      await db.delete(_composeTable, where: 'request_id = ?', whereArgs: [requestId]);
    });
    await _reloadPinnedCompose();
  }

  /// Clear all pinned Compose requests.
  Future<void> clearAllCompose() async {
    await _enqueueWrite((db) async {
      await db.delete(_composeTable);
    });
    pinnedNotifier.value = [];
  }
}
