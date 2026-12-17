import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proxypin/l10n/app_localizations.dart';
import 'package:proxypin/network/http/http.dart';
import 'package:proxypin/ui/component/model/search_model.dart';
import 'package:proxypin/ui/mobile/request/search.dart';
import 'package:proxypin/utils/flutter_compat.dart';

Widget buildSearchApp({ValueChanged<SearchModel>? onSearch, VoidCallback? onClearRecords}) {
  return MaterialApp(
    locale: const Locale('zh'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      appBar: AppBar(
        title: MobileSearch(onSearch: onSearch),
        actions: [
          IconButton(icon: const Icon(Icons.delete_outline), onPressed: onClearRecords),
          IconButton(icon: const Icon(Icons.more_vert), onPressed: () {}),
        ],
      ),
    ),
  );
}

void main() {
  testWidgets('clear keyword button only clears the keyword and refreshes search immediately', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    SearchModel? submitted;
    var clearRecordsCount = 0;
    await tester.pumpWidget(
      buildSearchApp(onSearch: (value) => submitted = value, onClearRecords: () => clearRecordsCount++),
    );
    await tester.pumpAndSettle();

    final state = tester.state<MobileSearchState>(find.byType(MobileSearch));
    state.searchModel.requestMethod = HttpMethod.post;
    expect(find.byIcon(Icons.clear), findsNothing);

    await tester.enterText(find.byType(TextFormField), 'example');
    await tester.pump();
    expect(find.byIcon(Icons.clear), findsOneWidget);
    final clearButton = find.ancestor(of: find.byIcon(Icons.clear), matching: find.byType(InkWell));
    expect(tester.getSize(clearButton).width, 32);
    final clearIcon = tester.widget<Icon>(find.byIcon(Icons.clear));
    final context = tester.element(find.byType(MobileSearch));
    expect(clearIcon.size, 14);
    expect(clearIcon.color, Theme.of(context).colorScheme.onSurfaceVariant.withValues(alpha: 0.7));

    await tester.tap(find.byIcon(Icons.clear));
    await tester.pump();

    final field = tester.widget<TextFormField>(find.byType(TextFormField));
    expect(field.controller!.text, isEmpty);
    expect(find.byIcon(Icons.clear), findsNothing);
    expect(submitted, same(state.searchModel));
    expect(submitted!.keyword, isEmpty);
    expect(submitted!.requestMethod, HttpMethod.post);
    expect(clearRecordsCount, 0);
    expect(tester.takeException(), isNull);

    await tester.pump(const Duration(milliseconds: 500));
  });
}
