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

import 'package:flutter/material.dart';
import 'package:flutter_toastr/flutter_toastr.dart';
import 'package:proxypin/network/channel/host_port.dart';
import 'package:proxypin/network/components/manager/request_rewrite_manager.dart';
import 'package:proxypin/network/components/manager/rewrite_rule.dart';
import 'package:proxypin/network/http/http.dart';
import 'package:proxypin/network/http/http_headers.dart';
import 'package:proxypin/storage/traffic_db.dart';
import 'package:proxypin/ui/mobile/mobile.dart';
import 'package:proxypin/utils/listenable_list.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum _MatchMode { literal, regex, wholeWord }

class _ReplacePair {
  final TextEditingController findCtrl;
  final TextEditingController replaceCtrl;

  _ReplacePair({String find = '', String replace = ''})
      : findCtrl = TextEditingController(text: find),
        replaceCtrl = TextEditingController(text: replace);

  void dispose() {
    findCtrl.dispose();
    replaceCtrl.dispose();
  }

  Map<String, String> toJson() => {'find': findCtrl.text, 'replace': replaceCtrl.text};
}

class _DiffSnippet {
  final String field;
  final String before;
  final String after;

  const _DiffSnippet({required this.field, required this.before, required this.after});
}

class _MatchPreview {
  final HttpRequest request;
  final int count;
  final List<_DiffSnippet> snippets;
  bool selected;

  _MatchPreview({
    required this.request,
    required this.count,
    required this.snippets,
    this.selected = true,
  });
}

class _RequestSnapshot {
  final HttpRequest request;
  final String uri;
  final HostAndPort? hostAndPort;
  final Map<String, List<String>> reqHeaders;
  final List<int>? reqBody;
  final int? reqPackageSize;
  final Map<String, List<String>>? resHeaders;
  final List<int>? resBody;
  final int? resPackageSize;

  _RequestSnapshot(this.request)
      : uri = request.uri,
        hostAndPort = request.hostAndPort,
        reqHeaders = request.headers.getHeaders().map((k, v) => MapEntry(k, List<String>.from(v))),
        reqBody = request.body == null ? null : List<int>.from(request.body!),
        reqPackageSize = request.packageSize,
        resHeaders = request.response?.headers.getHeaders().map((k, v) => MapEntry(k, List<String>.from(v))),
        resBody = request.response?.body == null ? null : List<int>.from(request.response!.body!),
        resPackageSize = request.response?.packageSize;

  void restore() {
    request.uri = uri;
    request.hostAndPort = hostAndPort;
    request.headers.clear();
    reqHeaders.forEach((k, vals) {
      for (final v in vals) {
        request.headers.add(k, v);
      }
    });
    request.body = reqBody == null ? null : List<int>.from(reqBody!);
    request.packageSize = reqPackageSize;

    final res = request.response;
    if (res != null && resHeaders != null) {
      res.headers.clear();
      resHeaders!.forEach((k, vals) {
        for (final v in vals) {
          res.headers.add(k, v);
        }
      });
      res.body = resBody == null ? null : List<int>.from(resBody!);
      res.packageSize = resPackageSize;
    }
  }
}

class _ReplacePreset {
  final String name;
  final List<Map<String, String>> pairs;
  final String matchMode;
  final bool caseSensitive;
  final bool includeUrl;
  final bool includeHeaders;
  final bool includeRequestBody;
  final bool includeResponseBody;
  final String urlFilter;
  final String methodFilter;

  const _ReplacePreset({
    required this.name,
    required this.pairs,
    required this.matchMode,
    required this.caseSensitive,
    required this.includeUrl,
    required this.includeHeaders,
    required this.includeRequestBody,
    required this.includeResponseBody,
    required this.urlFilter,
    required this.methodFilter,
  });

  Map<String, dynamic> toJson() => {
        'name': name,
        'pairs': pairs,
        'matchMode': matchMode,
        'caseSensitive': caseSensitive,
        'includeUrl': includeUrl,
        'includeHeaders': includeHeaders,
        'includeRequestBody': includeRequestBody,
        'includeResponseBody': includeResponseBody,
        'urlFilter': urlFilter,
        'methodFilter': methodFilter,
      };

