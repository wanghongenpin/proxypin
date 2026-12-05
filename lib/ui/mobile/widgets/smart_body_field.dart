import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_toastr/flutter_toastr.dart';
import 'package:proxypin/l10n/app_localizations.dart';
import 'package:proxypin/ui/component/form_body_editor.dart';
import 'package:proxypin/utils/lang.dart';
import 'package:proxypin/utils/multipart.dart';
import 'package:proxypin/utils/xml_formatter.dart';

/// أنواع الـ Body المدعومة في مربع الكتابة الموحّد.
enum SmartBodyType {
  none('None', null),
  json('JSON', 'application/json'),
  text('Text', 'text/plain'),
  xml('XML', 'application/xml'),
  yaml('YAML', 'application/yaml'),
  raw('Raw', null),
  formData('Form-data', 'multipart/form-data'),
  urlencoded('Urlencode', 'application/x-www-form-urlencoded'),
  file('File', 'application/octet-stream'),
  javascript('JS', 'application/javascript');

  final String label;
  final String? defaultMime;
  const SmartBodyType(this.label, this.defaultMime);
}

/// متحكّم نص أصلي (TextEditingController) يلوّن JSON / XML / YAML / JS وتطابقات البحث لحظياً
/// فوق `TextField` الأصلي في Flutter بدون أي تعليق أو مشاكل مع كيبورد أندرويد.
class SmartSyntaxController extends TextEditingController {
  SmartBodyType _language;
  String _searchQuery = '';
  bool _searchRegex = false;
  bool _searchCaseSensitive = false;

  static const int _maxHighlightLength = 80000;

  static final RegExp _jsonTokenRe = RegExp(
    r'("(?:\\.|[^"\\])*")\s*:|("(?:\\.|[^"\\])*")|\b(true|false|null)\b|(-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?)|([{}[\]:,])',
  );

  static final RegExp _xmlTokenRe = RegExp(
    r'(<!--[\s\S]*?-->)|(</?[\w:.-]+|/?>)|(\b[\w:.-]+)(?==)|("[^"]*"|' "'" r"[^']*')",
  );

  static final RegExp _yamlTokenRe = RegExp(
    r'(#[^\n]*)|(^[\t ]*[\w.-]+)(?=\s*:)|("(?:\\.|[^"\\])*"|' "'" r"[^']*')|\b(true|false|null)\b|\b(-?\d+(?:\.\d+)?)\b",
    multiLine: true,
  );

  static final RegExp _jsTokenRe = RegExp(
    r'(//[^\n]*|/\*[\s\S]*?\*/)|("(?:\\.|[^"\\])*"|' "'" r"(?:\\.|[^'\\])*'|`(?:\\.|[^`\\])*`)|\b(async|await|function|const|let|var|return|if|else|for|while|try|catch|finally|throw|new|typeof|true|false|null|undefined|class|import|export|from)\b|\b(-?\d+(?:\.\d+)?)\b",
  );

  SmartSyntaxController({super.text, SmartBodyType language = SmartBodyType.json}) : _language = language;

  SmartBodyType get language => _language;

  set language(SmartBodyType value) {
    if (_language == value) return;
    _language = value;
    notifyListeners();
  }

  void setSearch(String query, {bool isRegex = false, bool caseSensitive = false}) {
    if (_searchQuery == query && _searchRegex == isRegex && _searchCaseSensitive == caseSensitive) {
      return;
    }
    _searchQuery = query;
    _searchRegex = isRegex;
    _searchCaseSensitive = caseSensitive;
    notifyListeners();
  }

  int countMatches() {
    if (_searchQuery.isEmpty || text.isEmpty) return 0;
    final re = _buildSearchRegex();
    if (re == null) return 0;
    return re.allMatches(text).length;
  }

  RegExp? _buildSearchRegex() {
    if (_searchQuery.isEmpty) return null;
    try {
      return RegExp(
        _searchRegex ? _searchQuery : RegExp.escape(_searchQuery),
        caseSensitive: _searchCaseSensitive,
      );
    } catch (_) {
      return null;
    }
  }

