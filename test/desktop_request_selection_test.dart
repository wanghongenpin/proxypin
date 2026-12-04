import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proxypin/l10n/app_localizations.dart';
import 'package:proxypin/network/bin/configuration.dart';
import 'package:proxypin/network/bin/server.dart';
import 'package:proxypin/network/http/http.dart';
import 'package:proxypin/ui/component/multi_select_controller.dart';
import 'package:proxypin/ui/component/selection_action_bar.dart';
import 'package:proxypin/ui/content/panel.dart';
import 'package:proxypin/ui/desktop/request/list.dart';
import 'package:proxypin/ui/desktop/request/request.dart';
import 'package:proxypin/ui/desktop/request/request_sequence.dart';

Widget _buildRequestRow(HttpRequest request, MultiSelectController selectionController) {
  return MaterialApp(
    locale: const Locale('zh'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: RequestWidget(
        request,
        index: 1,
        proxyServer: ProxyServer(Configuration.fromJson(const {})),
        multiSelectController: selectionController,
        selectionHandlers: const RequestSelectionHandlers(),
      ),
    ),
  );
}

void main() {
  Future<void> pumpUntilFound(WidgetTester tester, Finder finder, {int count = 1}) async {
    for (var i = 0; i < 50 && finder.evaluate().length < count; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(finder, findsNWidgets(count));
  }

  testWidgets('long press does not enter desktop request multi-selection', (tester) async {
    final request = HttpRequest(HttpMethod.get, 'https://example.com/');
    final selectionController = MultiSelectController();

    await tester.pumpWidget(_buildRequestRow(request, selectionController));
    await pumpUntilFound(tester, find.byType(RequestWidget));

    await tester.longPress(find.byType(RequestWidget));
    await tester.pump();

    expect(selectionController.isSelectionMode, isFalse);
    expect(selectionController.selectedCount, 0);
    expect(find.byIcon(Icons.check_box_outlined), findsNothing);
  });

  testWidgets('closing desktop selection clears the selected row and detail', (tester) async {
    final request = HttpRequest(HttpMethod.get, 'https://example.com/');
    final panel = NetworkTabController();

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('zh'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: DesktopRequestListWidget(proxyServer: ProxyServer.current!, panel: panel, list: null),
    ));
    await pumpUntilFound(tester, find.byType(Tab), count: 2);
    await tester.pump();
    await tester.tap(find.byType(Tab).last);
    await pumpUntilFound(tester, find.byType(RequestSequence));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));

    final listState = tester.state<DesktopRequestListState>(find.byType(DesktopRequestListWidget));
    listState.container.add(request);
    listState.requestSequenceKey.currentState!.view.add(request);
    listState.requestSequenceKey.currentState!.sort(false);
    await pumpUntilFound(tester, find.byType(RequestWidget));
    listState.selectionController.enterSelectionMode();
    await pumpUntilFound(tester, find.byType(SelectionActionBar));
    await tester.tap(find.byType(RequestWidget));
    await tester.pump();
    expect(listState.selectionController.selectedCount, 1);
    expect(panel.request.get(), isNull);
    expect(
        tester
            .widget<Material>(find.descendant(of: find.byType(RequestWidget), matching: find.byType(Material)).first)
            .color,
        isNot(Colors.transparent));

    await tester.tap(find.descendant(of: find.byType(SelectionActionBar), matching: find.byIcon(Icons.close)));
    await tester.pump();

    expect(listState.selectionController.isSelectionMode, isFalse);
    expect(panel.request.get(), isNull);
    expect(
        tester
            .widget<Material>(find.descendant(of: find.byType(RequestWidget), matching: find.byType(Material)).first)
            .color,
        Colors.transparent);
  });
}
