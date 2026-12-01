import 'dart:convert';

import 'package:aladin/data/local_files.dart';
import 'package:aladin/data/providers.dart';
import 'package:aladin/data/repository.dart';
import 'package:aladin/data/store.dart';
import 'package:aladin/models/enums.dart';
import 'package:aladin/ui/dashboard/quick_order_card.dart';
import 'package:aladin/ui/orders/pickup_sheet.dart';
import 'package:aladin/ui/orders/return_flow_screen.dart';
import 'package:aladin/ui/rugs/quick_finish_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Kaj bi ostalo na disku, če bi se aplikacija ta hip ugasnila.
MemoryFiles _killed(MemoryFiles files) {
  final copy = MemoryFiles();
  files.readAll('forms').forEach((id, j) => copy.write('forms', id, j));
  return copy;
}

void main() {
  late InMemoryStore store;
  late Repository repo;

  setUp(() async {
    store = InMemoryStore();
    repo = Repository(store);
    await repo.init();
    repo.setCurrentUser('u-marko');
  });

  Future<void> show(WidgetTester tester, MemoryFiles files, Widget w) async {
    tester.view.physicalSize = const Size(1200, 5000);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final fresh = Repository(store);
    await fresh.init();
    await tester.pumpWidget(
      ProviderScope(
        key: UniqueKey(), // nov zagon aplikacije
        overrides: [
          localFilesProvider.overrideWithValue(files),
          repositoryProvider.overrideWith((ref) => fresh),
        ],
        child: MaterialApp(home: Scaffold(body: w)),
      ),
    );
    await tester.pumpAndSettle();
  }

  const note = 'Obnovljen nedokončan vnos — preverite, preden potrdite.';

  testWidgets('mere preživijo ugasnjeno aplikacijo', (tester) async {
    final files = MemoryFiles();
    final rug =
        repo.state.items.firstWhere((i) => i.status == RugStatus.drying);
    await show(tester, files, QuickFinishSheet(item: rug));
    await tester.tap(find.text('Drugo'));
    await tester.pumpAndSettle();
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), '213');
    await tester.enterText(fields.at(1), '317');
    await tester.pump();

    final disk = _killed(files);
    await show(tester, disk, QuickFinishSheet(item: rug));

    expect(find.text('213'), findsOneWidget);
    expect(find.text('317'), findsOneWidget);
    expect(find.text(note), findsOneWidget);

    // Zaprt obrazec za sabo ne pusti ničesar.
    await show(tester, MemoryFiles(), const SizedBox());
    expect(disk.readAll('forms'), isEmpty);
  });

  testWidgets('star vnos se zavrže, če je kos medtem obračunal kdo drug',
      (tester) async {
    final files = MemoryFiles();
    final rug =
        repo.state.items.firstWhere((i) => i.status == RugStatus.drying);
    await show(tester, files, QuickFinishSheet(item: rug));
    await tester.tap(find.text('Drugo'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(0), '213');
    await tester.pump();
    final disk = _killed(files);

    repo.setMeasurements(
      rug.id,
      widthCm: 100,
      lengthCm: 100,
      rugType: repo.state.rugTypes.first,
    );
    await show(tester, disk, QuickFinishSheet(item: repo.state.item(rug.id)!));

    expect(find.text('213'), findsNothing);
    expect(find.text(note), findsNothing);
  });

  testWidgets('poskenirani kosi vračila preživijo', (tester) async {
    final files = MemoryFiles();
    final order = repo.state.orders.firstWhere(
      (o) => repo.state.itemsOf(o.id).every((i) => i.status == RugStatus.ready),
    );
    await show(tester, files, ReturnFlowScreen(orderId: order.id));
    await tester.tap(find.text('Označi vse'));
    await tester.pump();
    final n = repo.state.itemsOf(order.id).length;

    final disk = _killed(files);
    await show(tester, disk, ReturnFlowScreen(orderId: order.id));
    expect(find.text('$n/$n poskeniranih'), findsOneWidget);
  });

  testWidgets('doplačila ob prevzemu preživijo', (tester) async {
    final order = repo.createOrder(
      customer: repo.state.customers.first,
      location: OrderLocation.ljubljana,
      channel: OrderChannel.dropoff,
      handover: HandoverMode.customerCollects,
      itemCount: 1,
    );
    final files = MemoryFiles();
    await show(tester, files, PickupSheet(orderId: order.id));
    await tester.tap(find.textContaining('Vnos').first);
    await tester.pump();
    final saved = jsonEncode(files.readAll('forms').values.single['data']);
    expect(saved, contains('Vnos'));

    final disk = _killed(files);
    await show(tester, disk, PickupSheet(orderId: order.id));
    expect(find.text(note), findsOneWidget);
    expect(jsonEncode(disk.readAll('forms').values.single['data']), saved);
  });

  testWidgets('hiter vnos preživi, prazen ne pusti ničesar', (tester) async {
    Finder input(String label) => find.byWidgetPredicate(
          (w) => w is TextField && w.decoration?.labelText == label,
        );
    const card = SingleChildScrollView(child: QuickOrderCard());
    final files = MemoryFiles();
    await show(tester, files, card);
    expect(files.readAll('forms'), isEmpty);
    await tester.enterText(input('Telefon'), '031 222 333');
    await tester.pump();
    await tester.enterText(input('Ime nove stranke'), 'Miha Erzar');
    await tester.pump();

    await show(tester, _killed(files), card);
    expect(find.text('031 222 333'), findsOneWidget);
    expect(find.text('Miha Erzar'), findsOneWidget);
    expect(find.text(note), findsOneWidget);

    await tester.enterText(input('Ime nove stranke'), '');
    await tester.enterText(input('Telefon'), '');
    await tester.pump();
  });
}
