import 'dart:async';

import 'package:code_forge/code_forge.dart';
import 'package:code_forge/code_forge/minimap.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proxypin/l10n/app_localizations.dart';
import 'package:proxypin/ui/component/code_forge/read_only_viewer.dart';
import 'package:proxypin/ui/component/search/search_controller.dart';
import 'package:proxypin/ui/component/theme_presets.dart';
import 'package:proxypin/ui/toolbox/text_editor.dart';
import 'package:re_highlight/languages/javascript.dart';
import 'package:re_highlight/styles/lightfair.dart';

const _source = 'const value = "preview";';

class _FoldedDocumentController extends CodeForgeController {
  StackTrace? readMiddleOfFold;

  @override
  String getLineText(int lineIndex) {
    if (lineIndex == 3500) readMiddleOfFold ??= StackTrace.current;
    return super.getLineText(lineIndex);
  }
}

MiniMapPainter _minimap(WidgetTester tester) {
  return tester
      .widgetList<CustomPaint>(find.descendant(of: find.byType(CodeForge), matching: find.byType(CustomPaint)))
      .map((paint) => paint.painter)
      .whereType<MiniMapPainter>()
      .single;
}

Color? _minimapKeyword(MiniMapPainter painter, {int line = 0}) {
  final span = painter.highlighter.getCachedLineSpan(line, _source);
  expect(span, isNotNull);
  Color? color;
  span!.visitChildren((token) {
    if (token is TextSpan && token.text == 'const') {
      color = token.style?.color;
      return false;
    }
    return true;
  });
  return color;
}

Widget _app(
  Widget child, {
  Brightness brightness = Brightness.dark,
  EditorColorScheme editor = EditorColorScheme.atomOne,
}) {
  return MaterialApp(
    locale: const Locale('en'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    theme: ThemeData(
      colorScheme: ThemePreset.rosePine.colorScheme(brightness),
      extensions: [ActiveThemePreset(ThemePreset.rosePine, editor)],
    ),
    themeAnimationDuration: Duration.zero,
    home: child,
  );
}

Future<void> _shortcut(WidgetTester tester, LogicalKeyboardKey key, {bool shift = false}) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyEvent(key);
  if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pump();
}

