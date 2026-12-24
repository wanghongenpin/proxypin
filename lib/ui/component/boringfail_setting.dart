import 'package:flutter/material.dart';
import 'package:proxypin/l10n/app_localizations.dart';
import 'package:proxypin/network/bin/configuration.dart';
import 'package:proxypin/network/util/crts.dart';

/// CVE-2026-114015 switch; off by default because it intentionally breaks
/// certificate validation for non-vulnerable clients.
class BoringfailSetting extends StatefulWidget {
  final Configuration configuration;
  final bool desktop;

  const BoringfailSetting({super.key, required this.configuration, this.desktop = false});

  @override
  State<BoringfailSetting> createState() => _BoringfailSettingState();
}

class _BoringfailSettingState extends State<BoringfailSetting> {
  Configuration get configuration => widget.configuration;

  Future<void> _set(bool value) async {
    if (configuration.boringfail == value) return;
    configuration.boringfail = value;
    CertificateManager.cleanCache();
    await configuration.flushConfig();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    var localizations = AppLocalizations.of(context)!;
    if (widget.desktop) {
      return MenuItemButton(
        key: const ValueKey('boringfail-setting'),
        onPressed: () {},
        child: Row(
          children: [
            Padding(
              padding: const EdgeInsets.only(left: 10, right: 5),
              child: Text(localizations.boringfail, style: const TextStyle(fontSize: 14)),
            ),
            Transform.scale(
              scale: 0.8,
              child: Switch(
                key: const ValueKey('boringfail-switch'),
                hoverColor: Colors.transparent,
                value: configuration.boringfail,
                onChanged: _set,
              ),
            ),
          ],
        ),
      );
    }

    return SwitchListTile(
      key: const ValueKey('boringfail-setting'),
      title: Text(localizations.boringfail),
      subtitle: Text(localizations.boringfailDescribe, style: const TextStyle(fontSize: 12)),
      value: configuration.boringfail,
      onChanged: _set,
    );
  }
}
