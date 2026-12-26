import 'package:flutter/material.dart';
import 'package:proxypin/l10n/app_localizations.dart';
import 'package:proxypin/network/components/host_filter.dart';
import 'package:proxypin/network/util/url_pattern.dart';

/// Shared dialog for adding/editing a filter entry.
///
/// Used by both desktop and mobile filter pages for domain rules, and by the
/// desktop API/URL filter tab with custom [labelText]/[hintText]/[compiler].
class DomainAddDialog extends StatelessWidget {
  final HostList hostList;
  final int? index;

  /// Input field label, defaults to [AppLocalizations.domain] (`Host`).
  final String? labelText;

  /// Input hint, defaults to `*.example.com`.
  final String? hintText;

  /// Convert a stored regex source back to the text shown in the editor.
  /// Defaults to turning `.*` back into `*`.
  final String Function(String pattern)? displayBuilder;

  /// Compile edited text into the stored [RegExp] when editing an existing
  /// entry. New entries always go through [HostList.add].
  final RegExp Function(String value)? compiler;

  const DomainAddDialog({
    super.key,
    required this.hostList,
    this.index,
    this.labelText,
    this.hintText,
    this.displayBuilder,
    this.compiler,
  });

  String _defaultDisplay(String pattern) => pattern.replaceAll(".*", "*");

  @override
  Widget build(BuildContext context) {
    AppLocalizations localizations = AppLocalizations.of(context)!;

    GlobalKey formKey = GlobalKey<FormState>();
    String? host = index == null ? null : (displayBuilder ?? _defaultDisplay)(hostList.list.elementAt(index!).pattern);
    return AlertDialog(
      scrollable: true,
      content: Padding(
        padding: const EdgeInsets.all(8.0),
        child: Form(
          key: formKey,
          child: Column(
            children: <Widget>[
              TextFormField(
                initialValue: host,
                decoration: InputDecoration(
                  labelText: labelText ?? localizations.domain,
                  hintText: hintText ?? '*.example.com',
                ),
                validator: (val) => val == null || val.trim().isEmpty ? localizations.cannotBeEmpty : null,
                onChanged: (val) => host = val,
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(child: Text(localizations.cancel), onPressed: () => Navigator.of(context).pop()),
        TextButton(
          child: Text(localizations.save),
          onPressed: () {
            if (!(formKey.currentState as FormState).validate()) {
              return;
            }
            try {
              if (index != null) {
                hostList.list[index!] = compiler?.call(host!.trim()) ?? UrlPattern.toHostRegExp(host!.trim());
              } else {
                hostList.add(host!.trim());
              }
            } catch (e) {
              ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
            }
            Navigator.of(context).pop(host);
          },
        ),
      ],
    );
  }
}
