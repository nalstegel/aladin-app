import 'package:aladin/data/order_drafts.dart';
import 'package:aladin/data/providers.dart';
import 'package:aladin/data/repository.dart';
import 'package:aladin/data/store.dart';
import 'package:aladin/models/enums.dart';
import 'package:aladin/ui/dashboard/order_drafts_card.dart';
import 'package:aladin/ui/dashboard/quick_order_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Strežnik, ki brez povezave ne dodeli številke.
class _Server extends InMemoryStore {
  bool online = true;

  @override
  Future<int> reserveOrderSeq(
    OrderLocation location, {
    required int localNext,
  }) async {
    if (!online) throw StateError('unavailable');
    return localNext;
  }
}

void main() {
  late _Server server;
  late ProviderContainer container;
  late Repository repo;

  Future<void> show(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 4000);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    server = _Server();
    container = ProviderContainer(
      overrides: [storeProvider.overrideWithValue(server)],
    );
    addTearDown(container.dispose);
    repo = container.read(repositoryProvider.notifier);
    await repo.init();
    repo.setCurrentUser('u-marko');
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Column(children: [QuickOrderCard(), OrderDraftsCard()]),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  String field(WidgetTester tester, String label) => tester
      .widget<TextField>(find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == label,
      ))
      .controller!
      .text;

  Finder input(String label) => find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == label,
      );

  testWidgets('pošta in kraj sledita območju, ročnega vnosa ne povozita',
      (tester) async {
    await show(tester);
    await tester.tap(find.text('Naš prevzem'));
    await tester.pump();
    final post = find.byWidgetPredicate(
      (w) => w is TextField && w.controller?.text == '1000',
    );
    final postLabel =
        tester.widget<TextField>(post).decoration!.labelText!;
    final cityLabel = tester
        .widget<TextField>(find.byWidgetPredicate(
          (w) => w is TextField && w.controller?.text == 'Ljubljana',
        ))
        .decoration!
        .labelText!;

    for (final (code, p, c) in [
      ('MB', '2000', 'Maribor'),
      ('CE', '3000', 'Celje'),
      ('LJ', '1000', 'Ljubljana'),
    ]) {
      await tester.tap(find.text(code));
      await tester.pump();
      expect(field(tester, postLabel), p);
      expect(field(tester, cityLabel), c);
    }

    await tester.enterText(input(postLabel), '1234');
    await tester.enterText(input(cityLabel), 'Mengeš');
    await tester.tap(find.text('MB'));
    await tester.pump();
    expect(field(tester, postLabel), '1234');
    expect(field(tester, cityLabel), 'Mengeš');
  });

  testWidgets('brez povezave: naročilo in stranka ostaneta, številka pozneje',
      (tester) async {
    await show(tester);
    server.online = false;
    final orders = repo.state.orders.length;

    await tester.enterText(input('Telefon'), '031 999 888');
    await tester.pump();
    await tester.enterText(input('Ime nove stranke'), 'Andria Mašulovič');
    await tester.pump();
    await tester.tap(find.textContaining('Ustvari naročilo'));
    await tester.pump();
    await tester.pump();

    expect(repo.state.orders.length, orders);
    expect(repo.state.customers.map((c) => c.name), contains('Andria Mašulovič'));
    expect(find.text('Sprejeto brez povezave'), findsOneWidget);
    expect(find.textContaining('čaka na številko'), findsOneWidget);
    expect(find.textContaining('shranjeno na telefonu'), findsOneWidget);

    server.online = true;
    await tester.pump(const Duration(seconds: 31)); // samodejni poskus
    await tester.pump();

    final draft = container.read(orderDraftsProvider).single;
    expect(draft.isDone, isTrue);
    final order = repo.state.order(draft.orderId!)!;
    expect(order.customerName, 'Andria Mašulovič');
    expect(find.textContaining('natisnite etikete'), findsOneWidget);
    expect(
      repo.state.customers.where((c) => c.name == 'Andria Mašulovič'),
      hasLength(1),
    );
    container.read(orderDraftsProvider.notifier).remove(draft.id);
    await tester.pump(const Duration(seconds: 10));
    expect(find.byType(OrderDraftsCard), findsOneWidget);
    expect(find.text('Sprejeto brez povezave'), findsNothing);
    expect(container.read(orderDraftsProvider), isA<List<OrderDraft>>());
  });
}
