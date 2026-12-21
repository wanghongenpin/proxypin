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

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:proxypin/network/channel/host_port.dart';
import 'package:proxypin/network/components/interceptor.dart';
import 'package:proxypin/network/http/http.dart';
import 'package:proxypin/network/http/http_headers.dart';
import 'package:proxypin/network/util/file_read.dart';
import 'package:proxypin/network/util/logger.dart';

enum ReplaceDirection { both, request, response }

class GlobalReplaceRule {
  final String id;
  String find;
  String replace;
  bool enabled;
  ReplaceDirection direction;
  bool inUrl;
  bool inHeaders;
  bool inBody;
  bool caseSensitive;
  bool useRegex;
  int hitCount;

  GlobalReplaceRule({
    String? id,
    required this.find,
    required this.replace,
    this.enabled = true,
    this.direction = ReplaceDirection.both,
    this.inUrl = true,
    this.inHeaders = true,
    this.inBody = true,
    this.caseSensitive = true,
    this.useRegex = false,
    this.hitCount = 0,
  }) : id = id ?? '${DateTime.now().microsecondsSinceEpoch}';

  bool get appliesToRequest => direction == ReplaceDirection.both || direction == ReplaceDirection.request;

  bool get appliesToResponse => direction == ReplaceDirection.both || direction == ReplaceDirection.response;

  RegExp? compilePattern() {
    if (find.isEmpty) return null;
    try {
      return useRegex
          ? RegExp(find, caseSensitive: caseSensitive)
          : RegExp(RegExp.escape(find), caseSensitive: caseSensitive);
    } catch (e) {
      logger.w('GlobalReplace invalid pattern "$find": $e');
      return null;
    }
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'find': find,
        'replace': replace,
        'enabled': enabled,
        'direction': direction.name,
        'inUrl': inUrl,
        'inHeaders': inHeaders,
        'inBody': inBody,
        'caseSensitive': caseSensitive,
        'useRegex': useRegex,
      };

  factory GlobalReplaceRule.fromJson(Map<String, dynamic> json) {
    final dirName = json['direction']?.toString() ?? ReplaceDirection.both.name;
    final dir = ReplaceDirection.values.firstWhere(
      (e) => e.name == dirName,
      orElse: () => ReplaceDirection.both,
    );
    return GlobalReplaceRule(
      id: json['id']?.toString(),
      find: json['find']?.toString() ?? '',
      replace: json['replace']?.toString() ?? '',
      enabled: json['enabled'] != false,
      direction: dir,
      inUrl: json['inUrl'] != false,
      inHeaders: json['inHeaders'] != false,
      inBody: json['inBody'] != false,
      caseSensitive: json['caseSensitive'] != false,
      useRegex: json['useRegex'] == true,
    );
  }
}

/// Live Find & Replace interceptor that ONLY modifies upcoming outgoing requests
/// and incoming responses in transit. Previously captured/stored traffic is never modified.
class GlobalReplaceInterceptor extends Interceptor {
  GlobalReplaceInterceptor._();

  static final GlobalReplaceInterceptor instance = GlobalReplaceInterceptor._();

  static const String _configFileName = 'global_replace.json';
  static const int _maxEditableBodyBytes = 5 * 1024 * 1024;

  final ValueNotifier<bool> enabledNotifier = ValueNotifier<bool>(true);
  final ValueNotifier<List<GlobalReplaceRule>> rulesNotifier = ValueNotifier<List<GlobalReplaceRule>>([]);

  bool _loaded = false;
  Future<void>? _loadFuture;

  bool get enabled => enabledNotifier.value;

  List<GlobalReplaceRule> get rules => rulesNotifier.value;

  Future<void> ensureLoaded() {
    if (_loaded) return Future.value();
    return _loadFuture ??= _load();
  }

  Future<File> _configFile() async {
    final home = await FileRead.homeDir();
    return File('${home.path}${Platform.pathSeparator}$_configFileName');
  }

