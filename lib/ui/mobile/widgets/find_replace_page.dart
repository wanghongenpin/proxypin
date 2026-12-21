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

import 'package:flutter/material.dart';
import 'package:flutter_toastr/flutter_toastr.dart';
import 'package:proxypin/network/components/global_replace.dart';
import 'package:proxypin/network/http/http.dart';
import 'package:proxypin/utils/listenable_list.dart';

/// Simple Live Find & Replace Pro:
/// Enter a value to find and a value to replace it with — replaces EVERYWHERE
/// by default on upcoming outgoing requests and incoming responses only.
/// Recorded/past traffic is never modified.
class FindReplacePage extends StatefulWidget {
  final ListenableList<HttpRequest>? container;

  const FindReplacePage({super.key, this.container});

  @override
  State<FindReplacePage> createState() => _FindReplacePageState();
}

class _FindReplacePageState extends State<FindReplacePage> {
  final _interceptor = GlobalReplaceInterceptor.instance;
  final _findCtrl = TextEditingController();
  final _replaceCtrl = TextEditingController();

  String? _editingId;
  ReplaceDirection _direction = ReplaceDirection.both;
  bool _inUrl = true;
  bool _inHeaders = true;
  bool _inBody = true;
  bool _caseSensitive = true;
  bool _useRegex = false;

  @override
  void initState() {
    super.initState();
    _interceptor.ensureLoaded();
  }

  @override
  void dispose() {
    _findCtrl.dispose();
    _replaceCtrl.dispose();
    super.dispose();
  }

  void _resetForm() {
    setState(() {
      _editingId = null;
      _findCtrl.clear();
      _replaceCtrl.clear();
      _direction = ReplaceDirection.both;
      _inUrl = true;
      _inHeaders = true;
      _inBody = true;
      _caseSensitive = true;
      _useRegex = false;
    });
  }

  void _loadRuleForEdit(GlobalReplaceRule rule) {
    setState(() {
      _editingId = rule.id;
      _findCtrl.text = rule.find;
      _replaceCtrl.text = rule.replace;
      _direction = rule.direction;
      _inUrl = rule.inUrl;
      _inHeaders = rule.inHeaders;
      _inBody = rule.inBody;
      _caseSensitive = rule.caseSensitive;
      _useRegex = rule.useRegex;
    });
  }

  Future<void> _saveRule() async {
    final find = _findCtrl.text;
    if (find.isEmpty) {
      FlutterToastr.show('Enter a value to replace', context);
      return;
    }
    if (!_inUrl && !_inHeaders && !_inBody) {
      FlutterToastr.show('Select at least one place (URL, Headers, or Body)', context);
      return;
    }
    if (_useRegex) {
      try {
        RegExp(find, caseSensitive: _caseSensitive);
      } catch (e) {
        FlutterToastr.show('Invalid regex: $e', context);
        return;
      }
    }

    final rule = GlobalReplaceRule(
      id: _editingId,
      find: find,
      replace: _replaceCtrl.text,
      enabled: true,
      direction: _direction,
      inUrl: _inUrl,
      inHeaders: _inHeaders,
      inBody: _inBody,
      caseSensitive: _caseSensitive,
      useRegex: _useRegex,
    );

    if (_editingId != null) {
      await _interceptor.updateRule(rule);
      if (mounted) FlutterToastr.show('Live rule updated', context);
    } else {
      await _interceptor.addRule(rule);
      if (mounted) FlutterToastr.show('Live rule added — active for new traffic', context);
    }
    if (!_interceptor.enabled) {
      await _interceptor.setEnabled(true);
    }
    _resetForm();
  }

  String _directionLabel(ReplaceDirection d) {
    switch (d) {
      case ReplaceDirection.both:
        return 'REQ & RES';
      case ReplaceDirection.request:
        return 'REQ ONLY';
      case ReplaceDirection.response:
        return 'RES ONLY';
    }
  }

