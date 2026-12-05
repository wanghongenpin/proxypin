import 'package:flutter/material.dart';
import 'package:proxypin/l10n/app_localizations.dart';
import 'package:proxypin/ui/mobile/widgets/smart_body_field.dart';

class MobileMapScript extends StatefulWidget {
  final String? script;
  final ValueChanged<bool>? onBodyFocusChanged;

  const MobileMapScript({super.key, this.script, this.onBodyFocusChanged});

  @override
  State<MobileMapScript> createState() => MobileMapScriptState();
}

class MobileMapScriptState extends State<MobileMapScript> {
  static String template = """
async function onRequest(context, request) {
  console.log(request.url);
  //use fetch API request
  // var result = await fetch('https://www.baidu.com/');
  var response = {
    statusCode: 200,
    body: 'Hello, world!',
    headers: {
      'Content-Type': 'text/plain',
      'X-My-Header': 'My-Value'
    }
  };
  return response;
}
  """;
  late SmartSyntaxController script;

  AppLocalizations get localizations => AppLocalizations.of(context)!;

  String getScriptCode() => script.text;

  @override
  void initState() {
    super.initState();
    script = SmartSyntaxController(text: widget.script ?? template, language: SmartBodyType.javascript);
  }

  @override
  void dispose() {
    script.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SmartBodyField(
      controller: script,
      bodyType: SmartBodyType.javascript,
      showTypeSelector: false,
      onFocusChanged: widget.onBodyFocusChanged,
    );
  }
}
