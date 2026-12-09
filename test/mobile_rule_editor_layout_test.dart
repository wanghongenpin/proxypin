import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proxypin/l10n/app_localizations.dart';
import 'package:proxypin/network/components/manager/request_map_manager.dart';
import 'package:proxypin/network/components/manager/rewrite_rule.dart';
import 'package:proxypin/ui/mobile/setting/request_map.dart';
import 'package:proxypin/ui/mobile/setting/request_map/map_local.dart';
import 'package:proxypin/ui/mobile/setting/request_rewrite.dart';
import 'package:proxypin/ui/mobile/setting/rewrite/rewrite_update.dart';
import 'package:proxypin/ui/mobile/setting/rule_editor_layout.dart';

Widget _wrapApp(Widget home, {TextScaler textScaler = TextScaler.noScaling}) {
  return MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: const Locale('en'),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: textScaler),
      child: child!,
    ),
    home: home,
  );
}

void main() {
  testWidgets('short landscape viewport with open keyboard and large font does not overflow and keeps header focus', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(800, 340);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.view.resetViewInsets();
    });

    final controller = MobileRuleEditorController();
    addTearDown(controller.dispose);
    final urlController = TextEditingController(text: 'https://example.com/api/*');
    addTearDown(urlController.dispose);

    await tester.pumpWidget(
      _wrapApp(
        Scaffold(
          appBar: AppBar(title: const Text('Rule Edit')),
          body: MobileRuleEditorLayout(
            controller: controller,
            header: Column(
              children: [
                const SizedBox(height: 60, child: Text('Enable / Name')),
                TextFormField(key: const ValueKey('header-url'), controller: urlController),
                const SizedBox(height: 80, child: Text('Action')),
              ],
            ),
            body: const TextField(key: ValueKey('body-input'), expands: true, maxLines: null, minLines: null),
          ),
        ),
        textScaler: const TextScaler.linear(1.8),
      ),
    );
    await tester.pumpAndSettle();

    // Focus the URL header field
    await tester.tap(find.byKey(const ValueKey('header-url')));
    await tester.pump();

    // Simulate soft keyboard opening in landscape (leaving only ~134px body height)
    tester.view.viewInsets = const FakeViewPadding(bottom: 150);
    tester.binding.handleMetricsChanged();
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(FocusManager.instance.primaryFocus, isNotNull);
    expect(controller.lowerFocused.value, isFalse);
    expect(find.byType(SingleChildScrollView), findsOneWidget);
  });

  testWidgets('iOS hide-keyboard AppBar button unfocuses script editor and restores header; autoFocus gated on URL', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.view.resetViewInsets();
    });

    // 1) Blank new script rule: URL is empty, so header remains visible on entry
    await tester.pumpWidget(
      _wrapApp(
        MobileRequestMapEdit(
          rule: RequestMapRule(url: '', type: RequestMapType.script),
          item: RequestMapItem(script: 'async function onRequest(c, r) { return r; }'),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byIcon(Icons.keyboard_hide_outlined), findsNothing);
    expect(find.text('URL:'), findsOneWidget);

    // 2) Existing script rule with URL populated: autoFocus focuses script editor and shows hide-keyboard button
    await tester.pumpWidget(
      _wrapApp(
        MobileRequestMapEdit(
          key: const ValueKey('prefilled-script'),
          rule: RequestMapRule(url: 'https://example.com/*', type: RequestMapType.script),
          item: RequestMapItem(script: 'async function onRequest(c, r) { return r; }'),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byIcon(Icons.keyboard_hide_outlined), findsOneWidget);

    // Tapping the AppBar hide-keyboard button dismisses focus and restores header
    await tester.tap(find.byIcon(Icons.keyboard_hide_outlined));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byIcon(Icons.keyboard_hide_outlined), findsNothing);
    expect(find.text('URL:'), findsOneWidget);

    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('swiping TabBarView in Request Map unfocuses body and restores header', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(480, 800);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      _wrapApp(
        MobileRequestMapEdit(
          rule: RequestMapRule(url: 'https://example.com/*', type: RequestMapType.local),
          item: RequestMapItem(statusCode: 200, body: '{"a":1}'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // Focus the Body TextFormField -> header hides and hide-keyboard icon appears
    final bodyField = find.widgetWithText(TextFormField, '{"a":1}');
    await tester.tap(bodyField);
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.keyboard_hide_outlined), findsOneWidget);

    // Swipe right on TabBarView (drag starting from Type row inside Body tab -> switches to Response Header)
    final typeLabel = find.text('Type: ');
    await tester.fling(typeLabel, const Offset(360, 0), 1200);
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.keyboard_hide_outlined), findsNothing);
    expect(find.text('URL:'), findsOneWidget);
  });

  testWidgets('transient zero viewInsets does not steal focus, while sustained zero restores header', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.view.resetViewInsets();
    });

    final controller = MobileRuleEditorController();
    addTearDown(controller.dispose);
    int bodyBuildCount = 0;

    await tester.pumpWidget(
      _wrapApp(
        Scaffold(
          appBar: AppBar(actions: [MobileRuleEditorHideKeyboardButton(controller: controller)]),
          body: MobileRuleEditorLayout(
            controller: controller,
            header: const SizedBox(height: 120, child: Text('Rule Header')),
            body: Builder(
              builder: (context) {
                bodyBuildCount++;
                return const TextField(key: ValueKey('lower-input'));
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(bodyBuildCount, 1);

    // Focus lower input and open keyboard
    await tester.tap(find.byKey(const ValueKey('lower-input')));
    await tester.pump();
    tester.view.viewInsets = const FakeViewPadding(bottom: 260);
    tester.binding.handleMetricsChanged();
    await tester.pump();

    expect(controller.lowerFocused.value, isTrue);
    // Localized ValueListenableBuilder must NOT rebuild the lower body subtree on focus toggle
    expect(bodyBuildCount, 1);

    // Transient zero inset (e.g. rotation / IME switch) lasting 50ms -> must NOT steal focus
    tester.view.viewInsets = FakeViewPadding.zero;
    tester.binding.handleMetricsChanged();
    await tester.pump(const Duration(milliseconds: 50));
    tester.view.viewInsets = const FakeViewPadding(bottom: 260);
    tester.binding.handleMetricsChanged();
    await tester.pump(const Duration(milliseconds: 250));

    expect(controller.lowerFocused.value, isTrue);
    expect(FocusManager.instance.primaryFocus, isNotNull);

    // Genuine sustained dismissal (0 inset past debounce) -> unfocuses and restores header
    tester.view.viewInsets = FakeViewPadding.zero;
    tester.binding.handleMetricsChanged();
    await tester.pump(const Duration(milliseconds: 220));
    await tester.pump();

    expect(controller.lowerFocused.value, isFalse);
  });

  testWidgets('Request Map file-body branch scrolls cleanly on short viewports with long paths', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(420, 260);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      _wrapApp(
        Scaffold(
          body: MobileMapLocal(
            item: RequestMapItem(
              statusCode: 200,
              bodyType: ReplaceBodyType.file.name,
              bodyFile: '/storage/emulated/0/Download/${'very_long_directory_name/' * 12}response_payload.json',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(SingleChildScrollView), findsOneWidget);
    // Ensure the file-body branch itself scrolls cleanly without throwing vertical overflow
    await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -120));
    await tester.pumpAndSettle();
  });

  testWidgets('Redirect and RewriteUpdateEdit editors consistently hide header on lower focus', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(640, 800);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    // 1) Redirect editor inside RewriteRule
    await tester.pumpWidget(
      _wrapApp(
        RewriteRule(
          rule: RequestRewriteRule(url: 'https://example.com/*', type: RuleType.redirect),
          items: [
            RewriteItem(RewriteType.redirect, true, values: {'redirectUrl': 'https://target.example.com'}),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    final redirectField = find.widgetWithText(TextFormField, 'https://target.example.com');
    await tester.tap(redirectField);
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.keyboard_hide_outlined), findsOneWidget);

    await tester.tap(find.byIcon(Icons.keyboard_hide_outlined));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.keyboard_hide_outlined), findsNothing);

    // 2) RewriteUpdateEdit Test Data CodeForge editor
    await tester.pumpWidget(
      _wrapApp(
        RewriteUpdateEdit(
          ruleType: RuleType.responseUpdate,
          item: RewriteItem(RewriteType.updateBody, true, values: {'key': 'foo', 'value': 'bar'}),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(MobileRuleEditorLayout), findsOneWidget);

    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
}