  Future<void> _load() async {
    try {
      final file = await _configFile();
      if (await file.exists()) {
        final raw = await file.readAsString();
        if (raw.trim().isNotEmpty) {
          final json = jsonDecode(raw) as Map<String, dynamic>;
          enabledNotifier.value = json['enabled'] != false;
          final list = (json['rules'] as List? ?? const [])
              .whereType<Map>()
              .map((m) => GlobalReplaceRule.fromJson(Map<String, dynamic>.from(m)))
              .toList();
          rulesNotifier.value = list;
        }
      }
    } catch (e) {
      logger.w('Failed to load global_replace.json', error: e);
    } finally {
      _loaded = true;
    }
  }

  Future<void> _save() async {
    try {
      final file = await _configFile();
      if (!await file.exists()) {
        await file.create(recursive: true);
      }
      final payload = {
        'enabled': enabledNotifier.value,
        'rules': rulesNotifier.value.map((r) => r.toJson()).toList(),
      };
      await file.writeAsString(jsonEncode(payload));
    } catch (e) {
      logger.w('Failed to save global_replace.json', error: e);
    }
  }

  Future<void> setEnabled(bool value) async {
    await ensureLoaded();
    enabledNotifier.value = value;
    await _save();
  }

  Future<void> addRule(GlobalReplaceRule rule) async {
    await ensureLoaded();
    rulesNotifier.value = [rule, ...rulesNotifier.value];
    await _save();
  }

  Future<void> updateRule(GlobalReplaceRule updated) async {
    await ensureLoaded();
    final next = List<GlobalReplaceRule>.of(rulesNotifier.value);
    final idx = next.indexWhere((r) => r.id == updated.id);
    if (idx >= 0) {
      updated.hitCount = next[idx].hitCount;
      next[idx] = updated;
    } else {
      next.insert(0, updated);
    }
    rulesNotifier.value = next;
    await _save();
  }

  Future<void> toggleRule(String id, bool enabled) async {
    await ensureLoaded();
    final next = List<GlobalReplaceRule>.of(rulesNotifier.value);
    final idx = next.indexWhere((r) => r.id == id);
    if (idx >= 0) {
      next[idx].enabled = enabled;
      rulesNotifier.value = next;
      await _save();
    }
  }

  Future<void> removeRule(String id) async {
    await ensureLoaded();
    rulesNotifier.value = rulesNotifier.value.where((r) => r.id != id).toList();
    await _save();
  }

  Future<void> clearAllRules() async {
    await ensureLoaded();
    rulesNotifier.value = const [];
    await _save();
  }

  @override
  int get priority => 10;

  @override
  Future<HttpRequest?> onRequest(HttpRequest request) async {
    await ensureLoaded();
    if (!enabled || rules.isEmpty) return request;

    bool anyHit = false;
    for (final rule in rules) {
      if (!rule.enabled || !rule.appliesToRequest) continue;
      final pattern = rule.compilePattern();
      if (pattern == null) continue;

      int hits = 0;

      // 1. URL (full URL / path / query)
      if (rule.inUrl) {
        final origUrl = request.requestUrl;
        final replacedUrl = _apply(origUrl, pattern, rule, (c) => hits += c);
        if (replacedUrl != origUrl) {
          final parsed = Uri.tryParse(replacedUrl);
          if (parsed != null) {
            final origHost = request.hostAndPort?.host;
            final newHost = parsed.host;
            if (parsed.isScheme('https') && (origHost == null || origHost == newHost)) {
              request.uri = parsed.path + (parsed.hasQuery ? '?${parsed.query}' : '');
            } else {
              request.uri = replacedUrl;
            }
            if (newHost.isNotEmpty && newHost != origHost) {
              final portSuffix = parsed.hasPort && parsed.port != 80 && parsed.port != 443 ? ':${parsed.port}' : '';
              request.headers.host = '$newHost$portSuffix';
              try {
                request.hostAndPort = HostAndPort.of(replacedUrl);
              } catch (_) {}
            }
          } else {
            request.uri = replacedUrl;
          }
        }
      }

      // 2. Request Headers
      if (rule.inHeaders) {
        _replaceHeaders(request.headers, pattern, rule, (c) => hits += c);
      }

      // 3. Request Body
      if (rule.inBody && _isTextEditable(request)) {
        await _replaceBody(request, pattern, rule, (c) => hits += c);
      }

      if (hits > 0) {
        rule.hitCount += hits;
        anyHit = true;
      }
    }

    if (anyHit) {
      // Trigger UI hit counter refresh without touching disk.
      rulesNotifier.value = List<GlobalReplaceRule>.of(rulesNotifier.value);
    }
    return request;
  }