  factory _ReplacePreset.fromJson(Map<String, dynamic> json) {
    final rawPairs = (json['pairs'] as List? ?? const []);
    return _ReplacePreset(
      name: json['name']?.toString() ?? 'Preset',
      pairs: rawPairs
          .whereType<Map>()
          .map((m) => {'find': m['find']?.toString() ?? '', 'replace': m['replace']?.toString() ?? ''})
          .toList(),
      matchMode: json['matchMode']?.toString() ?? _MatchMode.literal.name,
      caseSensitive: json['caseSensitive'] != false,
      includeUrl: json['includeUrl'] != false,
      includeHeaders: json['includeHeaders'] != false,
      includeRequestBody: json['includeRequestBody'] != false,
      includeResponseBody: json['includeResponseBody'] != false,
      urlFilter: json['urlFilter']?.toString() ?? '',
      methodFilter: json['methodFilter']?.toString() ?? 'ALL',
    );
  }
}

/// Advanced Find & Replace Pro across ALL captured requests (memory + SQLite DB)
/// Features:
/// - Multi-pair batch replacement with swap/add/remove
/// - Literal / Regex / Whole Word matching + Case Sensitivity
/// - Host/URL & HTTP Method filter scoping
/// - Interactive before/after diff preview with per-request checkboxes
/// - Saved reusable presets (persisted in SharedPreferences)
/// - 1-tap Undo Last Replace (restores memory + SQLite DB atomically)
/// - Optional automatic future Rewrite rule creation
class FindReplacePage extends StatefulWidget {
  final ListenableList<HttpRequest> container;

  const FindReplacePage({super.key, required this.container});

  @override
  State<FindReplacePage> createState() => _FindReplacePageState();
}

class _FindReplacePageState extends State<FindReplacePage> {
  static const String _presetsKey = 'proxypin_replace_pro_presets_v1';
  static const List<String> _methods = ['ALL', 'GET', 'POST', 'PUT', 'PATCH', 'DELETE', 'OPTIONS', 'HEAD'];

  final List<_ReplacePair> _pairs = [_ReplacePair()];
  final TextEditingController _urlFilterCtrl = TextEditingController();

  _MatchMode _matchMode = _MatchMode.literal;
  bool _caseSensitive = true;
  bool _includeUrl = true;
  bool _includeHeaders = true;
  bool _includeRequestBody = true;
  bool _includeResponseBody = true;
  bool _addRewriteRule = false;
  String _methodFilter = 'ALL';

  bool _busy = false;
  String? _summary;
  List<_MatchPreview> _previews = [];
  List<_RequestSnapshot> _lastUndoSnapshots = [];
  List<_ReplacePreset> _presets = [];

  @override
  void initState() {
    super.initState();
    _loadPresets();
  }

