import 'package:aladin/data/json_diff.dart';
import 'package:aladin/data/repository.dart';
import 'package:aladin/data/seed.dart';
import 'package:aladin/data/store.dart';
import 'package:aladin/models/enums.dart';
import 'package:aladin/models/order.dart';
import 'package:aladin/models/rug_item.dart';
import 'package:aladin/models/status_event.dart';
import 'package:aladin/ui/rugs/rug_detail_screen.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Repository repo;

  setUp(() async {
    repo = Repository(InMemoryStore());
    await repo.init();
    repo.setCurrentUser('u-marko');
  });

  tearDown(() => repo.dispose());

  group('urejanje zaslona ne povozi tistega, kar se je medtem spremenilo', () {
    test('naročilo: arhiv in status ostaneta, popravljena opomba se shrani', () {
      final order = repo.state.orders.firstWhere((o) => o.status.isOpen);
      final opened = order; // kopija ob odprtju zaslona "Uredi naročilo"

      // Medtem (drug telefon ali drug zaslon) naročilo arhiviramo.
      expect(repo.archiveOrder(order.id), isTrue);

      repo.updateOrder(opened.copyWith(notes: 'nova opomba'), base: opened);

      final now = repo.state.order(order.id)!;
      expect(now.notes, 'nova opomba');
      expect(now.isArchived, isTrue,
          reason: 'zastarel zaslon je "odarhiviral" naročilo');
    });

    test('brez base se naročilo zamenja v celoti (staro vedenje)', () {
      final order = repo.state.orders.firstWhere((o) => o.status.isOpen);
      repo.archiveOrder(order.id);

      repo.updateOrder(order.copyWith(notes: 'x'));

      expect(repo.state.order(order.id)!.isArchived, isFalse);
    });

    test('stranka: telefon ostane, če ga je medtem popravil drug', () {
      final c = repo.state.customers.first;
      repo.updateCustomer(c.copyWith(phone: '041 111 222'));

      repo.updateCustomer(c.copyWith(name: 'Novo Ime'), base: c);

      final now = repo.state.customer(c.id)!;
      expect(now.name, 'Novo Ime');
      expect(now.phone, '041 111 222');
    });

    test('brez sprememb se naročilo ne zapiše znova', () {
      final order = repo.state.orders.first;
      final before = repo.state.orders;

      repo.updateOrder(order, base: order);

      expect(identical(repo.state.order(order.id), before.first), isTrue);
    });
  });

  group('json_diff', () {
    test('diffJson loči spremenjeno, odstranjeno in nespremenjeno', () {
      final d = diffJson({'a': 1, 'b': 2, 'c': 3}, {'a': 1, 'b': 5, 'd': 4});
      expect(d.changed, {'b': 5, 'd': 4});
      expect(d.removed, ['c']);
    });

    test('mergeEdit prenese samo uporabnikove popravke', () {
      final merged = mergeEdit(
        {'status': 'ready', 'notes': 'a', 'archivedAt': 'D'},
        {'status': 'drying', 'notes': 'a', 'archivedAt': null},
        {'status': 'drying', 'notes': 'b', 'archivedAt': null},
      );
      expect(merged, {'status': 'ready', 'notes': 'b', 'archivedAt': 'D'});
    });

    test('jsonEquals primerja globoko', () {
      expect(jsonEquals({'a': [1, {'b': 2}]}, {'a': [1, {'b': 2}]}), isTrue);
      expect(jsonEquals({'a': [1, 2]}, {'a': [2, 1]}), isFalse);
    });
  });

  group('zgodovina kosa', () {
    test('vsak nov dogodek nosi vse podatke kosa', () {
      final id = repo.state.items
          .firstWhere((i) => i.status == RugStatus.drying)
          .id;
      final type = repo.state.rugTypes.first;

      repo.setMeasurements(id, widthCm: 250, lengthCm: 350, rugType: type);

      final item = repo.state.item(id)!;
      final data = item.history.last.data!;
      expect(data['widthCm'], 250);
      expect(data['lengthCm'], 350);
      expect(data['rugTypeName'], type.name);
      expect(data['m2'], 8.75);
      expect(data['price'], item.price);
      expect(data['status'], 'finishing');
      expect(data.containsKey('history'), isFalse);
      // Podatki so posnetek ob dogodku, ne živa povezava na kos.
      final later = item.copyWith(notes: 'pozneje');
      expect(later.history.last.data!['notes'], isNot('pozneje'));
    });

    test('dogodek brez podatkov (starejši zapis) se še vedno prebere', () {
      final e = StatusEvent.fromJson({
        'status': 'drying',
        'at': '2026-10-01T08:00:00.000',
        'userId': 'u',
        'userName': 'U',
        'note': '',
      });
      expect(e.data, isNull);
      expect(e.toJson().containsKey('data'), isFalse);
    });

    test('dogodki, ki jih sta dodala dva telefona, se ob branju uredijo po času',
        () {
      final item = RugItem.fromJson({
        'id': 'A-1',
        'orderId': 'A',
        'index': 1,
        'ofTotal': 1,
        'status': 'drying',
        'history': [
          {
            'status': 'drying',
            'at': '2026-10-01T10:00:00.000',
            'userId': 'u',
            'userName': 'B',
            'note': 'drugi',
          },
          {
            'status': 'awaitingWash',
            'at': '2026-10-01T09:00:00.000',
            'userId': 'u',
            'userName': 'A',
            'note': 'prvi',
          },
        ],
      });
      expect([for (final e in item.history) e.note], ['prvi', 'drugi']);
      expect(item.lastChangeAt, DateTime.parse('2026-10-01T10:00:00.000'));
    });

    test('povzetek v zgodovini kosa pokaže mere, površino, vrsto in ceno', () {
      final id = repo.state.items
          .firstWhere((i) => i.status == RugStatus.drying)
          .id;
      final type = repo.state.rugTypes.first;
      repo.setMeasurements(id, widthCm: 200, lengthCm: 300, rugType: type);

      final line = historyDataSummary(repo.state.item(id)!.history.last.data);

      expect(line, contains('200 cm × 300 cm'));
      expect(line, contains('6,00 m²'));
      expect(line, contains(type.name));
      expect(line, contains('€'));
      expect(historyDataSummary(null), isNull);
      expect(historyDataSummary({'status': 'drying'}), isNull);
    });
  });

  group('številke naročil in kosov', () {
    WorkOrder create({int items = 3, int? seq}) => repo.createOrder(
          customer: repo.state.customers.first,
          location: OrderLocation.ljubljana,
          channel: OrderChannel.dropoff,
          handover: HandoverMode.customerCollects,
          itemCount: items,
          reservedSeq: seq,
        );

    List<String> itemIds(String orderId) =>
        [for (final i in repo.state.itemsOf(orderId)) i.id];

    test('nov kos po odstranitvi srednjega ne povozi obstoječega', () {
      final order = create();
      repo.removeItemFromOrder('${order.id}-2');
      expect(itemIds(order.id), ['${order.id}-1', '${order.id}-3']);

      // Prej je `število + 1` dalo "-3" in povozilo že obstoječi kos.
      final added = repo.addItemToOrder(order.id);

      expect(added.id, '${order.id}-4');
      final ids = [for (final i in repo.state.items) i.id];
      expect(ids.toSet().length, ids.length, reason: 'podvojen ID kosa');
    });

    test('številka odstranjenega kosa se ne dodeli znova', () {
      final order = create();
      repo.removeItemFromOrder('${order.id}-3');

      // Etiketa "-3" je lahko še na preprogi.
      final added = repo.addItemToOrder(order.id);

      expect(added.id, '${order.id}-4');
      expect(repo.state.order(order.id)!.lastItemIndex, 4);
    });

    test('kos s strežniško številko dobi to številko', () {
      final order = create();

      final added = repo.addItemToOrder(order.id, index: 9);

      expect(added.id, '${order.id}-9');
      expect(added.index, 9);
      expect(repo.state.order(order.id)!.lastItemIndex, 9);
    });

    test('ID, ki že obstaja, kosa ne povozi', () {
      final order = create();
      expect(
        () => repo.addItemToOrder(order.id, index: 2),
        throwsStateError,
      );
    });

    test('naročilo brez strežniške številke nikoli ne povozi obstoječega',
        () async {
      // Števec te naprave zaostaja za naročili, ki že obstajajo.
      final store = InMemoryStore();
      await store.save(buildSeedState().copyWith(nextOrderSeqLjubljana: 1));
      final stale = Repository(store);
      await stale.init();
      stale.setCurrentUser('u-marko');
      final existing = {for (final o in stale.state.orders) o.id};
      expect(existing, contains('LJ-005'));

      final created = <String>{};
      for (var n = 0; n < 8; n++) {
        final order = stale.createOrder(
          customer: stale.state.customers.first,
          location: OrderLocation.ljubljana,
          channel: OrderChannel.dropoff,
          handover: HandoverMode.customerCollects,
          itemCount: 1,
        );
        expect(existing.contains(order.id), isFalse,
            reason: '${order.id} je povozil obstoječe naročilo');
        expect(created.add(order.id), isTrue);
      }
      stale.dispose();
    });

    test('naročilo s strežniško številko je tisto naročilo, števec ne pade',
        () {
      final order = create(items: 2, seq: 40);

      expect(order.id, 'LJ-040');
      expect(repo.state.nextOrderSeqLjubljana, 41);

      // Strežnik je dodelil nižjo številko (npr. po izpadu): števec v
      // pomnilniku se ne vrne nazaj.
      final low = create(items: 1, seq: 30);
      expect(low.id, 'LJ-030');
      expect(repo.state.nextOrderSeqLjubljana, 41);
    });

    test('rezervirana številka, ki že obstaja, naročila ne povozi', () {
      expect(
        () => create(seq: 1), // LJ-001 je iz začetnih podatkov
        throwsStateError,
      );
    });
  });
}