  @override
  TextSpan buildTextSpan({required BuildContext context, TextStyle? style, required bool withComposing}) {
    final raw = text;
    if (raw.isEmpty || raw.length > _maxHighlightLength) {
      return TextSpan(style: style, text: raw);
    }

    final isDark = Theme.brightnessOf(context) == Brightness.dark;
    final searchRe = _buildSearchRegex();
    if (searchRe != null) {
      return _buildSearchHighlightedSpan(raw, style, searchRe, isDark);
    }

    final effectiveLang = _effectiveLanguage(raw);
    switch (effectiveLang) {
      case SmartBodyType.json:
        return _highlightJson(raw, style, isDark);
      case SmartBodyType.xml:
        return _highlightXml(raw, style, isDark);
      case SmartBodyType.yaml:
        return _highlightYaml(raw, style, isDark);
      case SmartBodyType.javascript:
        return _highlightJs(raw, style, isDark);
      default:
        return TextSpan(style: style, text: raw);
    }
  }

  SmartBodyType _effectiveLanguage(String raw) {
    if (_language == SmartBodyType.json ||
        _language == SmartBodyType.xml ||
        _language == SmartBodyType.yaml ||
        _language == SmartBodyType.javascript) {
      return _language;
    }
    if (_language == SmartBodyType.text) {
      final t = raw.trimLeft();
      if ((t.startsWith('{') && raw.trimRight().endsWith('}')) ||
          (t.startsWith('[') && raw.trimRight().endsWith(']'))) {
        return SmartBodyType.json;
      }
    }
    return _language;
  }

  TextSpan _buildSearchHighlightedSpan(String raw, TextStyle? baseStyle, RegExp re, bool isDark) {
    final matchBg = isDark ? const Color(0xFF7A5600) : const Color(0xFFFFE58F);
    final matchFg = isDark ? Colors.white : Colors.black;
    final spans = <TextSpan>[];
    int cursor = 0;
    for (final m in re.allMatches(raw)) {
      if (m.start == m.end) continue;
      if (m.start > cursor) {
        spans.add(TextSpan(text: raw.substring(cursor, m.start)));
      }
      spans.add(TextSpan(
        text: raw.substring(m.start, m.end),
        style: TextStyle(backgroundColor: matchBg, color: matchFg, fontWeight: FontWeight.w600),
      ));
      cursor = m.end;
    }
    if (cursor < raw.length) {
      spans.add(TextSpan(text: raw.substring(cursor)));
    }
    return TextSpan(style: baseStyle, children: spans);
  }

  TextSpan _highlightJson(String raw, TextStyle? baseStyle, bool isDark) {
    final keyCol = isDark ? const Color(0xFF79C0FF) : const Color(0xFF0550AE);
    final strCol = isDark ? const Color(0xFF7EE787) : const Color(0xFF116329);
    final numCol = isDark ? const Color(0xFFFFA657) : const Color(0xFF953800);
    final litCol = isDark ? const Color(0xFFD2A8FF) : const Color(0xFF8250DF);
    final puncCol = isDark ? const Color(0xFF8B949E) : const Color(0xFF57606A);

    final spans = <TextSpan>[];
    int cursor = 0;
    for (final m in _jsonTokenRe.allMatches(raw)) {
      if (m.start > cursor) {
        spans.add(TextSpan(text: raw.substring(cursor, m.start)));
      }
      if (m.group(1) != null) {
        final full = m.group(0)!;
        final colonIdx = full.lastIndexOf(':');
        spans.add(TextSpan(text: full.substring(0, colonIdx), style: TextStyle(color: keyCol)));
        spans.add(TextSpan(text: full.substring(colonIdx), style: TextStyle(color: puncCol)));
      } else if (m.group(2) != null) {
        spans.add(TextSpan(text: m.group(2), style: TextStyle(color: strCol)));
      } else if (m.group(3) != null) {
        spans.add(TextSpan(text: m.group(3), style: TextStyle(color: litCol, fontWeight: FontWeight.w600)));
      } else if (m.group(4) != null) {
        spans.add(TextSpan(text: m.group(4), style: TextStyle(color: numCol)));
      } else if (m.group(5) != null) {
        spans.add(TextSpan(text: m.group(5), style: TextStyle(color: puncCol)));
      }
      cursor = m.end;
    }
    if (cursor < raw.length) {
      spans.add(TextSpan(text: raw.substring(cursor)));
    }
    return TextSpan(style: baseStyle, children: spans);
  }

