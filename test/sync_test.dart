import 'dart:async';

import 'package:aladin/data/app_state.dart';
import 'package:aladin/data/outbox.dart';
import 'package:aladin/data/repository.dart';
import 'package:aladin/data/store.dart';
import 'package:aladin/models/customer.dart';
import 'package:aladin/models/enums.dart';
import 'package:aladin/models/order.dart';
import 'package:aladin/models/rug_item.dart';
import 'package:flutter_test/flutter_test.dart';

/// Shramba, ki zna oddajati spremembe "z drugega telefona", da lahko
/// preverimo sinhronizacijo brez pravega Firestora.
class _FakeSyncStore implements DataStore {
  AppState? _saved;
  final _controller = StreamController<AppState>.broadcast();

  /// Kolikokrat je Repository začel poslušati bazo.
  int watchCount = 0;

  /// Koliko zapisov v bazo se je zgodilo — prejeta sprememba z drugega
  /// telefona ne sme sprožiti novega zapisa.
  int saveCount = 0;

  @override
  Future<AppState?> load() async => _saved;

  @override
  Future<void> save(AppState state, {AppState? previous}) async {
    saveCount++;
    await holdSaves?.future;
    if (failSaves) throw StateError('permission-denied');
    _saved = state;
  }

  @override
  Stream<AppState> watch() {
    watchCount++;
    return _controller.stream;
  }

  @override
  Future<int> reserveOrderSeq(
    OrderLocation location, {
    required int localNext,
  }) async =>
      localNext;

  @override
  Future<int> reserveItemIndex(String orderId, {required int localNext}) async =>
      localNext;

  @override
  Future<void> pendingWrites() async {}

  @override
  List<OutboxEntry> unsent() => const [];

  @override
  Future<int> recoverUnsent(String uid) async => 0;

  @override
  void dismissUnsent(String id) {}

  @override
  bool get localCopyFailing => false;

  @override
  void checkLocalCopy() {}

  final _connection = StreamController<bool>.broadcast();

  @override
  Stream<bool> watchConnection() => _connection.stream;

  void pushConnection(bool connected) => _connection.add(connected);

  /// Zapis, ki ga baza zavrne.
  bool failSaves = false;

  /// Zapis, ki čaka na potrditev strežnika (brez signala se ne zgodi).
  Completer<void>? holdSaves;

  /// Firestore ob napaki poslušalca zaklene — simulira to.
  void pushError(Object error) => _controller.addError(error);

  /// Simulira posnetek, kot ga pošlje Firestore: brez `currentUserId`,
  /// ker je ta stvar posamezne naprave.
  void pushRemote(AppState state) => _controller.add(state);

  Future<void> dispose() async {
    await _controller.close();
    await _connection.close();
  }
}

extension on AppState {
  /// Isto stanje z drugimi kosi/naročili (brez `currentUserId`).
  AppState copyWithRemote({List<RugItem>? items, List<WorkOrder>? orders}) =>
      AppState(
        customers: customers,
        orders: orders ?? this.orders,
        items: items ?? this.items,
        rugTypes: rugTypes,
        extraTemplates: extraTemplates,
        users: users,
        nextOrderSeqLjubljana: nextOrderSeqLjubljana,
        nextOrderSeqMaribor: nextOrderSeqMaribor,
        nextOrderSeqCelje: nextOrderSeqCelje,
        nextOrderSeqDolenjska: nextOrderSeqDolenjska,
      );
}

/// Ustvari stanje, kakršno pride iz Firestora — torej brez `currentUserId`.
AppState _asRemote(AppState s, {List<Customer>? customers}) => AppState(
      customers: customers ?? s.customers,
      orders: s.orders,
      items: s.items,
      rugTypes: s.rugTypes,
      extraTemplates: s.extraTemplates,
      users: s.users,
      nextOrderSeqLjubljana: s.nextOrderSeqLjubljana,
      nextOrderSeqMaribor: s.nextOrderSeqMaribor,
      nextOrderSeqCelje: s.nextOrderSeqCelje,
      nextOrderSeqDolenjska: s.nextOrderSeqDolenjska,
    );

