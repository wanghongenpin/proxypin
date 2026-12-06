import 'dart:io' show Directory, File;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proxypin/l10n/app_localizations.dart';
import 'package:proxypin/network/http/http.dart';
import 'package:proxypin/ui/component/model/search_model.dart';
import 'package:proxypin/ui/configuration.dart';
import 'package:proxypin/ui/desktop/request/search.dart';
import 'package:proxypin/ui/mobile/request/search.dart';

class _Preferences extends Fake implements AppConfiguration {
  Map<String, dynamic>? saved;
  int writes = 0;

  @override
  SearchModel? get trafficSearch => saved == null ? null : SearchModel.fromSearchPreferences(saved!);

  @override
  Future<void> saveTrafficSearch(SearchModel model) async {
    saved = model.toSearchPreferences();
    writes++;
  }
}

void main() {
  test('UI config restores only keyword matching and keeps a cleared query empty', () async {
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/ui_config.json');
    await file.writeAsString('{}');
    final config = AppConfiguration.forFile(file);
    await config.initConfig();
    expect(config.trafficSearch, isNull);

    final search = SearchModel(r'^GET$')
      ..searchOptions = {Option.method, Option.requestHeader}
      ..caseSensitive.value = true
      ..isRegExp.value = true
      ..statusCodeFrom = 400;
    await config.saveTrafficSearch(search);
    final reopened = AppConfiguration.forFile(file);
    await reopened.initConfig();
    final restored = reopened.trafficSearch!;
    expect(restored.keyword, search.keyword);
    expect(restored.searchOptions, search.searchOptions);
    expect(restored.caseSensitive.value, isTrue);
    expect(restored.isRegExp.value, isTrue);
    expect(restored.statusCodeFrom, isNull);
    expect(restored.filter(HttpRequest(HttpMethod.get, 'https://example.test/'), null), isTrue);
    expect(restored.filter(HttpRequest(HttpMethod.post, 'https://example.test/GET'), null), isFalse);

    final pending = reopened.saveTrafficSearch(restored..keyword = 'another');
    await reopened.saveTrafficSearch(restored..keyword = '');
    await pending;
    await config.initConfig();
    expect(config.trafficSearch!.keyword, isEmpty);
    expect(config.trafficSearch!.searchOptions, search.searchOptions);
  });

  test('unknown scope names are ignored without losing an explicitly empty scope', () {
    SearchModel read(List<String> names) => SearchModel.fromSearchPreferences({'options': names});
    expect(read(['method', 'future']).searchOptions, {Option.method});
    expect(read(['future']).searchOptions, {Option.url});
    expect(read([]).searchOptions, isEmpty);
  });

  testWidgets('a custom scope survives an empty query and subsequent typing', (tester) async {
    final config = _Preferences();
    final applied = <SearchModel>[];
    Future<void> open() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: Search(config: config, onSearch: applied.add),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await open();
    final strings = AppLocalizations.of(tester.element(find.byType(Search)))!;
    await tester.tap(find.byIcon(Icons.search));
    await tester.pumpAndSettle();
    Finder scope(String label) => find.descendant(
      of: find.ancestor(of: find.text(label), matching: find.byType(Row)).first,
      matching: find.byType(Checkbox),
    );
    await tester.tap(scope('URL'));
    await tester.pump();
    await tester.tap(scope(strings.requestHeader));
    await tester.pump();
    await tester.ensureVisible(find.text(strings.confirm));
    await tester.pumpAndSettle();
    await tester.tap(find.text(strings.confirm));
    await tester.pumpAndSettle();
    expect(applied.last.searchOptions, {Option.requestHeader});

    await open();
    await tester.enterText(find.byType(EditableText), 'example');
    await tester.pump(const Duration(milliseconds: 500));
    expect(applied.last.searchOptions, {Option.requestHeader});
    expect(config.trafficSearch!.keyword, 'example');
  });

  for (final mobile in [false, true]) {
    testWidgets('${mobile ? "Mobile" : "Desktop"} restores and applies the live search only', (tester) async {
      final config = _Preferences();
      final applied = <SearchModel>[];
      Future<void> open(AppConfiguration? settings) async {
        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: Scaffold(
              body: mobile
                  ? MobileSearch(config: settings, onSearch: applied.add)
                  : Search(config: settings, onSearch: applied.add),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await open(config);
      await tester.enterText(find.byType(EditableText), 'GET');
      await tester.pump(const Duration(milliseconds: 500));
      expect(config.writes, 1);
      applied.clear();
      await open(null);
      expect(find.text('GET'), findsNothing);
      await tester.enterText(find.byType(EditableText), 'history');
      await tester.pump(const Duration(milliseconds: 500));
      applied.clear();
      await open(config);
      expect(find.text('GET'), findsOneWidget);
      expect(applied.single.filter(HttpRequest(HttpMethod.get, 'https://example.test/'), null), isTrue);
      expect(applied.single.filter(HttpRequest(HttpMethod.post, 'https://example.test/'), null), isFalse);
      expect(config.writes, 1);

      // Clear before the pending edit fires. It must not bring the query back.
      await tester.enterText(find.byType(EditableText), 'pending');
      await tester.pump();
      if (mobile) {
        await tester.tap(find.byIcon(Icons.clear));
      } else {
        await tester.enterText(find.byType(EditableText), '');
      }
      applied.clear();
      await open(config);
      expect(find.text('pending'), findsNothing);
      expect(config.trafficSearch!.keyword, isEmpty);
      expect(applied, isEmpty);
      expect(config.writes, 2);
    });
  }
}
