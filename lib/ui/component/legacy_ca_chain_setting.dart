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

import 'package:flutter/material.dart';
import 'package:proxypin/l10n/app_localizations.dart';
import 'package:proxypin/network/bin/configuration.dart';
import 'package:proxypin/network/util/cert/emudhra.dart';

/// 入口中的当前值使用短名称，完整的 Auto 说明只放在展开后的菜单里。
String legacyCaChainDisplayName(AppLocalizations localizations, String id) {
  var chainId = EmudhraChains.normalize(id);
  if (chainId == EmudhraChains.auto) {
    return localizations.legacyCaChainAutoShort;
  }
  if (chainId == EmudhraChains.off) {
    return localizations.legacyCaChainOff;
  }
  var label = EmudhraChains.byId(chainId)?.label;
  const aaaSuffix = ' (Sectigo AAA)';
  if (label != null && label.endsWith(aaaSuffix)) {
    return '${label.substring(0, label.length - aaaSuffix.length)} · AAA';
  }
  return label ?? localizations.legacyCaChainOff;
}

/// eMudhra 兼容链选择入口；关闭、Auto 和固定链直接列在同一菜单中。
class LegacyCaChainSetting extends StatefulWidget {
  final Configuration configuration;
  final bool desktop;
  final Widget? leading;
  final TextStyle? titleStyle;

  const LegacyCaChainSetting({
    super.key,
    required this.configuration,
    this.desktop = false,
    this.leading,
    this.titleStyle,
  });

  @override
  State<LegacyCaChainSetting> createState() => _LegacyCaChainSettingState();
}

class _LegacyCaChainSettingState extends State<LegacyCaChainSetting> {
  Configuration get configuration => widget.configuration;

  Future<void> _apply(String chainId) async {
    configuration.emudhraChain = chainId;
    await configuration.flushConfig();
  }

  Widget _currentValue(AppLocalizations localizations, String chainId) {
    var color = widget.desktop ? Colors.grey.shade600 : Theme.of(context).hintColor;
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: widget.desktop ? 112 : 124),
      child: Text(
        legacyCaChainDisplayName(localizations, chainId),
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: widget.desktop ? 12 : 13, color: color),
      ),
    );
  }

  List<PopupMenuEntry<String>> _popupMenuItems(AppLocalizations localizations) => [
    PopupMenuItem<String>(
      key: const ValueKey('legacy-ca-chain-off'),
      value: EmudhraChains.off,
      height: 40,
      child: Text(localizations.legacyCaChainOff),
    ),
    PopupMenuItem<String>(
      key: const ValueKey('legacy-ca-chain-auto'),
      value: EmudhraChains.auto,
      height: 40,
      child: Text(localizations.legacyCaChainAuto),
    ),
    const PopupMenuDivider(height: 8),
    ...EmudhraChains.all.map(
      (chain) => PopupMenuItem<String>(
        key: ValueKey('legacy-ca-chain-${chain.id}'),
        value: chain.id,
        height: 40,
        child: Text(chain.label),
      ),
    ),
  ];

  List<Widget> _desktopMenuItems(AppLocalizations localizations, String chainId) {
    Widget item(String value, String label) {
      return MenuItemButton(
        key: ValueKey('legacy-ca-chain-$value'),
        onPressed: () => _apply(value),
        child: Padding(
          padding: const EdgeInsets.only(left: 10, right: 10),
          child: Row(
            children: [
              SizedBox(width: 18, child: chainId == value ? const Icon(Icons.check, size: 15) : null),
              Text(label, style: const TextStyle(fontSize: 13)),
            ],
          ),
        ),
      );
    }

    return [
      item(EmudhraChains.off, localizations.legacyCaChainOff),
      item(EmudhraChains.auto, localizations.legacyCaChainAuto),
      const Divider(thickness: 0.3, height: 8),
      ...EmudhraChains.all.map((chain) => item(chain.id, chain.label)),
    ];
  }

  @override
  Widget build(BuildContext context) {
    var localizations = AppLocalizations.of(context)!;
    return StreamBuilder<String>(
      stream: configuration.emudhraChainChanges,
      initialData: configuration.emudhraChain,
      builder: (context, snapshot) {
        var chainId = snapshot.data ?? EmudhraChains.off;
        var title = Text(
          'eMudhra',
          style: widget.titleStyle ?? (widget.desktop ? const TextStyle(fontSize: 14) : null),
        );

        if (widget.desktop) {
          return SubmenuButton(
            menuChildren: _desktopMenuItems(localizations, chainId),
            child: Padding(
              padding: const EdgeInsets.only(left: 10, right: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  title,
                  const SizedBox(width: 12),
                  _currentValue(localizations, chainId),
                ],
              ),
            ),
          );
        }

        return ListTile(
          contentPadding: widget.leading == null ? null : const EdgeInsets.symmetric(horizontal: 14),
          leading: widget.leading,
          title: title,
          trailing: PopupMenuButton<String>(
            padding: EdgeInsets.zero,
            initialValue: chainId,
            tooltip: localizations.legacyCaChainTitle,
            onSelected: _apply,
            itemBuilder: (context) => _popupMenuItems(localizations),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _currentValue(localizations, chainId),
                  Icon(Icons.arrow_drop_down, size: 18, color: Theme.of(context).hintColor),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