  @override
  Future<HttpResponse?> onResponse(HttpRequest request, HttpResponse response) async {
    await ensureLoaded();
    if (!enabled || rules.isEmpty) return response;

    bool anyHit = false;
    for (final rule in rules) {
      if (!rule.enabled || !rule.appliesToResponse) continue;
      final pattern = rule.compilePattern();
      if (pattern == null) continue;

      int hits = 0;

      // 1. Response Headers
      if (rule.inHeaders) {
        _replaceHeaders(response.headers, pattern, rule, (c) => hits += c);
      }

      // 2. Response Body
      if (rule.inBody && _isTextEditable(response)) {
        await _replaceBody(response, pattern, rule, (c) => hits += c);
      }

      if (hits > 0) {
        rule.hitCount += hits;
        anyHit = true;
      }
    }

    if (anyHit) {
      rulesNotifier.value = List<GlobalReplaceRule>.of(rulesNotifier.value);
    }
    return response;
  }

  static String _apply(String input, RegExp pattern, GlobalReplaceRule rule, void Function(int) onCount) {
    int count = 0;
    final out = input.replaceAllMapped(pattern, (match) {
      count++;
      if (rule.useRegex && rule.replace.contains(r'$')) {
        return rule.replace.replaceAllMapped(RegExp(r'\$(\d+)'), (g) {
          final idx = int.tryParse(g.group(1)!);
          if (idx != null && idx <= match.groupCount) {
            return match.group(idx) ?? '';
          }
          return g.group(0)!;
        });
      }
      return rule.replace;
    });
    if (count > 0) onCount(count);
    return out;
  }

  static void _replaceHeaders(
    HttpHeaders headers,
    RegExp pattern,
    GlobalReplaceRule rule,
    void Function(int) onCount,
  ) {
    final snapshot = Map<String, List<String>>.from(headers.getHeaders());
    final rebuilt = HttpHeaders();
    bool changed = false;

    snapshot.forEach((key, values) {
      // Never rewrite Content-Length directly; body replacement recalculates it.
      if (key.toLowerCase() == 'content-length') {
        for (final v in values) {
          rebuilt.add(key, v);
        }
        return;
      }
      final newKey = _apply(key, pattern, rule, onCount);
      final newValues = values.map((v) => _apply(v, pattern, rule, onCount)).toList();
      if (newKey != key || !_listEquals(values, newValues)) {
        changed = true;
      }
      for (final nv in newValues) {
        rebuilt.add(newKey, nv);
      }
    });

    if (changed) {
      headers.clear();
      headers.addAll(rebuilt);
    }
  }

  static Future<void> _replaceBody(
    HttpMessage message,
    RegExp pattern,
    GlobalReplaceRule rule,
    void Function(int) onCount,
  ) async {
    try {
      final original = await message.decodeBodyString();
      if (original.isEmpty) return;
      final replaced = _apply(original, pattern, rule, onCount);
      if (replaced != original) {
        final isUtf8 = message.charset == null ||
            message.charset!.toLowerCase() == 'utf-8' ||
            message.charset!.toLowerCase() == 'utf8';
        message.body = isUtf8 ? utf8.encode(replaced) : replaced.codeUnits;
        message.headers.remove(HttpHeaders.CONTENT_ENCODING);
        message.headers.remove('Transfer-Encoding');
        message.headers.contentLength = message.body!.length;
        message.packageSize = message.body!.length;
      }
    } catch (e) {
      logger.w('GlobalReplace body replace error: $e');
    }
  }

  static bool _isTextEditable(HttpMessage message) {
    final b = message.body;
    if (b == null || b.isEmpty || b.length > _maxEditableBodyBytes) return false;
    final ct = message.headers.contentType.toLowerCase();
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
}