void main() {
  // Flutter and code_forge use the Linux target in these host widget tests.
  // Platforms.isMobile still reads dart:io, independently of this variant.
  testWidgets('text toolbox preserves editing state and undo/redo across palettes', (tester) async {
    tester.view.physicalSize = const Size(1000, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    Future<void> render(Brightness brightness, EditorColorScheme editor) => tester.pumpWidget(
      _app(
        const TextEditorPage(initialText: _source),
        brightness: brightness,
        editor: editor,
      ),
    );

    await render(Brightness.dark, EditorColorScheme.atomOne);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Plain Text'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('JavaScript').last);
    await tester.pump(const Duration(milliseconds: 300));
    final state = tester.state(find.byType(CodeForge));
    final controller = tester.widget<CodeForge>(find.byType(CodeForge)).controller!;
    final findController = tester.widget<CodeForge>(find.byType(CodeForge)).findController!;
    final darkKeyword = tester.widget<CodeForge>(find.byType(CodeForge)).editorTheme!['keyword']!.color;
    final darkMinimap = _minimap(tester);
    expect(_minimapKeyword(darkMinimap), darkKeyword);
    controller.focusNode!.requestFocus();
    await tester.pump();
    controller.selection = const TextSelection.collapsed(offset: _source.length);
    controller.insertAtCurrentCursor('\n// edited');
    await tester.pump();
    final edited = controller.text;
    final selection = controller.selection;

    await render(Brightness.light, EditorColorScheme.catppuccin);
    expect(tester.state(find.byType(CodeForge)), same(state));
    expect(tester.widget<CodeForge>(find.byType(CodeForge)).controller, same(controller));
    expect(tester.widget<CodeForge>(find.byType(CodeForge)).findController, same(findController));
    expect(controller.text, edited);
    expect(controller.selection, selection);
    expect(controller.focusNode!.hasFocus, isTrue);
    final lightKeyword = tester.widget<CodeForge>(find.byType(CodeForge)).editorTheme!['keyword']!.color;
    expect(lightKeyword, codeEditorTheme(tester.element(find.byType(CodeForge)))['keyword']!.color);
    expect(lightKeyword, isNot(darkKeyword));
    final lightMinimap = _minimap(tester);
    expect(lightMinimap.highlighter, isNot(same(darkMinimap.highlighter)));
    expect(_minimapKeyword(lightMinimap), lightKeyword);

    await _shortcut(tester, LogicalKeyboardKey.keyZ);
    expect(controller.text, _source);
    // Switch again while the edit lives in the redo stack.
    await render(Brightness.dark, EditorColorScheme.followTheme);
    expect(tester.state(find.byType(CodeForge)), same(state));
    expect(
      tester.widget<CodeForge>(find.byType(CodeForge)).editorTheme,
      codeEditorTheme(tester.element(find.byType(CodeForge))),
    );
    await _shortcut(tester, LogicalKeyboardKey.keyZ, shift: true);
    expect(controller.text, edited);
    await _shortcut(tester, LogicalKeyboardKey.keyZ);
    expect(controller.text, _source);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('minimap relayouts as edits add and remove lines', (tester) async {
    final controller = CodeForgeController()..text = _source;
    await tester.pumpWidget(
      _app(
        Scaffold(
          body: SizedBox(
            height: 180,
            child: CodeForge(
              controller: controller,
              language: langJavascript,
              autoFocus: false,
              editorTheme: lightfairTheme,
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();

    double paintedHeight() => tester
        .getSize(find.byWidgetPredicate((widget) => widget is CustomPaint && widget.painter is MiniMapPainter))
        .height;

    final lineHeight = _minimap(tester).lineHeight;
    expect(paintedHeight(), lineHeight);
    controller.selection = const TextSelection.collapsed(offset: _source.length);
    controller.insertAtCurrentCursor(List.filled(100, '\n$_source').join());
    await tester.pump();
    expect(paintedHeight(), 101 * lineHeight);
    expect(_minimap(tester).scrollCtrl.position.maxScrollExtent, greaterThan(0));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    expect(_minimapKeyword(_minimap(tester), line: 42), lightfairTheme['keyword']!.color);

    controller.text = _source;
    await tester.pump();
    expect(paintedHeight(), lineHeight);
    expect(_minimap(tester).scrollCtrl.position.maxScrollExtent, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('minimap tracks the editor scroll position and indicator after edits resize the document', (tester) async {
    final controller = CodeForgeController()..text = List.filled(180, _source).join('\n');
    final vertical = ScrollController();
    await tester.pumpWidget(
      _app(
        Scaffold(
          body: SizedBox(
            height: 180,
            child: CodeForge(
              controller: controller,
              verticalScrollController: vertical,
              language: langJavascript,
              lineWrap: false,
              autoFocus: false,
              editorTheme: lightfairTheme,
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    final minimap = _minimap(tester).scrollCtrl;
    final mapViewport = find.byWidgetPredicate(
      (widget) => widget is SingleChildScrollView && widget.controller == minimap,
    );
    final indicator = find.descendant(
      of: find.byType(CodeForge),
      matching: find.byWidgetPredicate((widget) => widget is GestureDetector && widget.onVerticalDragUpdate != null),
    );

    void expectSynchronized() {
      final editorPosition = vertical.position;
      final minimapPosition = minimap.position;
      final progress = editorPosition.pixels / editorPosition.maxScrollExtent;
      final height =
          minimapPosition.viewportDimension *
          editorPosition.viewportDimension /
          (editorPosition.maxScrollExtent + editorPosition.viewportDimension);
      expect(minimap.offset, closeTo(progress * minimapPosition.maxScrollExtent, 0.5));
      expect(tester.getSize(indicator).height, closeTo(height, 0.01));
      expect(
        tester.getTopLeft(indicator).dy - tester.getTopLeft(mapViewport).dy,
        closeTo(progress * (minimapPosition.viewportDimension - height), 0.01),
      );
    }

    vertical.jumpTo(1200);
    await tester.pump();
    expectSynchronized();

    controller.selection = TextSelection.collapsed(offset: controller.getLineStartOffset(74));
    final end = controller.text.length;
    controller.replaceRange(end, end, List.filled(100, '\n$_source').join(), preserveOldCursor: true);
    await tester.pump(const Duration(milliseconds: 30));
    await tester.pump();
    expect(vertical.offset, 1200);
    expectSynchronized();

    controller.text = List.filled(65, _source).join('\n');
    await tester.pump(const Duration(milliseconds: 30));
    await tester.pump();
    await tester.pump();
    expect(vertical.position.maxScrollExtent, lessThan(1200));
    expect(vertical.offset, vertical.position.maxScrollExtent);
    expectSynchronized();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    vertical.dispose();
    controller.dispose();
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('minimap highlights both sides of a fold without parsing hidden lines', (tester) async {
    const foldStart = 30;
    const foldEnd = 2200;
    final controller = CodeForgeController()
      ..text = List.filled(2500, _source).join('\n')
      ..foldings = {foldStart: FoldRange(foldStart, foldEnd)..isFolded = true};

    await tester.pumpWidget(
      _app(
        Scaffold(
          body: SizedBox(
            height: 180,
            child: CodeForge(
              controller: controller,
              language: langJavascript,
              lineWrap: false,
              enableFolding: false,
              editorTheme: lightfairTheme,
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    final minimap = _minimap(tester);
    expect(_minimapKeyword(minimap, line: foldStart), lightfairTheme['keyword']!.color);
    expect(_minimapKeyword(minimap, line: foldEnd + 1), lightfairTheme['keyword']!.color);
    expect(minimap.highlighter.hasCachedLineSpan(1100, _source), isFalse);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('editor and minimap skip hidden lines when both viewports span a large fold', (tester) async {
    const foldStart = 8;
    const foldEnd = 7000;
    final lines = List.filled(7200, _source);
    lines[foldStart] = 'function block() {';
    lines[foldEnd] = '}';
    final controller = _FoldedDocumentController()..text = lines.join('\n');

    await tester.pumpWidget(
      _app(
        Scaffold(
          body: SizedBox(
            height: 230,
            child: CodeForge(
              controller: controller,
              language: langJavascript,
              lineWrap: false,
              autoFocus: false,
              editorTheme: lightfairTheme,
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    controller.toggleFold(foldStart);
    expect(controller.foldings[foldStart]?.isFolded, isTrue);
    expect(controller.foldings[foldStart]?.endIndex, foldEnd);
    controller.readMiddleOfFold = null;
    await tester.pump();
    await tester.pump();

    final minimap = _minimap(tester);
    expect(controller.readMiddleOfFold, isNull);
    expect(_minimapKeyword(minimap, line: foldStart - 1), lightfairTheme['keyword']!.color);
    expect(_minimapKeyword(minimap, line: foldEnd + 1), lightfairTheme['keyword']!.color);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  test('highlighter cache pruning keeps distant editor and minimap viewports', () async {
    final highlighter = SyntaxHighlighter(language: langJavascript, editorTheme: lightfairTheme);
    addTearDown(highlighter.dispose);

    String emptyLine(int _) => '';
    await highlighter.preHighlightLines(15000, 15000, emptyLine, isMinimap: true);
    await highlighter.preHighlightLines(1000, 7000, emptyLine);
    expect(highlighter.hasCachedLineSpan(3500, ''), isTrue);

    await highlighter.preHighlightLines(8000, 8001, emptyLine);
    expect(highlighter.hasCachedLineSpan(3500, ''), isFalse);
    expect(highlighter.hasCachedLineSpan(8001, ''), isTrue);
    expect(highlighter.hasCachedLineSpan(15000, ''), isTrue);
  });

  testWidgets('minimap refreshes syntax beyond the editor viewport when only token colors change', (tester) async {
    final controller = CodeForgeController()..text = List.filled(300, _source).join('\n');
    final vertical = ScrollController();
    Future<void> render(Color keyword) => tester.pumpWidget(
      _app(
        Scaffold(
          body: SizedBox(
            height: 180,
            child: CodeForge(
              controller: controller,
              verticalScrollController: vertical,
              language: langJavascript,
              lineWrap: false,
              editorTheme: {
                ...lightfairTheme,
                'keyword': TextStyle(color: keyword),
              },
            ),
          ),
        ),
      ),
    );

    const minimapLine = 45;
    await render(Colors.red);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    final initial = _minimap(tester);
    expect(vertical.position.viewportDimension, 180);
    expect(initial.scrollCtrl.position.viewportDimension / initial.lineHeight, greaterThan(minimapLine));
    expect(_minimapKeyword(initial, line: minimapLine), Colors.red);

    await render(Colors.blue);
    await tester.pump();
    await tester.pump();
    final updated = _minimap(tester);
    expect(updated.highlighter, isNot(same(initial.highlighter)));
    expect(_minimapKeyword(updated, line: minimapLine), Colors.blue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
    vertical.dispose();
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('token color changes preserve horizontal offset away from the longest line', (tester) async {
    final controller = CodeForgeController()..text = ['// ${'w' * 500}', ...List.filled(350, _source)].join('\n');
    final horizontal = ScrollController();
    final vertical = ScrollController();
    Future<void> render(Color keyword) => tester.pumpWidget(
      _app(
        Scaffold(
          body: CodeForge(
            controller: controller,
            horizontalScrollController: horizontal,
            verticalScrollController: vertical,
            language: langJavascript,
            lineWrap: false,
            enableMinimap: false,
            editorTheme: {
              ...lightfairTheme,
              'keyword': TextStyle(color: keyword),
            },
          ),
        ),
      ),
    );

    await render(Colors.red);
    await tester.pump(const Duration(milliseconds: 300));
    final maxScrollExtent = horizontal.position.maxScrollExtent;
    expect(maxScrollExtent, greaterThan(600));
    vertical.jumpTo(2100);
    horizontal.jumpTo(600);
    await tester.pump(const Duration(milliseconds: 300));
    expect(horizontal.offset, 600);

    await render(Colors.blue);
    await tester.pump(const Duration(milliseconds: 300));
    expect(horizontal.position.maxScrollExtent, maxScrollExtent);
    expect(horizontal.offset, 600);
    expect(vertical.offset, 2100);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
    horizontal.dispose();
    vertical.dispose();
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('viewer preserves selection and scroll position while updating palette on the first frame', (
    tester,
  ) async {
    final search = SearchTextController();
    final text = List.filled(300, _source).join('\n');
    Future<void> render(Brightness brightness, EditorColorScheme editor) => tester.pumpWidget(
      _app(
        Scaffold(
          body: CodeForgeReadOnlyViewer(text: text, language: langJavascript, searchController: search),
        ),
        brightness: brightness,
        editor: editor,
      ),
    );

    await render(Brightness.dark, EditorColorScheme.atomOne);
    await tester.pump(const Duration(milliseconds: 300));
    final viewer = tester.state<CodeForgeReadOnlyViewerState>(find.byType(CodeForgeReadOnlyViewer));
    final controller = viewer.controller!;
    final scroll = viewer.scrollController;
    final state = tester.state(find.byType(CodeForge));
    final darkKeyword = tester.widget<CodeForge>(find.byType(CodeForge)).editorTheme!['keyword']!.color;
    controller.selection = const TextSelection(baseOffset: 6, extentOffset: 11);
    scroll.jumpTo(500);
    await tester.pump();

    await render(Brightness.light, EditorColorScheme.catppuccin);
    expect(tester.state(find.byType(CodeForge)), same(state));
    expect(viewer.controller, same(controller));
    expect(viewer.scrollController, same(scroll));
    expect(controller.selection, const TextSelection(baseOffset: 6, extentOffset: 11));
    expect(scroll.offset, 500);
    final lightKeyword = tester.widget<CodeForge>(find.byType(CodeForge)).editorTheme!['keyword']!.color;
    expect(lightKeyword, codeEditorTheme(tester.element(find.byType(CodeForge)))['keyword']!.color);
    expect(lightKeyword, isNot(darkKeyword));
    scroll.jumpTo(900);
    await tester.pump();
    await render(Brightness.dark, EditorColorScheme.followTheme);
    expect(scroll.offset, 900);
    scroll.jumpTo(1200);
    await tester.pump();
    expect(scroll.offset, 1200);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(() => scroll.addListener(() {}), throwsFlutterError);
    search.dispose();
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('viewer replaces and disposes controllers on wrap changes and sync/async document reloads', (
    tester,
  ) async {
    final search = SearchTextController();
    final text = List.filled(300, _source).join('\n');
    Future<void> render(FutureOr<String> content, {bool wrap = false, Map<String, TextStyle>? theme}) =>
        tester.pumpWidget(
          _app(
            Scaffold(
              body: CodeForgeReadOnlyViewer(
                text: content,
                language: langJavascript,
                searchController: search,
                lineWrap: wrap,
                editorTheme: theme,
              ),
            ),
          ),
        );

    await render(text);
    await tester.pump(const Duration(milliseconds: 300));
    final viewer = tester.state<CodeForgeReadOnlyViewerState>(find.byType(CodeForgeReadOnlyViewer));
    Future<void> expectReplacement(FutureOr<String> content, {bool wrap = false}) async {
      final oldScroll = viewer.scrollController;
      final oldController = viewer.controller!;
      final oldState = tester.state(find.byType(CodeForge));
      oldScroll.jumpTo(300);
      await tester.pump();
      await render(content, wrap: wrap);
      await tester.pump();
      expect(viewer.scrollController, isNot(same(oldScroll)));
      expect(oldScroll.hasClients, isFalse);
      expect(() => oldScroll.addListener(() {}), throwsFlutterError);
      if (content is String) {
        expect(viewer.controller, isNot(same(oldController)));
        expect(tester.state(find.byType(CodeForge)), isNot(same(oldState)));
        expect(viewer.scrollController.offset, 0);
        viewer.scrollController.jumpTo(600);
        await tester.pump();
        // Exercise the callback installed by the new renderer as well as scroll
        // listeners. Disposal of the old renderer must leave it usable.
        viewer.controller!.scrollToLine(100);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(viewer.scrollController.offset, greaterThan(600));
      }
      expect(tester.takeException(), isNull);
    }

    await expectReplacement(text, wrap: true);
    await expectReplacement(text);
    await expectReplacement('$text\n// replacement');
    final pending = Completer<String>();
    await expectReplacement(pending.future);
    expect(find.byType(CodeForge), findsNothing);
    pending.complete(text);
    await tester.pump();
    await tester.pump();
    expect(viewer.controller!.text, text);
    viewer.scrollController.jumpTo(500);
    await tester.pump();
    final scroll = viewer.scrollController;
    final state = tester.state(find.byType(CodeForge));
    await render(pending.future, theme: lightfairTheme);
    expect(viewer.scrollController, same(scroll));
    expect(tester.state(find.byType(CodeForge)), same(state));
    expect(tester.widget<CodeForge>(find.byType(CodeForge)).editorTheme, lightfairTheme);
    expect(scroll.offset, 500);
    scroll.jumpTo(800);
    await tester.pump();
    expect(scroll.offset, 800);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(() => scroll.addListener(() {}), throwsFlutterError);
    search.dispose();
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
}
