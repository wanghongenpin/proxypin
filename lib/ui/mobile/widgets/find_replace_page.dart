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
import 'package:proxypin/network/components/manager/request_rewrite_manager.dart';
import 'package:proxypin/network/components/manager/rewrite_rule.dart';
import 'package:proxypin/network/http/http.dart';
import 'package:proxypin/storage/traffic_db.dart';
import 'package:proxypin/ui/mobile/mobile.dart';
import 'package:proxypin/utils/listenable_list.dart';

/// Replace a value with another value across ALL captured requests (memory + SQLite DB),
/// with optional automatic global Rewrite rule creation for future requests.
class FindReplacePage extends StatefulWidget {
  final ListenableList<HttpRequest> container;

  const FindReplacePage({super.key, required this.container});

  @override
  State<FindReplacePage> createState() => _FindReplacePageState();
}

class _FindReplacePageState extends State<FindReplacePage> {
  final TextEditingController _findCtrl = TextEditingController();
  final TextEditingController _replaceCtrl = TextEditingController();

  bool _useRegex = false;
  bool _caseSensitive = true;
  bool _includeUrl = true;
  bool _includeHeaders = true;
  bool _includeRequestBody = true;
  bool _includeResponseBody = true;
  bool _addRewriteRule = false;
  bool _busy = false;
  String? _summary;

  @override
  void dispose() {
    _findCtrl.dispose();
    _replaceCtrl.dispose();
    super.dispose();
  }