void main() {
  late _FakeSyncStore store;
  late Repository repo;

  setUp(() async {
    store = _FakeSyncStore();
    repo = Repository(store);
    await repo.init();
    repo.setCurrentUser('u-marko');
  });

  tearDown(() async {
    repo.dispose();
    await store.dispose();
  });

  test('sprememba z drugega telefona se pokaže brez ponovnega zagona',
      () async {
    expect(repo.state.customer('c-nova'), isNull);

    store.pushRemote(_asRemote(
      repo.state,
      customers: [
        ...repo.state.customers,
        Customer(
          id: 'c-nova',
          type: CustomerType.private,
          name: 'Nova Stranka',
          createdAt: DateTime.now(),
        ),
      ],
    ));
    await Future<void>.delayed(Duration.zero);

    expect(repo.state.customer('c-nova')?.name, 'Nova Stranka');
  });

  test('prejeta sprememba ohrani zaposlenega, prijavljenega na tem telefonu',
      () async {
    expect(repo.state.currentUserId, 'u-marko');

    // Firestore nikoli ne pošlje currentUserId — če ga Repository ne bi
    // ohranil, bi zaposlenega vrglo nazaj na izbirni zaslon.
    store.pushRemote(_asRemote(repo.state));
    await Future<void>.delayed(Duration.zero);

    expect(repo.state.currentUserId, 'u-marko');
  });

  test('prejeta sprememba ne sproži novega zapisa v bazo', () async {
    final before = store.saveCount;

    store.pushRemote(_asRemote(repo.state));
    await Future<void>.delayed(Duration.zero);

    // Zapis nazaj bi pomenil, da si telefoni brez konca podajajo posnetke.
    expect(store.saveCount, before);
  });

  test('mrtev poslušalec se ob ponovni prijavi postavi znova', () async {
    expect(store.watchCount, 1);

    // Po odjavi pravila zavrnejo branje in Firestore poslušalca zapre.
    store.pushError(Exception('permission-denied'));
    await Future<void>.delayed(Duration.zero);

    repo.bindAuthUser(uid: 'u-marko', email: 'marko@example.si');
    expect(store.watchCount, 2,
        reason: 'brez tega telefon do ponovnega zagona ne vidi sprememb');

    store.pushRemote(_asRemote(
      repo.state,
      customers: [
        ...repo.state.customers,
        Customer(
          id: 'c-po-prijavi',
          type: CustomerType.private,
          name: 'Po Prijavi',
          createdAt: DateTime.now(),
        ),
      ],
    ));
    await Future<void>.delayed(Duration.zero);
    expect(repo.state.customer('c-po-prijavi')?.name, 'Po Prijavi');
  });

  test('mrtev poslušalec se po premoru postavi znova tudi brez prijave',
      () async {
    final fast = Repository(
      store,
      watchRetryDelay: const Duration(milliseconds: 20),
    );
    await fast.init();
    fast.setCurrentUser('u-marko');
    final before = store.watchCount;

    store.pushError(Exception('permission-denied'));
    await Future<void>.delayed(const Duration(milliseconds: 80));

    expect(store.watchCount, before + 1);
    fast.dispose();
  });

  test('zavrnjen zapis se pokaže in ostane, dokler ga zaposleni ne potrdi',
      () async {
    await Future<void>.delayed(Duration.zero); // zapis iz setUp je končan
    store.failSaves = true;
    repo.setCurrentUser('u-nal');
    await Future<void>.delayed(Duration.zero);

    expect(repo.syncStatus.state.failed, 1,
        reason: 'telefon bi sicer kazal spremembo, ki je v bazi ni');
    expect(repo.syncStatus.state.needsAttention, isTrue);

    repo.dismissSaveErrors();
    expect(repo.syncStatus.state.failed, 0);
  });

  test('zapis, ki čaka na strežnik, se šteje, potrjen se odšteje', () async {
    await Future<void>.delayed(Duration.zero); // zapis iz setUp je končan
    store.holdSaves = Completer<void>();
    repo.setCurrentUser('u-nal');
    expect(repo.syncStatus.state.pending, 1);

    store.holdSaves!.complete();
    await Future<void>.delayed(Duration.zero);
    expect(repo.syncStatus.state.pending, 0);
    expect(repo.syncStatus.state.failed, 0);
  });

  test('zapis, ki ga strežnik dolgo ne potrdi, velja za obstalega', () async {
    final fast = Repository(
      store,
      stallDelay: const Duration(milliseconds: 20),
    );
    await fast.init();
    fast.setCurrentUser('u-marko');
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(fast.syncStatus.state.stalled, 0);

    store.holdSaves = Completer<void>();
    fast.setCurrentUser('u-nal');
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(fast.syncStatus.state.stalled, 1);
    expect(fast.syncStatus.state.needsAttention, isTrue);

    store.holdSaves!.complete();
    await Future<void>.delayed(const Duration(milliseconds: 5));
    expect(fast.syncStatus.state.stalled, 0);
    fast.dispose();
  });

  test('izpad povezave se pokaže po premoru, vrnitev ga skrije', () async {
    final fast = Repository(
      store,
      offlineDelay: const Duration(milliseconds: 20),
    );
    await fast.init();

    store.pushConnection(false);
    await Future<void>.delayed(Duration.zero);
    expect(fast.syncStatus.state.offline, isFalse,
        reason: 'ob zagonu Firestore najprej vrne predpomnilnik');

    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(fast.syncStatus.state.offline, isTrue);

    store.pushConnection(true);
    await Future<void>.delayed(Duration.zero);
    expect(fast.syncStatus.state.offline, isFalse);

    // Kratek izpad (manj kot premor) ne sme utripati.
    store.pushConnection(false);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    store.pushConnection(true);
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(fast.syncStatus.state.offline, isFalse);
    fast.dispose();
  });

  test('status naročila se izpelje iz kosov, tudi če je shranjen zastarel',
      () async {
    // Dva telefona sta hkrati opravila zadnja dva kosa istega naročila: vsak
    // je videl samo svojega, zato v bazi piše "v delu", čeprav je vse
    // pripravljeno.
    final order = repo.state.orders.firstWhere(
      (o) => repo.state.itemsOf(o.id).length >= 2,
    );
    final allReady = [
      for (final i in repo.state.items)
        if (i.orderId == order.id) i.copyWith(status: RugStatus.ready) else i,
    ];
    final stale = order.copyWith(status: OrderStatus.inProduction);
    final before = store.saveCount;

    store.pushRemote(
      _asRemote(repo.state).copyWithRemote(
        items: allReady,
        orders: [
          for (final o in repo.state.orders) o.id == order.id ? stale : o,
        ],
      ),
    );
    await Future<void>.delayed(Duration.zero);

    expect(
      repo.state.order(order.id)!.status.isHandoverReady,
      isTrue,
      reason: 'naročilo bi sicer za vedno obstalo v "V delu"',
    );
    expect(store.saveCount, before,
        reason: 'izpeljan status se ne zapisuje v bazo');
  });
}