  TextSpan _highlightXml(String raw, TextStyle? baseStyle, bool isDark) {
    final commentCol = isDark ? const Color(0xFF6E7681) : const Color(0xFF6E7781);
    final tagCol = isDark ? const Color(0xFF7EE787) : const Color(0xFF116329);
    final attrCol = isDark ? const Color(0xFF79C0FF) : const Color(0xFF0550AE);
    final valCol = isDark ? const Color(0xFFFFA657) : const Color(0xFF953800);

    final spans = <TextSpan>[];
    int cursor = 0;
    for (final m in _xmlTokenRe.allMatches(raw)) {
      if (m.start > cursor) spans.add(TextSpan(text: raw.substring(cursor, m.start)));
      if (m.group(1) != null) {
        spans.add(TextSpan(text: m.group(1), style: TextStyle(color: commentCol, fontStyle: FontStyle.italic)));
      } else if (m.group(2) != null) {
        spans.add(TextSpan(text: m.group(2), style: TextStyle(color: tagCol, fontWeight: FontWeight.w600)));
      } else if (m.group(3) != null) {
        spans.add(TextSpan(text: m.group(3), style: TextStyle(color: attrCol)));
      } else if (m.group(4) != null) {
        spans.add(TextSpan(text: m.group(4), style: TextStyle(color: valCol)));
      }
      cursor = m.end;
    }
    if (cursor < raw.length) spans.add(TextSpan(text: raw.substring(cursor)));
    return TextSpan(style: baseStyle, children: spans);
  }

  TextSpan _highlightYaml(String raw, TextStyle? baseStyle, bool isDark) {
    final commentCol = isDark ? const Color(0xFF6E7681) : const Color(0xFF6E7781);
    final keyCol = isDark ? const Color(0xFF79C0FF) : const Color(0xFF0550AE);
    final strCol = isDark ? const Color(0xFF7EE787) : const Color(0xFF116329);
    final litCol = isDark ? const Color(0xFFD2A8FF) : const Color(0xFF8250DF);
    final numCol = isDark ? const Color(0xFFFFA657) : const Color(0xFF953800);

    final spans = <TextSpan>[];
    int cursor = 0;
    for (final m in _yamlTokenRe.allMatches(raw)) {
      if (m.start > cursor) spans.add(TextSpan(text: raw.substring(cursor, m.start)));
      if (m.group(1) != null) {
        spans.add(TextSpan(text: m.group(1), style: TextStyle(color: commentCol, fontStyle: FontStyle.italic)));
      } else if (m.group(2) != null) {
        spans.add(TextSpan(text: m.group(2), style: TextStyle(color: keyCol, fontWeight: FontWeight.w500)));
      } else if (m.group(3) != null) {
        spans.add(TextSpan(text: m.group(3), style: TextStyle(color: strCol)));
      } else if (m.group(4) != null) {
        spans.add(TextSpan(text: m.group(4), style: TextStyle(color: litCol, fontWeight: FontWeight.w600)));
      } else if (m.group(5) != null) {
        spans.add(TextSpan(text: m.group(5), style: TextStyle(color: numCol)));
      }
      cursor = m.end;
    }
    if (cursor < raw.length) spans.add(TextSpan(text: raw.substring(cursor)));
    return TextSpan(style: baseStyle, children: spans);
  }