  String _placesLabel(GlobalReplaceRule r) {
    if (r.inUrl && r.inHeaders && r.inBody) return 'EVERYWHERE';
    final parts = <String>[];
    if (r.inUrl) parts.add('URL');
    if (r.inHeaders) parts.add('HEADERS');
    if (r.inBody) parts.add('BODY');
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Find & Replace Pro', style: TextStyle(fontSize: 16)),
        centerTitle: true,
        actions: [
          ValueListenableBuilder<bool>(
            valueListenable: _interceptor.enabledNotifier,
            builder: (context, enabled, _) => Switch(
              value: enabled,
              onChanged: (v) => _interceptor.setEnabled(v),
            ),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 32),
        children: [
          // Clear info banner
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: theme.colorScheme.primaryContainer.withValues(alpha: 0.4),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                Icon(Icons.bolt, size: 18, color: theme.colorScheme.primary),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'Applies LIVE to upcoming outgoing requests & incoming responses only. Recorded traffic is untouched.',
                    style: TextStyle(fontSize: 11.5),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),

          // Simple input card
          Card(
            elevation: 0,
            shape: RoundedRectangleBorder(
              side: BorderSide(color: theme.dividerColor.withValues(alpha: 0.45)),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          children: [
                            TextField(
                              controller: _findCtrl,
                              decoration: const InputDecoration(
                                isDense: true,
                                labelText: 'Find',
                                hintText: 'Value to replace',
                                border: OutlineInputBorder(),
                                prefixIcon: Icon(Icons.search, size: 18),
                              ),
                              minLines: 1,
                              maxLines: 3,
                            ),
                            const SizedBox(height: 10),
                            TextField(
                              controller: _replaceCtrl,
                              decoration: const InputDecoration(
                                isDense: true,
                                labelText: 'Replace with',
                                hintText: 'New value (empty to remove)',
                                border: OutlineInputBorder(),
                                prefixIcon: Icon(Icons.find_replace, size: 18),
                              ),
                              minLines: 1,
                              maxLines: 3,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 4),
                      IconButton(
                        tooltip: 'Swap',
                        icon: const Icon(Icons.swap_vert),
                        onPressed: () {
                          final tmp = _findCtrl.text;
                          _findCtrl.text = _replaceCtrl.text;
                          _replaceCtrl.text = tmp;
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),

                  // Direction: Both (default) / Request only / Response only
                  SegmentedButton<ReplaceDirection>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: ReplaceDirection.both, label: Text('Both', style: TextStyle(fontSize: 12))),
                      ButtonSegment(value: ReplaceDirection.request, label: Text('Request', style: TextStyle(fontSize: 12))),
                      ButtonSegment(value: ReplaceDirection.response, label: Text('Response', style: TextStyle(fontSize: 12))),
                    ],
                    selected: {_direction},
                    onSelectionChanged: (s) => setState(() => _direction = s.first),
                  ),
                  const SizedBox(height: 10),

                  // Where (all selected by default = everywhere)
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      FilterChip(
                        label: const Text('URL', style: TextStyle(fontSize: 12)),
                        selected: _inUrl,
                        visualDensity: VisualDensity.compact,
                        onSelected: (v) => setState(() => _inUrl = v),
                      ),
                      FilterChip(
                        label: const Text('Headers', style: TextStyle(fontSize: 12)),
                        selected: _inHeaders,
                        visualDensity: VisualDensity.compact,
                        onSelected: (v) => setState(() => _inHeaders = v),
                      ),
                      FilterChip(
                        label: const Text('Body', style: TextStyle(fontSize: 12)),
                        selected: _inBody,
                        visualDensity: VisualDensity.compact,
                        onSelected: (v) => setState(() => _inBody = v),
                      ),
                      FilterChip(
                        label: const Text('Case', style: TextStyle(fontSize: 12)),
                        selected: _caseSensitive,
                        visualDensity: VisualDensity.compact,
                        onSelected: (v) => setState(() => _caseSensitive = v),
                      ),
                      FilterChip(
                        label: const Text('Regex', style: TextStyle(fontSize: 12)),
                        selected: _useRegex,
                        visualDensity: VisualDensity.compact,
                        onSelected: (v) => setState(() => _useRegex = v),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),

                  Row(
                    children: [
                      if (_editingId != null) ...[
                        OutlinedButton(
                          onPressed: _resetForm,
                          child: const Text('Cancel'),
                        ),
                        const SizedBox(width: 8),
                      ],
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: _saveRule,
                          icon: Icon(_editingId != null ? Icons.save : Icons.add),
                          label: Text(_editingId != null ? 'Save Changes' : 'Add Live Rule'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),

          const SizedBox(height: 16),

          // Active Live Rules List
          ValueListenableBuilder<List<GlobalReplaceRule>>(
            valueListenable: _interceptor.rulesNotifier,
            builder: (context, rules, _) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        'Live Rules (${rules.length})',
                        style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
                      ),
                      const Spacer(),
                      if (rules.isNotEmpty)
                        TextButton(
                          onPressed: () => _interceptor.clearAllRules(),
                          child: const Text('Clear All', style: TextStyle(fontSize: 12)),
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  if (rules.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 28),
                      child: Center(
                        child: Text(
                          'No live rules yet.\nAdd a Find → Replace value above to rewrite upcoming traffic automatically.',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 12.5, color: theme.colorScheme.onSurfaceVariant),
                        ),
                      ),
                    )
                  else
                    for (final rule in rules)
                      Card(
                        elevation: 0,
                        margin: const EdgeInsets.only(bottom: 8),
                        shape: RoundedRectangleBorder(
                          side: BorderSide(
                            color: rule.enabled
                                ? theme.colorScheme.primary.withValues(alpha: 0.45)
                                : theme.dividerColor.withValues(alpha: 0.35),
                          ),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: ListTile(
                          onTap: () => _loadRuleForEdit(rule),
                          title: Row(
                            children: [
                              Flexible(
                                child: Text(
                                  rule.find,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontFamily: 'monospace',
                                    color: Colors.red.shade600,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              const Padding(
                                padding: EdgeInsets.symmetric(horizontal: 6),
                                child: Icon(Icons.arrow_forward, size: 14),
                              ),
                              Flexible(
                                child: Text(
                                  rule.replace.isEmpty ? '(empty)' : rule.replace,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontFamily: 'monospace',
                                    color: Colors.green.shade700,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          subtitle: Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Wrap(
                              spacing: 6,
                              runSpacing: 2,
                              children: [
                                _badge(context, _directionLabel(rule.direction)),
                                _badge(context, _placesLabel(rule)),
                                if (rule.useRegex) _badge(context, 'REGEX'),
                                if (!rule.caseSensitive) _badge(context, 'i'),
                                if (rule.hitCount > 0) _badge(context, '${rule.hitCount} hits', highlight: true),
                              ],
                            ),
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Switch(
                                value: rule.enabled,
                                onChanged: (v) => _interceptor.toggleRule(rule.id, v),
                              ),
                              IconButton(
                                tooltip: 'Delete',
                                icon: Icon(Icons.delete_outline, size: 19, color: Colors.red.shade400),
                                onPressed: () => _interceptor.removeRule(rule.id),
                              ),
                            ],
                          ),
                        ),
                      ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _badge(BuildContext context, String text, {bool highlight = false}) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: BoxDecoration(
        color: highlight
            ? Colors.green.withValues(alpha: 0.16)
            : theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 9.5,
          fontWeight: FontWeight.w700,
          color: highlight ? Colors.green.shade700 : theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}