  Future<void> _run({required bool dryRun}) async {
    final find = _findCtrl.text;
    final replace = _replaceCtrl.text;
    if (find.isEmpty) {
      FlutterToastr.show('Enter a value to find', context);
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

    setState(() {
      _busy = true;
      _summary = null;
    });

    try {
      final result = await TrafficDb.instance.replaceAcrossRequests(
        requests: widget.container.source,
        findValue: find,
        replaceValue: replace,
        useRegex: _useRegex,
        caseSensitive: _caseSensitive,
        includeUrl: _includeUrl,
        includeHeaders: _includeHeaders,
        includeRequestBody: _includeRequestBody,
        includeResponseBody: _includeResponseBody,
        dryRun: dryRun,
      );

      if (!dryRun) {
        if (_addRewriteRule) {
          final manager = await RequestRewriteManager.instance;
          manager.enabled = true;
          if (_includeRequestBody) {
            final reqRule = RequestRewriteRule(
              enabled: true,
              name: 'Global Replace: $find',
              url: '.*',
              type: RuleType.requestUpdate,
            );
            final item = RewriteItem(RewriteType.updateBody, true)
              ..key = find
              ..value = replace
              ..useRegex = _useRegex;
            await manager.addRule(reqRule, [item]);
          }
          if (_includeResponseBody) {
            final resRule = RequestRewriteRule(
              enabled: true,
              name: 'Global Replace: $find',
              url: '.*',
              type: RuleType.responseUpdate,
            );
            final item = RewriteItem(RewriteType.updateBody, true)
              ..key = find
              ..value = replace
              ..useRegex = _useRegex;
            await manager.addRule(resRule, [item]);
          }
          if (_includeHeaders) {
            final hdrReqRule = RequestRewriteRule(
              enabled: true,
              name: 'Global Header Replace: $find',
              url: '.*',
              type: RuleType.requestUpdate,
            );
            final hdrItem = RewriteItem(RewriteType.updateHeader, true)
              ..key = find
              ..value = replace
              ..useRegex = _useRegex;
            await manager.addRule(hdrReqRule, [hdrItem]);
            final hdrResRule = RequestRewriteRule(
              enabled: true,
              name: 'Global Response Header Replace: $find',
              url: '.*',
              type: RuleType.responseUpdate,
            );
            final hdrResItem = RewriteItem(RewriteType.updateHeader, true)
              ..key = find
              ..value = replace
              ..useRegex = _useRegex;
            await manager.addRule(hdrResRule, [hdrResItem]);
          }
          await manager.flushRequestRewriteConfig();
        }
        MobileApp.requestStateKey.currentState?.refreshAfterReplace();
      }

      if (mounted) {
        final text = dryRun
            ? 'Preview: ${result.totalReplacements} match(es) across ${result.matchedRequests} request(s).'
            : 'Replaced ${result.totalReplacements} occurrence(s) across ${result.matchedRequests} request(s) (${result.updatedDbRows} DB row(s) updated)${_addRewriteRule ? ' + Rewrite rule added' : ''}.';
        setState(() => _summary = text);
        FlutterToastr.show(text, context, duration: 3);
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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Find & Replace All Requests', style: TextStyle(fontSize: 16)),
        centerTitle: true,
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
        children: [
          Text(
            'Search and replace a value across all ${widget.container.source.length} stored requests in memory and SQLite DB.',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _findCtrl,
            decoration: const InputDecoration(
              labelText: 'Find value',
              hintText: 'e.g. old_token or api.old.com',
              border: OutlineInputBorder(),
              prefixIcon: Icon(Icons.search),
            ),
            maxLines: 3,
            minLines: 1,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _replaceCtrl,
            decoration: const InputDecoration(
              labelText: 'Replace with',
              hintText: 'e.g. new_token or api.new.com',
              border: OutlineInputBorder(),
              prefixIcon: Icon(Icons.find_replace),
            ),
            maxLines: 3,
            minLines: 1,
          ),
          const SizedBox(height: 12),
          Card(
            elevation: 0,
            shape: RoundedRectangleBorder(
              side: BorderSide(color: theme.dividerColor.withValues(alpha: 0.4)),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Column(
              children: [
                SwitchListTile(
                  dense: true,
                  title: const Text('Use Regular Expression'),
                  subtitle: const Text(r'Supports capture groups $1, $2 ... $9'),
                  value: _useRegex,
                  onChanged: (v) => setState(() => _useRegex = v),
                ),
                SwitchListTile(
                  dense: true,
                  title: const Text('Case Sensitive'),
                  value: _caseSensitive,
                  onChanged: (v) => setState(() => _caseSensitive = v),
                ),
                const Divider(height: 0.5),
                CheckboxListTile(
                  dense: true,
                  title: const Text('URL'),
                  value: _includeUrl,
                  onChanged: (v) => setState(() => _includeUrl = v ?? true),
                ),
                CheckboxListTile(
                  dense: true,
                  title: const Text('Headers (Request & Response)'),
                  value: _includeHeaders,
                  onChanged: (v) => setState(() => _includeHeaders = v ?? true),
                ),
                CheckboxListTile(
                  dense: true,
                  title: const Text('Request Body'),
                  value: _includeRequestBody,
                  onChanged: (v) => setState(() => _includeRequestBody = v ?? true),
                ),
                CheckboxListTile(
                  dense: true,
                  title: const Text('Response Body'),
                  value: _includeResponseBody,
                  onChanged: (v) => setState(() => _includeResponseBody = v ?? true),
                ),
                const Divider(height: 0.5),
                SwitchListTile(
                  dense: true,
                  title: const Text('Also apply to future requests'),
                  subtitle: const Text('Creates a global Request Rewrite rule automatically'),
                  value: _addRewriteRule,
                  onChanged: (v) => setState(() => _addRewriteRule = v),
                ),
              ],
            ),
          ),
          if (_summary != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: theme.colorScheme.primaryContainer.withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(_summary!, style: const TextStyle(fontSize: 13)),
            ),
          ],
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _busy ? null : () => _run(dryRun: true),
                  icon: const Icon(Icons.preview),
                  label: const Text('Preview'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton.icon(
                  onPressed: _busy ? null : () => _run(dryRun: false),
                  icon: _busy
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                        )
                      : const Icon(Icons.done_all),
                  label: const Text('Replace All'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