  TextSpan _highlightJs(String raw, TextStyle? baseStyle, bool isDark) {
    final commentCol = isDark ? const Color(0xFF6E7681) : const Color(0xFF6E7781);
    final strCol = isDark ? const Color(0xFF7EE787) : const Color(0xFF116329);
    final kwCol = isDark ? const Color(0xFFD2A8FF) : const Color(0xFF8250DF);
    final numCol = isDark ? const Color(0xFFFFA657) : const Color(0xFF953800);

    final spans = <TextSpan>[];
    int cursor = 0;
    for (final m in _jsTokenRe.allMatches(raw)) {
      if (m.start > cursor) spans.add(TextSpan(text: raw.substring(cursor, m.start)));
      if (m.group(1) != null) {
        spans.add(TextSpan(text: m.group(1), style: TextStyle(color: commentCol, fontStyle: FontStyle.italic)));
      } else if (m.group(2) != null) {
        spans.add(TextSpan(text: m.group(2), style: TextStyle(color: strCol)));
      } else if (m.group(3) != null) {
        spans.add(TextSpan(text: m.group(3), style: TextStyle(color: kwCol, fontWeight: FontWeight.w600)));
      } else if (m.group(4) != null) {
        spans.add(TextSpan(text: m.group(4), style: TextStyle(color: numCol)));
      }
      cursor = m.end;
    }
    if (cursor < raw.length) spans.add(TextSpan(text: raw.substring(cursor)));
    return TextSpan(style: baseStyle, children: spans);
  }
}

/// مربع تحرير الـ Body الموحّد والمبني بالكامل على `TextField` الأصلي في Flutter:
/// - نفس هوية وألوان ProxyPin الأصلية 100%
/// - صفر تعليق مع كيبورد أندرويد + مقابض تحديد وقائمة Cut/Copy/Paste/Select All الأصلية
/// - أرقام أسطر متزامنة + تلوين JSON/XML/YAML/JS + زر Format + بحث داخلي + شريط رموز سريعة
class SmartBodyField extends StatefulWidget {
  final SmartSyntaxController controller;
  final SmartBodyType bodyType;
  final List<SmartBodyType> allowedTypes;
  final ValueChanged<SmartBodyType>? onBodyTypeChanged;
  final bool showTypeSelector;
  final bool showSymbolBar;
  final bool readOnly;
  final FormBody? formBody;
  final GlobalKey<FormBodyEditorState>? formEditorKey;
  final String? selectedFilePath;
  final int? selectedFileBytesLength;
  final ValueChanged<({String path, String name, Uint8List bytes})?>? onFileSelected;
  final List<Widget>? extraToolbarActions;
  final List<String>? customSymbols;
  final ValueChanged<bool>? onFocusChanged;

  const SmartBodyField({
    super.key,
    required this.controller,
    required this.bodyType,
    this.allowedTypes = const [
      SmartBodyType.none,
      SmartBodyType.json,
      SmartBodyType.text,
      SmartBodyType.xml,
      SmartBodyType.yaml,
      SmartBodyType.raw,
      SmartBodyType.formData,
      SmartBodyType.urlencoded,
      SmartBodyType.file,
    ],
    this.onBodyTypeChanged,
    this.showTypeSelector = true,
    this.showSymbolBar = true,
    this.readOnly = false,
    this.formBody,
    this.formEditorKey,
    this.selectedFilePath,
    this.selectedFileBytesLength,
    this.onFileSelected,
    this.extraToolbarActions,
    this.customSymbols,
    this.onFocusChanged,
  });

  @override
  State<SmartBodyField> createState() => _SmartBodyFieldState();
}

class _SmartBodyFieldState extends State<SmartBodyField> with WidgetsBindingObserver {
  final ScrollController _textScroll = ScrollController();
  final ScrollController _gutterScroll = ScrollController();
  final UndoHistoryController _undoController = UndoHistoryController();
  final TextEditingController _searchCtrl = TextEditingController();
  final FocusNode _focusNode = FocusNode();

