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
import 'package:proxypin/native/root_capture.dart';
import 'package:proxypin/native/vpn.dart';
import 'package:proxypin/network/bin/server.dart';
import 'package:proxypin/ui/configuration.dart';
import 'package:proxypin/ui/launch/launch.dart';
import 'package:proxypin/utils/lang.dart';

/// Bottom sheet controller for Root-based transparent capture (no VPN).
class RootCaptureSheet extends StatefulWidget {
  final ProxyServer proxyServer;

  const RootCaptureSheet({super.key, required this.proxyServer});

  static Future<void> show(BuildContext context, ProxyServer proxyServer) {
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(14))),
      builder: (_) => RootCaptureSheet(proxyServer: proxyServer),
    );
  }

  @override
  State<RootCaptureSheet> createState() => _RootCaptureSheetState();
}

class _RootCaptureSheetState extends State<RootCaptureSheet> {
  bool _busy = false;
  bool _blockQuic = true;
  bool _blockIpv6 = true;
  bool _captureLan = false;
  bool _httpProxyFallback = false;
  bool _running = false;
  String? _statusMessage;
  String? _diagnostics;

  @override
  void initState() {
    super.initState();
    final cfg = AppConfiguration.current;
    if (cfg != null) {
      _blockQuic = cfg.rootBlockQuic;
      _blockIpv6 = cfg.rootBlockIpv6;
      _captureLan = cfg.rootCaptureLan;
      _httpProxyFallback = cfg.rootHttpProxyFallback;
    }
    _running = RootCapture.isActive.value;
    RootCapture.isRunning().then((val) {
      if (mounted) setState(() => _running = val);
    });
  }

  Future<void> _toggleCapture() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _statusMessage = null;
    });

    try {
      if (_running) {
        final res = await RootCapture.stop();
        widget.proxyServer.closeNonLoopbackConnections();
        SocketLaunch.startStatus.value = ValueWrap.of(Vpn.isVpnStarted);
        if (mounted) {
          setState(() {
            _running = false;
            _statusMessage = res.message;
          });
          FlutterToastr.show(res.message, context);
        }
      } else {
        // Ensure proxy server is listening on configured port before redirecting packets.
        if (!widget.proxyServer.isRunning) {
          try {
            await widget.proxyServer.start();
          } catch (e) {
            if (mounted) {
              setState(() => _statusMessage = 'Failed to start local proxy server: $e');
              FlutterToastr.show('Proxy start failed: $e', context);
            }
            return;
          }
        }
        // Stop VPN mode if active so VPN & Root capture never conflict.
        if (Vpn.isVpnStarted) {
          Vpn.stopVpn();
        }

        final res = await RootCapture.start(
          port: widget.proxyServer.port,
          configuration: widget.proxyServer.configuration,
          blockQuic: _blockQuic,
          blockIpv6: _blockIpv6,
          captureLan: _captureLan,
          enableSystemProxyFallback: _httpProxyFallback,
        );
        if (res.success) {
          AppConfiguration.current?.captureMode = 'root';
          SocketLaunch.startStatus.value = ValueWrap.of(true);
        }
        if (mounted) {
          setState(() {
            _running = res.success;
            _statusMessage = res.message;
          });
          FlutterToastr.show(res.message, context, duration: 3);
        }
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _cleanRules() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await RootCapture.cleanupStaleRules();
      widget.proxyServer.closeNonLoopbackConnections();
      if (!Vpn.isVpnStarted) {
        SocketLaunch.startStatus.value = ValueWrap.of(false);
      }
      if (mounted) {
        setState(() {
          _running = false;
          _statusMessage = 'Cleaned stale iptables rules & restored proxy settings.';
        });
        FlutterToastr.show('Rules cleaned', context);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _loadDiagnostics() async {
    setState(() => _busy = true);
    try {
      final info = await RootCapture.getDiagnostics();
      if (mounted) setState(() => _diagnostics = info);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.of(context).viewInsets.bottom + 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.security, color: _running ? Colors.green : theme.colorScheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Root Capture (No VPN)',
                    style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: _running ? Colors.green.withValues(alpha: 0.15) : theme.colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    _running ? 'ACTIVE' : 'STOPPED',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: _running ? Colors.green : theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Uses isolated iptables REDIRECT chains to port ${widget.proxyServer.port} with own-UID loop exclusion & LAN bypass. No VpnService required.',
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 12),
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: const Text('Block QUIC (UDP 443)'),
              subtitle: const Text('Force HTTP/3 apps to fall back to TCP HTTPS for full capture'),
              value: _blockQuic,
              onChanged: _running
                  ? null
                  : (v) {
                      setState(() => _blockQuic = v);
                      AppConfiguration.current?.rootBlockQuic = v;
                      AppConfiguration.current?.flushConfig();
                    },
            ),
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: const Text('Guard IPv6 Leaks'),
              subtitle: const Text('Block IPv6 port 80/443 so apps use captured IPv4 path'),
              value: _blockIpv6,
              onChanged: _running
                  ? null
                  : (v) {
                      setState(() => _blockIpv6 = v);
                      AppConfiguration.current?.rootBlockIpv6 = v;
                      AppConfiguration.current?.flushConfig();
                    },
            ),
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: const Text('Capture LAN / Localhost APIs'),
              subtitle: const Text('Also intercept 10.x / 172.16.x / 192.168.x intranet servers'),
              value: _captureLan,
              onChanged: _running
                  ? null
                  : (v) {
                      setState(() => _captureLan = v);
                      AppConfiguration.current?.rootCaptureLan = v;
                      AppConfiguration.current?.flushConfig();
                    },
            ),
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: const Text('Global http_proxy Fallback'),
              subtitle: const Text('Also set global proxy setting & restore on stop'),
              value: _httpProxyFallback,
              onChanged: _running
                  ? null
                  : (v) {
                      setState(() => _httpProxyFallback = v);
                      AppConfiguration.current?.rootHttpProxyFallback = v;
                      AppConfiguration.current?.flushConfig();
                    },
            ),
            if (_statusMessage != null) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.6),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(_statusMessage!, style: const TextStyle(fontSize: 12)),
              ),
            ],
            const SizedBox(height: 14),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: _running ? Colors.red.shade700 : Colors.green.shade700,
                padding: const EdgeInsets.symmetric(vertical: 12),
              ),
              onPressed: _busy ? null : _toggleCapture,
              icon: _busy
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : Icon(_running ? Icons.stop : Icons.play_arrow, color: Colors.white),
              label: Text(
                _running ? 'Stop Root Capture' : 'Start Root Capture',
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _busy ? null : _cleanRules,
                    icon: const Icon(Icons.cleaning_services_outlined, size: 18),
                    label: const Text('Clean Rules'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _busy ? null : _loadDiagnostics,
                    icon: const Icon(Icons.troubleshoot, size: 18),
                    label: const Text('Diagnostics'),
                  ),
                ),
              ],
            ),
            if (_diagnostics != null) ...[
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: theme.dividerColor.withValues(alpha: 0.4)),
                ),
                child: SelectableText(
                  _diagnostics!,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
