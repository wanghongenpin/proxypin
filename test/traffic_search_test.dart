import 'dart:io' show Directory, File;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proxypin/l10n/app_localizations.dart';
import 'package:proxypin/network/http/http.dart';
import 'package:proxypin/network/util/process_info.dart';
import 'package:proxypin/ui/component/model/search_model.dart';
import 'package:proxypin/ui/component/traffic_search.dart';
import 'package:proxypin/ui/configuration.dart';
import 'package:proxypin/ui/desktop/request/search.dart';
import 'package:proxypin/ui/mobile/request/search.dart';

class _Preferences extends Fake implements AppConfiguration {
  Map<String, dynamic>? saved;
  int writes = 0;

  bool _rememberSearch = false;

  @override
  bool get rememberSearch => _rememberSearch;

  @override
  set rememberSearch(bool value) {
    _rememberSearch = value;
    if (!value) saved = null;
  }

  @override
  SearchModel? get trafficSearch =>
      !rememberSearch || saved == null ? null : SearchModel.fromSearchPreferences(saved!);

  @override
  Future<void> saveTrafficSearch(SearchModel model) async {
    if (!rememberSearch) return;
    saved = model.toSearchPreferences();
    writes++;
  }
}

void main() {
  test('UI config completely disables search persistence unless remembering is enabled', () async {
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/ui_config.json');
    await file.writeAsString('{"trafficSearch":{"keyword":"secret"}}');
    final config = AppConfiguration.forFile(file);
    await config.initConfig();
    expect(config.trafficSearch, isNull);
    expect(config.rememberSearch, isFalse);
    expect(await file.readAsString(), isNot(contains('trafficSearch')));

    final search = SearchModel(r'^GET$')
      ..searchOptions = {Option.method, Option.requestHeader}
      ..caseSensitive.value = true
      ..isRegExp.value = true
      ..statusCodeFrom = 400;
    await config.saveTrafficSearch(search);
    expect(config.trafficSearch, isNull);
    expect(await file.readAsString(), isNot(contains('trafficSearch')));

    config.rememberSearch = true;
    await config.saveTrafficSearch(search);
    final reopened = AppConfiguration.forFile(file);
    await reopened.initConfig();
    expect(reopened.rememberSearch, isTrue);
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
    expect(config.rememberSearch, isTrue);

    reopened.rememberSearch = false;
    expect(reopened.trafficSearch, isNull);
    await reopened.flushConfig();
    final cleaned = AppConfiguration.forFile(file);
    await cleaned.initConfig();
    expect(cleaned.rememberSearch, isFalse);
    expect(cleaned.trafficSearch, isNull);
    expect(await file.readAsString(), isNot(contains('trafficSearch')));
  });

  test('new keyword searches only use URL scope', () {
    final model = SearchModel('GET');
    final request = HttpRequest(HttpMethod.get, 'https://example.test/');

    expect(model.searchOptions, {Option.url});
    expect(model.filter(request, null), isFalse);
  });

  test('unknown scope names are ignored without losing an explicitly empty scope', () {
    SearchModel read(List<String> names) => SearchModel.fromSearchPreferences({'options': names});
    expect(read(['method', 'future']).searchOptions, {Option.method});
    expect(read(['future']).searchOptions, {Option.url});
    expect(read([]).searchOptions, isEmpty);
  });

  test('client and application filters work together', () {
    final model = SearchModel()..clientSource = ClientSource.remote;
    HttpRequest request(String? remoteHost, {String? appId}) {
      final httpRequest = HttpRequest(HttpMethod.get, 'https://example.test/');
      httpRequest.remoteHost = remoteHost;
      if (appId != null) {
        httpRequest.processInfo = ProcessInfo(appId, appId, '', os: 'macos');
      }
      return httpRequest;
    }

    expect(model.isNotEmpty, isTrue);
    expect(model.filter(request('192.168.1.20'), null), isTrue);
    expect(model.filter(request('10.0.0.8'), null), isTrue);
    expect(model.filter(request('127.0.0.1'), null), isFalse);
    expect(model.filter(request('127.0.0.2'), null), isFalse);
    expect(model.filter(request('::1'), null), isFalse);
    expect(model.filter(request('::ffff:127.0.0.1'), null), isFalse);
    expect(model.filter(request('localhost'), null), isFalse);
    expect(model.filter(request(null), null), isFalse);

    model.clientHost = '192.168.1.20';
    expect(model.filter(request('192.168.1.20'), null), isTrue);
    expect(model.filter(request('10.0.0.8'), null), isFalse);

    model.clientHost = null;
    model.applicationId = 'chrome';
    expect(model.filter(request('127.0.0.1', appId: 'chrome'), null), isFalse);
    model.clientSource = ClientSource.all;
    expect(model.filter(request('127.0.0.1', appId: 'chrome'), null), isTrue);
    expect(model.filter(request('127.0.0.1'), null), isFalse);

    model.applicationId = SearchModel.unknownApplicationId;
    expect(model.filter(request('192.168.1.20'), null), isTrue);
    expect(model.filter(request('192.168.1.20', appId: 'chrome'), null), isFalse);

    final cloned = model.clone();
    expect(cloned.clientSource, ClientSource.all);
    expect(cloned.applicationId, SearchModel.unknownApplicationId);
    expect(cloned.toSearchPreferences().containsKey('applicationId'), isFalse);
    expect(cloned.toSearchPreferences().containsKey('clientSource'), isFalse);
  });

  testWidgets('a custom scope survives an empty query and subsequent typing', (tester) async {
    final config = _Preferences()..rememberSearch = true;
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
      final config = _Preferences()..rememberSearch = true;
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
      expect(applied.single.filter(HttpRequest(HttpMethod.get, 'https://example.test/GET'), null), isTrue);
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

    testWidgets('${mobile ? "Mobile" : "Desktop"} disabled memory starts clean and does not save', (tester) async {
      final config = _Preferences()..saved = SearchModel('GET').toSearchPreferences();
      final applied = <SearchModel>[];

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: mobile
                ? MobileSearch(config: config, onSearch: applied.add)
                : Search(config: config, onSearch: applied.add),
          ),
        ),
      );
      await tester.pumpAndSettle();

      late final TrafficSearchState<TrafficSearch> state;
      if (mobile) {
        state = tester.state<MobileSearchState>(find.byType(MobileSearch));
      } else {
        state = tester.state<SearchState>(find.byType(Search));
      }

      expect(find.text('GET'), findsNothing);
      expect(applied, isEmpty);
      expect(state.hasAppliedSearch, isFalse);

      await tester.tap(find.byType(EditableText));
      await tester.pump();
      await tester.enterText(find.byType(EditableText), 'GET');
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();

      expect(applied, hasLength(1));
      expect(applied.single.keyword, 'GET');
      expect(state.hasAppliedSearch, isTrue);
      expect(config.writes, 0);
    });
  }
}