  bool _lineWrap = true;
  bool _showSearch = false;
  int _matchCount = 0;
  bool _keyboardWasVisible = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.controller.language = widget.bodyType;
    _textScroll.addListener(_syncGutterScroll);
    _focusNode.addListener(_handleFocusChange);
  }

  void _handleFocusChange() {
    widget.onFocusChanged?.call(_focusNode.hasFocus);
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    final views = WidgetsBinding.instance.platformDispatcher.views;
    final bottomInset = views.isNotEmpty ? views.first.viewInsets.bottom : 0.0;
    if (bottomInset > 0) {
      _keyboardWasVisible = true;
    } else if (_keyboardWasVisible) {
      _keyboardWasVisible = false;
      if (_focusNode.hasFocus) {
        _focusNode.unfocus();
      }
    }
  }

  @override
  void didUpdateWidget(covariant SmartBodyField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.bodyType != widget.bodyType) {
      widget.controller.language = widget.bodyType;
    }
  }

  void _syncGutterScroll() {
    if (_gutterScroll.hasClients && _textScroll.hasClients) {
      final target = _textScroll.offset.clamp(0.0, _gutterScroll.position.maxScrollExtent);
      if ((_gutterScroll.offset - target).abs() > 0.5) {
        _gutterScroll.jumpTo(target);
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _focusNode.removeListener(_handleFocusChange);
    _focusNode.dispose();
    _textScroll.removeListener(_syncGutterScroll);
    _textScroll.dispose();
    _gutterScroll.dispose();
    _undoController.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _toggleFormat() {
    final raw = widget.controller.text;
    if (raw.trim().isEmpty) return;

    final type = widget.bodyType;
    if (type == SmartBodyType.json || _looksLikeJson(raw)) {
      try {
        final decoded = jsonDecode(raw);
        final pretty = const JsonEncoder.withIndent('  ').convert(decoded);
        widget.controller.text = raw.trim() == pretty.trim() ? jsonEncode(decoded) : pretty;
        return;
      } catch (_) {
        final fallback = JSON.pretty(raw);
        if (fallback != raw) widget.controller.text = fallback;
        return;
      }
    }

    if (type == SmartBodyType.xml || raw.trimLeft().startsWith('<')) {
      final formatted = XML.pretty(raw);
      if (formatted != raw) widget.controller.text = formatted;
      return;
    }

    FlutterToastr.show('Format supports JSON / XML', context);
  }

  bool _looksLikeJson(String s) {
    final t = s.trim();
    return (t.startsWith('{') && t.endsWith('}')) || (t.startsWith('[') && t.endsWith(']'));
  }

  void _insertSymbol(String symbol) {
    if (widget.readOnly) return;
    final ctrl = widget.controller;
    final sel = ctrl.selection;
    final text = ctrl.text;
    final start = sel.isValid ? sel.start : text.length;
    final end = sel.isValid ? sel.end : text.length;

    final nextText = text.replaceRange(start, end, symbol);
    ctrl.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: start + symbol.length),
    );
  }

  Future<void> _pasteAtCursor() async {
    if (widget.readOnly) return;
    final data = await Clipboard.getData('text/plain');
    if (data?.text == null || data!.text!.isEmpty) return;
    _insertSymbol(data.text!);
  }

  Future<void> _pickFile() async {
    final file = await FilePicker.pickFile();
    if (file == null) return;
    final bytes = await file.readAsBytes();
    if (!mounted) return;
    widget.onFileSelected?.call((path: file.path ?? file.name, name: file.name, bytes: bytes));
  }

  void _onSearchChanged(String q) {
    widget.controller.setSearch(q);
    setState(() => _matchCount = widget.controller.countMatches());
  }

  int _activeLineNumber(String text, TextSelection sel) {
    if (!sel.isValid || sel.baseOffset <= 0) return 1;
    final end = sel.baseOffset.clamp(0, text.length);
    int line = 1;
    for (int i = 0; i < end; i++) {
      if (text.codeUnitAt(i) == 0x0A) line++;
    }
    return line;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    final dividerCol = theme.dividerColor;
    final hintCol = theme.hintColor;
    final i18n = AppLocalizations.of(context);

    final isForm = widget.bodyType == SmartBodyType.formData || widget.bodyType == SmartBodyType.urlencoded;
    final isFile = widget.bodyType == SmartBodyType.file;
    final isNone = widget.bodyType == SmartBodyType.none;
    final isCode = !isForm && !isFile && !isNone;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // شريط الأدوات المدمج بهوية ProxyPin
        SizedBox(
          height: 36,
          child: Row(
            children: [
              if (widget.showTypeSelector) ...[
                const Text('Type:', style: TextStyle(fontSize: 12)),
                const SizedBox(width: 4),
                DropdownButtonHideUnderline(
                  child: DropdownButton<SmartBodyType>(
                    value: widget.allowedTypes.contains(widget.bodyType)
                        ? widget.bodyType
                        : widget.allowedTypes.first,
                    isDense: true,
                    icon: const Icon(Icons.arrow_drop_down, size: 17),
                    items: widget.allowedTypes
                        .map((t) => DropdownMenuItem<SmartBodyType>(
                              value: t,
                              child: Text(t.label, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500)),
                            ))
                        .toList(),
                    onChanged: widget.readOnly || widget.onBodyTypeChanged == null
                        ? null
                        : (val) {
                            if (val != null && val != widget.bodyType) {
                              widget.onBodyTypeChanged!(val);
                            }
                          },
                  ),
                ),
              ],
              const Spacer(),
              if (isForm && !widget.readOnly) ...[
                IconButton(
                  tooltip: 'Add Field',
                  iconSize: 17,
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.text_fields),
                  onPressed: () => widget.formEditorKey?.currentState?.addTextField(),
                ),
                if (widget.bodyType == SmartBodyType.formData)
                  IconButton(
                    tooltip: i18n?.selectFile ?? 'Select File',
                    iconSize: 17,
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.upload_file),
                    onPressed: () => widget.formEditorKey?.currentState?.addFiles(),
                  ),
              ],
              if (isCode) ...[
                if (!widget.readOnly)
                  IconButton(
                    tooltip: i18n?.format ?? 'Format',
                    iconSize: 17,
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                    visualDensity: VisualDensity.compact,
                    icon: Icon(Icons.auto_fix_high, color: primary),
                    onPressed: _toggleFormat,
                  ),
                IconButton(
                  tooltip: i18n?.wordWrap ?? 'Word Wrap',
                  iconSize: 17,
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                  visualDensity: VisualDensity.compact,
                  icon: Icon(Icons.wrap_text, color: _lineWrap ? primary : null),
                  onPressed: () => setState(() => _lineWrap = !_lineWrap),
                ),
                IconButton(
                  tooltip: i18n?.search ?? 'Search',
                  iconSize: 17,
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                  visualDensity: VisualDensity.compact,
                  icon: Icon(Icons.search, color: _showSearch ? primary : null),
                  onPressed: () {
                    setState(() {
                      _showSearch = !_showSearch;
                      if (!_showSearch) {
                        _searchCtrl.clear();
                        widget.controller.setSearch('');
                        _matchCount = 0;
                      }
                    });
                  },
                ),
                IconButton(
                  tooltip: i18n?.copy ?? 'Copy',
                  iconSize: 16,
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.copy),
                  onPressed: () {
                    final t = widget.controller.text;
                    if (t.isEmpty) return;
                    Clipboard.setData(ClipboardData(text: t));
                    if (i18n != null) FlutterToastr.show(i18n.copied, context);
                  },
                ),
              ],
              if (widget.extraToolbarActions != null) ...widget.extraToolbarActions!,
            ],
          ),
        ),
        if (isCode && _showSearch)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: SizedBox(
              height: 34,
              child: TextField(
                controller: _searchCtrl,
                autofocus: true,
                style: const TextStyle(fontSize: 12.5),
                onChanged: _onSearchChanged,
                decoration: InputDecoration(
                  isDense: true,
                  hintText: i18n?.search ?? 'Search in body...',
                  contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  border: const OutlineInputBorder(),
                  suffixIcon: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_searchCtrl.text.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(right: 4),
                          child: Text('$_matchCount', style: TextStyle(fontSize: 11.5, color: hintCol)),
                        ),
                      IconButton(
                        iconSize: 16,
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.close),
                        onPressed: () {
                          _searchCtrl.clear();
                          _onSearchChanged('');
                          setState(() => _showSearch = false);
                        },
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        const SizedBox(height: 2),
        Expanded(
          child: _buildArea(context, isNone, isForm, isFile, dividerCol, hintCol, primary, i18n),
        ),
      ],
    );
  }

  Widget _buildArea(
    BuildContext context,
    bool isNone,
    bool isForm,
    bool isFile,
    Color dividerCol,
    Color hintCol,
    Color primary,
    AppLocalizations? i18n,
  ) {
    if (isNone) {
      return Container(
        decoration: BoxDecoration(
          border: Border.all(color: dividerCol),
          borderRadius: BorderRadius.circular(4),
        ),
        alignment: Alignment.center,
        child: Text('This request has no body', style: TextStyle(color: hintCol, fontSize: 13)),
      );
    }

    if (isForm && widget.formBody != null) {
      return Container(
        decoration: BoxDecoration(
          border: Border.all(color: dividerCol),
          borderRadius: BorderRadius.circular(4),
        ),
        padding: const EdgeInsets.all(6),
        child: FormBodyEditor(
          key: widget.formEditorKey,
          form: widget.formBody!,
          allowFiles: widget.bodyType == SmartBodyType.formData,
        ),
      );
    }

    if (isFile) {
      final path = widget.selectedFilePath;
      final sizeBytes = widget.selectedFileBytesLength ??
          (path != null && File(path).existsSync() ? File(path).lengthSync() : null);
      return Container(
        decoration: BoxDecoration(
          border: Border.all(color: dividerCol),
          borderRadius: BorderRadius.circular(4),
        ),
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.insert_drive_file_outlined, size: 32, color: primary),
            const SizedBox(height: 8),
            Text(
              path != null && path.isNotEmpty ? path : 'No file selected',
              textAlign: TextAlign.center,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12.5, color: path != null ? null : hintCol),
            ),
            if (sizeBytes != null) ...[
              const SizedBox(height: 4),
              Text(_fmtBytes(sizeBytes), style: TextStyle(fontSize: 11.5, color: hintCol)),
            ],
            const SizedBox(height: 12),
            if (!widget.readOnly)
              Wrap(
                spacing: 10,
                children: [
                  FilledButton(
                    onPressed: _pickFile,
                    child: Text(i18n?.selectFile ?? 'Select File', style: const TextStyle(fontSize: 12.5)),
                  ),
                  if (path != null && path.isNotEmpty)
                    OutlinedButton(
                      onPressed: () => widget.onFileSelected?.call(null),
                      child: Text(i18n?.delete ?? 'Delete', style: const TextStyle(fontSize: 12.5)),
                    ),
                ],
              ),
          ],
        ),
      );
    }

    const codeStyle = TextStyle(fontFamily: 'monospace', fontSize: 13, height: 1.42);
    final symbols = widget.customSymbols ??
        (widget.bodyType == SmartBodyType.javascript
            ? const ['request.', 'response.', 'JSON.', '{', '}', '(', ')', ';']
            : widget.bodyType == SmartBodyType.xml
                ? const ['<', '>', '/', '=', '"', '?', '!']
                : const ['{', '}', '"', ':', ',', '[', ']']);

    return Directionality(
      textDirection: TextDirection.ltr,
      child: Container(
        decoration: BoxDecoration(
          border: Border.all(color: dividerCol),
          borderRadius: BorderRadius.circular(5),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // عمود أرقام الأسطر المتزامن مع التمرير وتمييز السطر الحالي
                  ValueListenableBuilder<TextEditingValue>(
                    valueListenable: widget.controller,
                    builder: (_, val, __) {
                      final lineCount = '\n'.allMatches(val.text).length + 1;
                      final activeLine = _activeLineNumber(val.text, val.selection);
                      final gutterWidth = lineCount >= 1000 ? 42.0 : (lineCount >= 100 ? 34.0 : 28.0);
                      return Container(
                        width: gutterWidth,
                        decoration: BoxDecoration(
                          color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: 0.28),
                          border: Border(right: BorderSide(color: dividerCol, width: 0.6)),
                        ),
                        child: IgnorePointer(
                          child: ListView.builder(
                            controller: _gutterScroll,
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            itemCount: lineCount,
                            itemExtent: 13 * 1.42,
                            itemBuilder: (_, idx) {
                              final num = idx + 1;
                              final isActive = num == activeLine;
                              return Align(
                                alignment: Alignment.centerRight,
                                child: Padding(
                                  padding: const EdgeInsets.only(right: 5),
                                  child: Text(
                                    '$num',
                                    style: TextStyle(
                                      fontFamily: 'monospace',
                                      fontSize: 11,
                                      height: 1.42,
                                      fontWeight: isActive ? FontWeight.w700 : FontWeight.w400,
                                      color: isActive ? primary : hintCol.withValues(alpha: 0.75),
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      );
                    },
                  ),
                  // حقل Flutter الأصلي TextField — 100% استجابة فورية وقائمة Cut/Copy/Paste الأصلية
                  Expanded(
                    child: _lineWrap
                        ? _buildNativeTextField(codeStyle)
                        : SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: SizedBox(
                              width: 1400,
                              child: _buildNativeTextField(codeStyle),
                            ),
                          ),
                  ),
                ],
              ),
            ),
            if (widget.showSymbolBar && !widget.readOnly)
              Container(
                height: 34,
                padding: const EdgeInsets.symmetric(horizontal: 6),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: 0.32),
                  border: Border(top: BorderSide(color: dividerCol, width: 0.6)),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: symbols.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 4),
                        itemBuilder: (_, idx) {
                          final sym = symbols[idx];
                          return Center(
                            child: InkWell(
                              canRequestFocus: false,
                              borderRadius: BorderRadius.circular(4),
                              onTap: () => _insertSymbol(sym),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                decoration: BoxDecoration(
                                  color: Theme.of(context).colorScheme.surface,
                                  border: Border.all(color: dividerCol, width: 0.7),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text(
                                  sym,
                                  style: const TextStyle(
                                    fontFamily: 'monospace',
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                    const SizedBox(width: 6),
                    InkWell(
                      canRequestFocus: false,
                      borderRadius: BorderRadius.circular(4),
                      onTap: () => _undoController.undo(),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                        child: Icon(Icons.undo_rounded, size: 17, color: hintCol),
                      ),
                    ),
                    InkWell(
                      canRequestFocus: false,
                      borderRadius: BorderRadius.circular(4),
                      onTap: _pasteAtCursor,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                        child: Icon(Icons.content_paste_rounded, size: 16, color: hintCol),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildNativeTextField(TextStyle codeStyle) {
    return TextField(
      controller: widget.controller,
      focusNode: _focusNode,
      undoController: _undoController,
      scrollController: _textScroll,
      scrollPhysics: const ClampingScrollPhysics(),
      readOnly: widget.readOnly,
      magnifierConfiguration: TextMagnifierConfiguration.disabled,
      maxLines: null,
      expands: true,
      textAlignVertical: TextAlignVertical.top,
      keyboardType: TextInputType.multiline,
      autocorrect: false,
      enableSuggestions: false,
      style: codeStyle,
      decoration: const InputDecoration(
        isDense: true,
        border: InputBorder.none,
        contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      ),
    );
  }

  String _fmtBytes(int b) {
    if (b < 1024) return '$b B';
    if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(1)} KB';
    return '${(b / (1024 * 1024)).toStringAsFixed(2)} MB';
  }
}
