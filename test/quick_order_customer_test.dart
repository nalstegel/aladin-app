import 'package:aladin/core/format.dart';
import 'package:aladin/data/customer_search.dart';
import 'package:aladin/data/local_files.dart';
import 'package:aladin/data/order_drafts.dart';
import 'package:aladin/data/providers.dart';
import 'package:aladin/data/repository.dart';
import 'package:aladin/data/store.dart';
import 'package:aladin/models/customer.dart';
import 'package:aladin/models/enums.dart';
import 'package:aladin/models/order.dart';
import 'package:aladin/ui/dashboard/quick_order_card.dart';
import 'package:aladin/ui/orders/edit_order_screen.dart';
import 'package:aladin/ui/orders/order_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Customer person(String name, String phone) => Customer(
        id: name,
        type: CustomerType.private,
        name: name,
        phone: phone,
        createdAt: DateTime(2026),
      );

  group('iskanje strank', () {
    final all = [
      person('Boris Orel', '+386 31 123 456'),
      person('Darja Renčelj', '041 555 666'),
      person('Orel Ana', '040 999 888'),
      person('Žiga Šorli', ''),
    ];
    List<String> find({String phone = '', String name = ''}) =>
        [for (final c in matchCustomers(all, phone: phone, name: name)) c.name];

    test('po telefonu, ne glede na zapis', () {
      expect(find(phone: '031 123'), ['Boris Orel']);
      expect(find(phone: '0038631123456'), ['Boris Orel']);
      expect(find(phone: '+38631'), ['Boris Orel']);
      expect(find(phone: '555'), ['Darja Renčelj']);
      expect(find(phone: '04'), isEmpty);
    });

    test('po imenu, brez šumnikov in v poljubnem vrstnem redu', () {
      expect(find(name: 'rencelj'), ['Darja Renčelj']);
      expect(find(name: 'orel'), ['Boris Orel', 'Orel Ana']);
      expect(find(name: 'ana or'), ['Orel Ana']);
      expect(find(name: 'sorli ziga'), ['Žiga Šorli']);
      expect(find(name: 'o'), isEmpty);
      expect(find(name: 'xyz'), isEmpty);
    });

    test('ujemanje telefona in imena je prvo', () {
      expect(find(phone: '040 999', name: 'orel').first, 'Orel Ana');
    });

    test('ista številka', () {
      expect(customerWithPhone(all, '031123456')?.name, 'Boris Orel');
      expect(customerWithPhone(all, '031 123'), isNull);
      expect(customerWithPhone(all, ''), isNull);
    });
  });

  group('naslovi', () {
    test('parse je obratno od full', () {
      const a = CustomerAddress(
          street: 'Trubarjeva 12', postalCode: '1000', city: 'Ljubljana');
      expect(CustomerAddress.parse(a.full).toJson(), a.toJson());
      expect(CustomerAddress.parse('Pri mostu').street, 'Pri mostu');
      expect(CustomerAddress.parse('2000 Maribor').city, 'Maribor');
    });

    test('stara stranka brez dodatnih naslovov se prebere', () {
      final j = person('A', '1').toJson()..remove('otherAddresses');
      expect(Customer.fromJson(j).otherAddresses, isEmpty);
    });
  });

  late InMemoryStore store;
  late ProviderContainer container;
  late Repository repo;
  late Customer boris;

  Future<void> show(
    WidgetTester tester, {
    Widget child = const QuickOrderCard(),
  }) async {
    tester.view.physicalSize = const Size(1200, 5000);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        home: child is QuickOrderCard
            ? Scaffold(body: SingleChildScrollView(child: child))
            : child,
      ),
    ));
    await tester.pump();
  }

  setUp(() async {
    store = InMemoryStore();
    container = ProviderContainer(
      overrides: [storeProvider.overrideWithValue(store)],
    );
    repo = container.read(repositoryProvider.notifier);
    await repo.init();
    repo.setCurrentUser('u-marko');
    boris = repo.createCustomer(
      type: CustomerType.private,
      name: 'Boris Orel',
      phone: '031 777 888',
      address: 'Glavna ulica 5',
      postalCode: '2000',
      city: 'Maribor',
    );
  });
  tearDown(() => container.dispose());

  Finder input(String label) => find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == label,
      );
  String text(WidgetTester t, String label) =>
      t.widget<TextField>(input(label)).controller!.text;

  Future<void> create(WidgetTester tester) async {
    await tester.tap(find.textContaining('Ustvari naročilo'));
    await tester.pumpAndSettle();
  }

  WorkOrder newest() => repo.state.orders.last;

  testWidgets('najde po imenu, klik izbere in ne ustvari nove', (tester) async {
    await show(tester);
    final before = repo.state.customers.length;
    await tester.enterText(input('Ime stranke'), 'orel bor');
    await tester.pump();
    expect(find.text('Obstoječe stranke'), findsOneWidget);
    await tester.tap(find.text('Boris Orel'));
    await tester.pump();

    expect(find.text('Izbrana stranka: Boris Orel'), findsOneWidget);
    expect(input('Ime stranke'), findsNothing);
    expect(input('Telefon'), findsNothing);
    // Pripeljano: naslova ni.
    expect(input('Ulica in hišna št.'), findsNothing);

    await create(tester);
    expect(repo.state.customers.length, before);
    expect(newest().customerId, boris.id);
    expect(newest().channel, OrderChannel.dropoff);
    expect(newest().handover, HandoverMode.customerCollects);
  });

  testWidgets('najde po telefonu; iste številke ne podvoji pomotoma',
      (tester) async {
    await show(tester);
    await tester.enterText(input('Telefon'), '+386 31 777 888');
    await tester.enterText(input('Ime stranke'), 'Nekdo');
    await tester.pump();
    expect(find.text('Boris Orel'), findsOneWidget);
    expect(find.textContaining('že obstaja'), findsOneWidget);
    FilledButton button() => tester.widget<FilledButton>(
          find.ancestor(
            of: find.textContaining('Ustvari naročilo'),
            matching: find.byWidgetPredicate((w) => w is FilledButton),
          ),
        );
    expect(button().onPressed, isNull);

    await tester.tap(find.text('To je nova stranka'));
    await tester.pump();
    expect(find.text('Boris Orel'), findsNothing);
    expect(button().onPressed, isNotNull);
  });

  testWidgets('Naš prevzem: naslov stranke je viden in gre v naročilo',
      (tester) async {
    await show(tester);
    await tester.enterText(input('Telefon'), '031777');
    await tester.pump();
    await tester.tap(find.text('Boris Orel'));
    await tester.tap(find.text('Naš prevzem'));
    await tester.pump();

    expect(text(tester, 'Ulica in hišna št.'), 'Glavna ulica 5');
    expect(text(tester, 'Pošta'), '2000');
    expect(text(tester, 'Kraj'), 'Maribor');

    // Menjava regije naslova stranke ne povozi.
    await tester.tap(find.text('CE'));
    await tester.pump();
    expect(text(tester, 'Pošta'), '2000');

    await create(tester);
    final o = newest();
    expect(o.channel, OrderChannel.delivery);
    expect(o.handover, HandoverMode.weDeliver);
    expect(o.customerAddress, 'Glavna ulica 5, 2000 Maribor');
    expect(o.status, OrderStatus.scheduledPickup);
    expect(repo.state.customer(boris.id)!.otherAddresses, isEmpty);
  });

  testWidgets('spremenjen naslov velja za naročilo, profil ostane',
      (tester) async {
    await show(tester);
    await tester.enterText(input('Ime stranke'), 'boris');
    await tester.pump();
    await tester.tap(find.text('Boris Orel'));
    await tester.tap(find.text('Naš prevzem'));
    await tester.pump();
    await tester.enterText(input('Ulica in hišna št.'), 'Vikend 9');
    await tester.enterText(input('Pošta'), '4260');
    await tester.enterText(input('Kraj'), 'Bled');
    await create(tester);

    final o = newest();
    expect(o.customerAddress, 'Vikend 9, 4260 Bled');
    final c = repo.state.customer(boris.id)!;
    expect(c.fullAddress, 'Glavna ulica 5, 2000 Maribor');
    expect(c.otherAddresses.single.full, 'Vikend 9, 4260 Bled');

    // Popravek stranke naslova tega naročila ne povozi.
    repo.updateCustomer(c.copyWith(address: 'Nova 1'), base: c);
    expect(repo.state.order(o.id)!.customerAddress, 'Vikend 9, 4260 Bled');
  });

  testWidgets('več naslovov: izbira', (tester) async {
    repo.rememberAddress(
      boris.id,
      const CustomerAddress(
          street: 'Vikend 9', postalCode: '4260', city: 'Bled'),
    );
    await show(tester);
    await tester.enterText(input('Ime stranke'), 'boris');
    await tester.pump();
    await tester.tap(find.text('Boris Orel'));
    await tester.tap(find.text('Naš prevzem'));
    await tester.pump();
    expect(find.text('Glavna ulica 5, 2000 Maribor'), findsOneWidget);

    await tester.tap(find.text('Vikend 9, 4260 Bled'));
    await tester.pump();
    expect(text(tester, 'Ulica in hišna št.'), 'Vikend 9');
    await create(tester);
    expect(newest().customerAddress, 'Vikend 9, 4260 Bled');
    expect(repo.state.customer(boris.id)!.otherAddresses, hasLength(1));
  });

  testWidgets('stranka brez naslova: vpisan naslov postane njen', (tester) async {
    final ana = repo.createCustomer(
      type: CustomerType.private,
      name: 'Ana Brez',
      phone: '040 111 000',
    );
    await show(tester);
    await tester.enterText(input('Ime stranke'), 'ana brez');
    await tester.pump();
    await tester.tap(find.text('Ana Brez'));
    await tester.tap(find.text('Naš prevzem'));
    await tester.pump();
    expect(find.textContaining('še nima shranjenega'), findsOneWidget);
    await tester.enterText(input('Ulica in hišna št.'), 'Dunajska 1');
    await create(tester);
    expect(newest().customerAddress, 'Dunajska 1, 1000 Ljubljana');
    expect(repo.state.customer(ana.id)!.fullAddress,
        'Dunajska 1, 1000 Ljubljana');
  });

  testWidgets('Zamenjaj naslova prejšnje stranke ne pusti novi',
      (tester) async {
    await show(tester);
    await tester.tap(find.text('Naš prevzem'));
    await tester.enterText(input('Ime stranke'), 'boris');
    await tester.pump();
    await tester.tap(find.text('Boris Orel'));
    await tester.pump();
    await tester.tap(find.text('Zamenjaj'));
    await tester.pump();
    expect(text(tester, 'Ulica in hišna št.'), '');
    expect(text(tester, 'Pošta'), '1000');
    expect(input('Ime stranke'), findsOneWidget);
  });

  testWidgets('brez povezave: naslov in način ostaneta v osnutku',
      (tester) async {
    final d = OrderDraft(
      id: 'x',
      at: DateTime(2026, 12),
      customer: boris,
      location: OrderLocation.maribor,
      channel: OrderChannel.delivery,
      handover: HandoverMode.weDeliver,
      itemCount: 1,
      address: 'Vikend 9, 4260 Bled',
    );
    final files = MemoryFiles();
    final drafts = OrderDraftsNotifier(files, () => repo)..add(d);
    await drafts.process();
    final o = repo.state.order(drafts.state.single.orderId!)!;
    drafts.dispose();
    expect(o.customerAddress, 'Vikend 9, 4260 Bled');
    expect(o.channel, OrderChannel.delivery);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('Naš prevzem brez termina na kartici ni videti kot Pripeljano',
      (tester) async {
    final o = repo.createOrder(
      customer: boris,
      location: OrderLocation.maribor,
      channel: OrderChannel.delivery,
      handover: HandoverMode.weDeliver,
      itemCount: 1,
    );
    await show(tester, child: Scaffold(body: ListView(children: [OrderCard(o)])));
    expect(find.textContaining('termin ni dogovorjen'), findsWidgets);
  });

  test('dan brez ure: ni ure in zamuja šele po koncu dneva', () {
    final o = repo.createOrder(
      customer: boris,
      location: OrderLocation.maribor,
      channel: OrderChannel.delivery,
      handover: HandoverMode.weDeliver,
      itemCount: 1,
      pickupAt: DateTime(2026, 12, 3),
      pickupWindowEnd: DateTime(2026, 12, 3, 23, 59),
    );
    expect(Fmt.timeRange(o.pickupAt, o.pickupWindowEnd), 'ura ni dogovorjena');
    expect(o.isPickupOverdue(DateTime(2026, 12, 3, 20)), isFalse);
    expect(o.isPickupOverdue(DateTime(2026, 12, 4)), isTrue);
  });

  testWidgets('Uredi naročilo ohrani naslov in dan brez ure', (tester) async {
    final o = repo.createOrder(
      customer: boris,
      location: OrderLocation.maribor,
      channel: OrderChannel.delivery,
      handover: HandoverMode.weDeliver,
      itemCount: 1,
      address: 'Vikend 9, 4260 Bled',
      pickupAt: DateTime(2026, 12, 3),
      pickupWindowEnd: DateTime(2026, 12, 3, 23, 59),
    );
    await show(tester, child: EditOrderScreen(orderId: o.id));
    expect(text(tester, 'Naslov za to naročilo'), 'Vikend 9, 4260 Bled');
    await tester.tap(find.textContaining('Shrani'));
    await tester.pumpAndSettle();
    final now = repo.state.order(o.id)!;
    expect(now.customerAddress, 'Vikend 9, 4260 Bled');
    expect(now.pickupAt, DateTime(2026, 12, 3));
    expect(now.pickupWindowEnd, DateTime(2026, 12, 3, 23, 59));
  });
}