  @override
  void dispose() {
    for (final p in _pairs) {
      p.dispose();
    }
    _urlFilterCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadPresets() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_presetsKey);
      if (raw == null || raw.isEmpty) return;
      final list = (jsonDecode(raw) as List)
          .whereType<Map>()
          .map((m) => _ReplacePreset.fromJson(Map<String, dynamic>.from(m)))
          .toList();
      if (mounted) setState(() => _presets = list);
    } catch (_) {}
  }

  Future<void> _savePresets() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_presetsKey, jsonEncode(_presets.map((p) => p.toJson()).toList()));
    } catch (_) {}
  }

  void _promptSavePreset() {
    final activePairs = _pairs.where((p) => p.findCtrl.text.isNotEmpty).toList();
    if (activePairs.isEmpty) {
      FlutterToastr.show('Enter at least one Find value first', context);
      return;
    }
    final ctrl = TextEditingController();
    showDialog(
      context: context,
      builder: (dCtx) => AlertDialog(
        title: const Text('Save Replace Preset', style: TextStyle(fontSize: 16)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Preset Name',
            hintText: 'e.g. Switch API Host & Token',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dCtx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              final name = ctrl.text.trim();
              if (name.isEmpty) return;
              final preset = _ReplacePreset(
                name: name,
                pairs: activePairs.map((p) => p.toJson()).toList(),
                matchMode: _matchMode.name,
                caseSensitive: _caseSensitive,
                includeUrl: _includeUrl,
                includeHeaders: _includeHeaders,
                includeRequestBody: _includeRequestBody,
                includeResponseBody: _includeResponseBody,
                urlFilter: _urlFilterCtrl.text.trim(),
                methodFilter: _methodFilter,
              );
              setState(() {
                _presets.removeWhere((e) => e.name == name);
                _presets.insert(0, preset);
              });
              _savePresets();
              Navigator.pop(dCtx);
              FlutterToastr.show('Preset saved', context);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    ).whenComplete(ctrl.dispose);
  }

  void _applyPreset(_ReplacePreset preset) {
    for (final p in _pairs) {
      p.dispose();
    }
    _pairs.clear();
    if (preset.pairs.isEmpty) {
      _pairs.add(_ReplacePair());
    } else {
      for (final m in preset.pairs) {
        _pairs.add(_ReplacePair(find: m['find'] ?? '', replace: m['replace'] ?? ''));
      }
    }
    setState(() {
      _matchMode = _MatchMode.values.firstWhere(
        (m) => m.name == preset.matchMode,
        orElse: () => _MatchMode.literal,
      );
      _caseSensitive = preset.caseSensitive;
      _includeUrl = preset.includeUrl;
      _includeHeaders = preset.includeHeaders;
      _includeRequestBody = preset.includeRequestBody;
      _includeResponseBody = preset.includeResponseBody;
      _urlFilterCtrl.text = preset.urlFilter;
      _methodFilter = _methods.contains(preset.methodFilter) ? preset.methodFilter : 'ALL';
      _previews = [];
      _summary = 'Loaded preset "${preset.name}". Tap Preview to inspect matches.';
    });
  }

  RegExp? _compilePattern(String find) {
    switch (_matchMode) {
      case _MatchMode.literal:
        return RegExp(RegExp.escape(find), caseSensitive: _caseSensitive);
      case _MatchMode.wholeWord:
        return RegExp('\\b${RegExp.escape(find)}\\b', caseSensitive: _caseSensitive);
      case _MatchMode.regex:
        return RegExp(find, caseSensitive: _caseSensitive);
    }
  }

  String _applyPair(String input, RegExp pattern, String replace, void Function(int) onCount) {
    int count = 0;
    final out = input.replaceAllMapped(pattern, (match) {
      count++;
      if (_matchMode == _MatchMode.regex && replace.contains(r'$')) {
        return replace.replaceAllMapped(RegExp(r'\$(\d+)'), (g) {
          final idx = int.tryParse(g.group(1)!);
          if (idx != null && idx <= match.groupCount) return match.group(idx) ?? '';
          return g.group(0)!;
        });
      }
      return replace;
    });
    if (count > 0) onCount(count);
    return out;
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

  static String _snippetAround(String text, String replaced, RegExp firstPattern) {
    final m = firstPattern.firstMatch(text);
    final center = m?.start ?? 0;
    final start = (center - 24).clamp(0, text.length);
    final end = (center + 56).clamp(0, text.length);
    return text.substring(start, end).replaceAll('\n', ' ').replaceAll('\r', '');
  }

  bool _matchesScopeFilter(HttpRequest req) {
    if (_methodFilter != 'ALL' && req.method.name.toUpperCase() != _methodFilter) {
      return false;
    }
    final filter = _urlFilterCtrl.text.trim();
    if (filter.isEmpty) return true;
    final escaped = RegExp.escape(filter).replaceAll(r'\*', '.*');
    return RegExp(escaped, caseSensitive: false).hasMatch(req.requestUrl);
  }

  List<(RegExp, String, String)>? _buildCompiledPairs() {
    final active = _pairs.where((p) => p.findCtrl.text.isNotEmpty).toList();
    if (active.isEmpty) {
      FlutterToastr.show('Enter at least one Find value', context);
      return null;
    }
    final compiled = <(RegExp, String, String)>[];
    for (final p in active) {
      try {
        final reg = _compilePattern(p.findCtrl.text)!;
        compiled.add((reg, p.findCtrl.text, p.replaceCtrl.text));
      } catch (e) {
        FlutterToastr.show('Invalid pattern "${p.findCtrl.text}": $e', context);
        return null;
      }
    }
    return compiled;
  }

  Future<void> _previewMatches() async {
    final compiled = _buildCompiledPairs();
    if (compiled == null) return;

    setState(() {
      _busy = true;
      _summary = null;
      _previews = [];
    });

    try {
      final matches = <_MatchPreview>[];
      int totalOccurrences = 0;

      for (final req in widget.container.source) {
        if (!_matchesScopeFilter(req)) continue;
        int reqCount = 0;
        final snippets = <_DiffSnippet>[];

        void checkField(String label, String original) {
          String current = original;
          int fieldHits = 0;
          RegExp? firstHitPattern;
          for (final (reg, _, rep) in compiled) {
            final next = _applyPair(current, reg, rep, (c) {
              fieldHits += c;
              firstHitPattern ??= reg;
            });
            current = next;
          }
          if (fieldHits > 0) {
            reqCount += fieldHits;
            if (snippets.length < 4 && firstHitPattern != null) {
              snippets.add(_DiffSnippet(
                field: label,
                before: _snippetAround(original, current, firstHitPattern!),
                after: _snippetAround(current, original, RegExp(RegExp.escape(compiled.first.$3.isNotEmpty ? compiled.first.$3 : ' '))),
              ));
            }
          }
        }

        if (_includeUrl) {
          checkField('URL', req.requestUrl);
        }
        if (_includeHeaders) {
          final hdrStr = req.headers.getHeaders().entries.map((e) => '${e.key}: ${e.value.join(', ')}').join('\n');
          if (hdrStr.isNotEmpty) checkField('Req Header', hdrStr);
          final resHdr = req.response?.headers.getHeaders().entries.map((e) => '${e.key}: ${e.value.join(', ')}').join('\n') ?? '';
          if (resHdr.isNotEmpty) checkField('Res Header', resHdr);
        }
        if (_includeRequestBody && _isTextEditable(req)) {
          checkField('Req Body', req.bodyAsString);
        }
        if (_includeResponseBody && req.response != null && _isTextEditable(req.response!)) {
          checkField('Res Body', req.response!.bodyAsString);
        }

        if (reqCount > 0) {
          totalOccurrences += reqCount;
          matches.add(_MatchPreview(request: req, count: reqCount, snippets: snippets));
        }
      }

      if (mounted) {
        setState(() {
          _previews = matches;
          _summary = 'Found $totalOccurrences match(es) in ${matches.length} request(s). Uncheck any request to skip it.';
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _executeReplace() async {
    final compiled = _buildCompiledPairs();
    if (compiled == null) return;

    final targets = _previews.isNotEmpty
        ? _previews.where((p) => p.selected).map((p) => p.request).toList()
        : widget.container.source.where(_matchesScopeFilter).toList();

    if (targets.isEmpty) {
      FlutterToastr.show('No requests selected to replace', context);
      return;
    }

    setState(() {
      _busy = true;
      _summary = null;
    });

    try {
      final snapshots = <_RequestSnapshot>[];
      final modified = <HttpRequest>[];
      int totalHits = 0;

      for (final req in targets) {
        final snap = _RequestSnapshot(req);
        int reqHits = 0;

        String runAll(String input) {
          String cur = input;
          for (final (reg, _, rep) in compiled) {
            cur = _applyPair(cur, reg, rep, (c) => reqHits += c);
          }
          return cur;
        }

        if (_includeUrl) {
          final orig = req.requestUrl;
          final next = runAll(orig);
          if (next != orig) {
            req.uri = next;
            try {
              req.hostAndPort = HostAndPort.of(next);
            } catch (_) {}
          }
        }

        if (_includeHeaders) {
          void replaceHeaders(HttpHeaders headers) {
            final map = Map<String, List<String>>.from(headers.getHeaders());
            final rebuilt = HttpHeaders();
            bool changed = false;
            map.forEach((k, vals) {
              final nk = runAll(k);
              final nvs = vals.map(runAll).toList();
              if (nk != k || !_listEquals(vals, nvs)) changed = true;
              for (final nv in nvs) {
                rebuilt.add(nk, nv);
              }
            });
            if (changed) {
              headers.clear();
              headers.addAll(rebuilt);
            }
          }

          replaceHeaders(req.headers);
          if (req.response != null) replaceHeaders(req.response!.headers);
        }

        if (_includeRequestBody && _isTextEditable(req)) {
          final orig = req.bodyAsString;
          final next = runAll(orig);
          if (next != orig) {
            req.body = utf8.encode(next);
            req.headers.remove(HttpHeaders.CONTENT_ENCODING);
            req.headers.remove('Transfer-Encoding');
            req.headers.contentLength = req.body!.length;
            req.packageSize = req.body!.length;
          }
        }

        final res = req.response;
        if (_includeResponseBody && res != null && _isTextEditable(res)) {
          final orig = res.bodyAsString;
          final next = runAll(orig);
          if (next != orig) {
            res.body = utf8.encode(next);
            res.headers.remove(HttpHeaders.CONTENT_ENCODING);
            res.headers.remove('Transfer-Encoding');
            res.headers.contentLength = res.body!.length;
            res.packageSize = res.body!.length;
          }
        }

        if (reqHits > 0) {
          totalHits += reqHits;
          snapshots.add(snap);
          modified.add(req);
        }
      }

      if (modified.isNotEmpty) {
        await TrafficDb.instance.upsertRequestsBatch(modified);
      }

      if (_addRewriteRule) {
        final manager = await RequestRewriteManager.instance;
        manager.enabled = true;
        final urlPattern = _urlFilterCtrl.text.trim().isNotEmpty ? _urlFilterCtrl.text.trim() : '.*';
        final ruleMethod = _methodFilter == 'ALL' ? null : HttpMethod.valueOf(_methodFilter);
        final useRegex = _matchMode != _MatchMode.literal;

        for (final (_, rawFind, rep) in compiled) {
          final effectiveKey = _matchMode == _MatchMode.wholeWord ? '\\b${RegExp.escape(rawFind)}\\b' : rawFind;
          if (_includeRequestBody) {
            final r = RequestRewriteRule(
              enabled: true,
              name: 'Replace Pro Req: $rawFind',
              url: urlPattern,
              type: RuleType.requestUpdate,
              method: ruleMethod,
            );
            final item = RewriteItem(RewriteType.updateBody, true)
              ..key = effectiveKey
              ..value = rep
              ..useRegex = useRegex;
            await manager.addRule(r, [item]);
          }
          if (_includeResponseBody) {
            final r = RequestRewriteRule(
              enabled: true,
              name: 'Replace Pro Res: $rawFind',
              url: urlPattern,
              type: RuleType.responseUpdate,
              method: ruleMethod,
            );
            final item = RewriteItem(RewriteType.updateBody, true)
              ..key = effectiveKey
              ..value = rep
              ..useRegex = useRegex;
            await manager.addRule(r, [item]);
          }
          if (_includeHeaders) {
            for (final rt in [RuleType.requestUpdate, RuleType.responseUpdate]) {
              final r = RequestRewriteRule(
                enabled: true,
                name: 'Replace Pro Header: $rawFind',
                url: urlPattern,
                type: rt,
                method: ruleMethod,
              );
              final item = RewriteItem(RewriteType.updateHeader, true)
                ..key = effectiveKey
                ..value = rep
                ..useRegex = useRegex;
              await manager.addRule(r, [item]);
            }
          }
        }
        await manager.flushRequestRewriteConfig();
      }

      MobileApp.requestStateKey.currentState?.refreshAfterReplace();

      if (mounted) {
        setState(() {
          if (snapshots.isNotEmpty) _lastUndoSnapshots = snapshots;
          _previews = [];
          _summary =
              'Replaced $totalHits occurrence(s) across ${modified.length} request(s) (${compiled.length} pair(s))${_addRewriteRule ? ' + Rewrite rules added' : ''}.';
        });
        FlutterToastr.show(_summary!, context, duration: 3);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _summary = 'Error: $e');
        FlutterToastr.show('Error: $e', context);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _undoLastReplace() async {
    if (_lastUndoSnapshots.isEmpty) return;
    setState(() => _busy = true);
    try {
      final restored = <HttpRequest>[];
      for (final snap in _lastUndoSnapshots) {
        snap.restore();
        restored.add(snap.request);
      }
      await TrafficDb.instance.upsertRequestsBatch(restored);
      MobileApp.requestStateKey.currentState?.refreshAfterReplace();
      if (mounted) {
        final count = restored.length;
        setState(() {
          _lastUndoSnapshots = [];
          _summary = 'Undid last replace — restored $count request(s) in memory and DB.';
        });
        FlutterToastr.show('Restored $count request(s)', context);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  static bool _listEquals(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final selectedCount = _previews.where((p) => p.selected).length;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Find & Replace Pro', style: TextStyle(fontSize: 16)),
        centerTitle: true,
        actions: [
          IconButton(
            tooltip: 'Save Preset',
            icon: const Icon(Icons.bookmark_add_outlined),
            onPressed: _promptSavePreset,
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 36),
        children: [
          // Undo banner if previous replace exists
          if (_lastUndoSnapshots.isNotEmpty)
            Card(
              color: Colors.amber.withValues(alpha: 0.16),
              elevation: 0,
              margin: const EdgeInsets.only(bottom: 10),
              child: ListTile(
                dense: true,
                leading: const Icon(Icons.undo, color: Colors.amber),
                title: Text('Undo last replace (${_lastUndoSnapshots.length} requests)'),
                trailing: TextButton(
                  onPressed: _busy ? null : _undoLastReplace,
                  child: const Text('UNDO'),
                ),
              ),
            ),

          // Saved Presets strip
          if (_presets.isNotEmpty) ...[
            Text('Saved Presets', style: theme.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: _presets
                    .map((preset) => Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: InputChip(
                            label: Text(preset.name, style: const TextStyle(fontSize: 12)),
                            avatar: const Icon(Icons.auto_awesome, size: 14),
                            onPressed: () => _applyPreset(preset),
                            onDeleted: () {
                              setState(() => _presets.remove(preset));
                              _savePresets();
                            },
                          ),
                        ))
                    .toList(),
              ),
            ),
            const SizedBox(height: 12),
          ],

          // Multi-pair editor card
          Card(
            elevation: 0,
            shape: RoundedRectangleBorder(
              side: BorderSide(color: theme.dividerColor.withValues(alpha: 0.45)),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.find_replace, size: 18),
                      const SizedBox(width: 6),
                      Text(
                        'Replace Pairs (${_pairs.length})',
                        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                      ),
                      const Spacer(),
                      TextButton.icon(
                        onPressed: () => setState(() => _pairs.add(_ReplacePair())),
                        icon: const Icon(Icons.add, size: 16),
                        label: const Text('Add Pair', style: TextStyle(fontSize: 12)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  for (int i = 0; i < _pairs.length; i++) ...[
                    if (i > 0) const Divider(height: 18),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Column(
                            children: [
                              TextField(
                                controller: _pairs[i].findCtrl,
                                decoration: InputDecoration(
                                  isDense: true,
                                  labelText: 'Find #${i + 1}',
                                  hintText: 'old value / pattern',
                                  border: const OutlineInputBorder(),
                                ),
                                minLines: 1,
                                maxLines: 2,
                              ),
                              const SizedBox(height: 8),
                              TextField(
                                controller: _pairs[i].replaceCtrl,
                                decoration: InputDecoration(
                                  isDense: true,
                                  labelText: 'Replace with #${i + 1}',
                                  hintText: 'new value (supports \$1..\$9 in regex)',
                                  border: const OutlineInputBorder(),
                                ),
                                minLines: 1,
                                maxLines: 2,
                              ),
                            ],
                          ),
                        ),
                        Column(
                          children: [
                            IconButton(
                              tooltip: 'Swap Find ↔ Replace',
                              icon: const Icon(Icons.swap_vert, size: 20),
                              onPressed: () {
                                final tmp = _pairs[i].findCtrl.text;
                                _pairs[i].findCtrl.text = _pairs[i].replaceCtrl.text;
                                _pairs[i].replaceCtrl.text = tmp;
                              },
                            ),
                            if (_pairs.length > 1)
                              IconButton(
                                tooltip: 'Remove Pair',
                                icon: Icon(Icons.delete_outline, size: 18, color: Colors.red.shade400),
                                onPressed: () {
                                  setState(() {
                                    final removed = _pairs.removeAt(i);
                                    removed.dispose();
                                  });
                                },
                              ),
                          ],
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),

          const SizedBox(height: 10),

          // Match Mode & Filter Scope Card
          Card(
            elevation: 0,
            shape: RoundedRectangleBorder(
              side: BorderSide(color: theme.dividerColor.withValues(alpha: 0.45)),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Match Mode', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      ChoiceChip(
                        label: const Text('Literal'),
                        selected: _matchMode == _MatchMode.literal,
                        onSelected: (_) => setState(() => _matchMode = _MatchMode.literal),
                      ),
                      ChoiceChip(
                        label: const Text('Regex'),
                        selected: _matchMode == _MatchMode.regex,
                        onSelected: (_) => setState(() => _matchMode = _MatchMode.regex),
                      ),
                      ChoiceChip(
                        label: const Text('Whole Word'),
                        selected: _matchMode == _MatchMode.wholeWord,
                        onSelected: (_) => setState(() => _matchMode = _MatchMode.wholeWord),
                      ),
                      FilterChip(
                        label: const Text('Case Sensitive'),
                        selected: _caseSensitive,
                        onSelected: (v) => setState(() => _caseSensitive = v),
                      ),
                    ],
                  ),
                  const Divider(height: 20),
                  const Text('Target Scope', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      FilterChip(
                        label: const Text('URL'),
                        selected: _includeUrl,
                        onSelected: (v) => setState(() => _includeUrl = v),
                      ),
                      FilterChip(
                        label: const Text('Headers'),
                        selected: _includeHeaders,
                        onSelected: (v) => setState(() => _includeHeaders = v),
                      ),
                      FilterChip(
                        label: const Text('Req Body'),
                        selected: _includeRequestBody,
                        onSelected: (v) => setState(() => _includeRequestBody = v),
                      ),
                      FilterChip(
                        label: const Text('Res Body'),
                        selected: _includeResponseBody,
                        onSelected: (v) => setState(() => _includeResponseBody = v),
                      ),
                    ],
                  ),
                  const Divider(height: 20),
                  Row(
                    children: [
                      Expanded(
                        flex: 3,
                        child: TextField(
                          controller: _urlFilterCtrl,
                          decoration: const InputDecoration(
                            isDense: true,
                            labelText: 'Filter URL/Host (optional)',
                            hintText: '*api.example.com*',
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 2,
                        child: DropdownButtonFormField<String>(
                          initialValue: _methodFilter,
                          decoration: const InputDecoration(
                            isDense: true,
                            labelText: 'Method',
                            border: OutlineInputBorder(),
                          ),
                          items: _methods.map((m) => DropdownMenuItem(value: m, child: Text(m, style: const TextStyle(fontSize: 12)))).toList(),
                          onChanged: (v) => setState(() => _methodFilter = v ?? 'ALL'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Auto-apply to future traffic', style: TextStyle(fontSize: 13)),
                    subtitle: const Text('Adds Rewrite rules for all pairs (respects URL & Method filter)', style: TextStyle(fontSize: 11)),
                    value: _addRewriteRule,
                    onChanged: (v) => setState(() => _addRewriteRule = v),
                  ),
                ],
              ),
            ),
          ),

          if (_summary != null) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: theme.colorScheme.primaryContainer.withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(_summary!, style: const TextStyle(fontSize: 12.5)),
            ),
          ],

          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _busy ? null : _previewMatches,
                  icon: const Icon(Icons.preview),
                  label: const Text('Preview Diff'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton.icon(
                  onPressed: _busy ? null : _executeReplace,
                  icon: _busy
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                        )
                      : const Icon(Icons.done_all),
                  label: Text(_previews.isNotEmpty ? 'Replace ($selectedCount)' : 'Replace All'),
                ),
              ),
            ],
          ),

          // Live Diff Preview List
          if (_previews.isNotEmpty) ...[
            const SizedBox(height: 14),
            Row(
              children: [
                Text(
                  'Matched Requests (${_previews.length})',
                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                ),
                const Spacer(),
                TextButton(
                  onPressed: () {
                    final selectAll = selectedCount < _previews.length;
                    setState(() {
                      for (final p in _previews) {
                        p.selected = selectAll;
                      }
                    });
                  },
                  child: Text(selectedCount < _previews.length ? 'Select All' : 'Clear All', style: const TextStyle(fontSize: 12)),
                ),
              ],
            ),
            for (final preview in _previews.take(100))
              Card(
                elevation: 0,
                margin: const EdgeInsets.only(bottom: 6),
                shape: RoundedRectangleBorder(
                  side: BorderSide(color: theme.dividerColor.withValues(alpha: 0.35)),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: ExpansionTile(
                  leading: Checkbox(
                    value: preview.selected,
                    onChanged: (v) => setState(() => preview.selected = v ?? false),
                  ),
                  title: Text(
                    '${preview.request.method.name} ${preview.request.path.isNotEmpty ? preview.request.path : '/'}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text(
                    '${preview.request.hostAndPort?.host ?? ''} · ${preview.count} hit(s)',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11),
                  ),
                  children: preview.snippets
                      .map((s) => Container(
                            width: double.infinity,
                            margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(s.field, style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700)),
                                const SizedBox(height: 2),
                                Text('- ${s.before}',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(fontSize: 11, fontFamily: 'monospace', color: Colors.red.shade700)),
                                Text('+ ${s.after}',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(fontSize: 11, fontFamily: 'monospace', color: Colors.green.shade700)),
                              ],
                            ),
                          ))
                      .toList(),
                ),
              ),
          ],
        ],
      ),
    );
  }
}
