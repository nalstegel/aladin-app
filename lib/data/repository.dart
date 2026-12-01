import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../core/order_id.dart';
import '../models/app_user.dart';
import '../models/catalog.dart';
import '../models/customer.dart';
import '../models/enums.dart';
import '../models/order.dart';
import '../models/return_proof.dart';
import '../models/rug_item.dart';
import '../models/status_event.dart';
import 'app_state.dart';
import 'json_diff.dart';
import 'order_phases.dart';
import 'outbox.dart';
import 'seed.dart';
import 'store.dart';
import 'sync_status.dart';

const _uuid = Uuid();

/// Vsa poslovna logika sistema. UI kliče samo metode tega razreda.
class Repository extends StateNotifier<AppState> {
  Repository(
    this._store, {
    SyncStatusNotifier? syncStatus,
    this.watchRetryDelay = const Duration(seconds: 15),
    this.offlineDelay = const Duration(seconds: 5),
    this.stallDelay = const Duration(seconds: 20),
    this.recoverRetryDelay = const Duration(seconds: 60),
    this.sentNoticeDuration = const Duration(seconds: 6),
  })  : syncStatus = syncStatus ?? SyncStatusNotifier(),
        super(const AppState());

  final DataStore _store;

  /// Kaj telefon ve o shranjevanju (čakajoči, zavrnjeni zapisi, brez povezave).
  final SyncStatusNotifier syncStatus;

  /// Kako dolgo mora povezava manjkati, preden to pokažemo. Ob zagonu Firestore
  /// najprej vrne predpomnilnik, zato kratek izpad ni opozorilo.
  final Duration offlineDelay;

  /// Čez koliko časa znova poskusimo poslati zadržane spremembe.
  final Duration recoverRetryDelay;

  /// Koliko časa je vidno obvestilo, da so zadržane spremembe poslane.
  final Duration sentNoticeDuration;

  /// Po kolikem času nepotrjen zapis velja za obstalega.
  final Duration stallDelay;

  /// Čez koliko časa poskusimo znova poslušati bazo, če je poslušalec umrl.
  final Duration watchRetryDelay;
  bool _loaded = false;
  StreamSubscription<AppState>? _remoteSub;
  StreamSubscription<bool>? _connectionSub;
  Timer? _watchRetry;
  Timer? _offlineTimer;
  int _pendingSaves = 0;
  int _stalledSaves = 0;
  final _stallTimers = <Timer>{};
  Timer? _recoverRetry;
  Timer? _sentNotice;
  int _catchingUp = 0;
  int _failedWhileCatchingUp = 0;

  bool get isLoaded => _loaded;

  Future<void> init() async {
    final saved = await _store.load();
    state = saved == null ? buildSeedState() : _withDerivedStatus(saved);
    _loaded = true;
    if (saved == null) await _store.save(state, previous: const AppState());

    _watchRemote();

    // Zapisi izpred ponovnega zagona lahko še čakajo v vrsti na napravi.
    final old = _store.pendingWrites();
    _track(old, counted: false);
    unawaited(old.then((_) => _setSync((s) => s.copyWith(checked: true))));
    _store.checkLocalCopy();
    refreshUnsent();
  }

  /// Spremembe z drugih telefonov sprejmemo takoj, brez ponovnega zagona.
  ///
  /// Namenoma NE kličemo _commit — sicer bi vsak prejet posnetek sprožil
  /// nov zapis nazaj v bazo in bi se telefoni vrteli v krogu.
  void _watchRemote() {
    _watchRetry?.cancel();
    _remoteSub?.cancel();
    _watchConnection();
    _remoteSub = _store.watch().listen(
      (remote) {
        if (!mounted) return;
        // Kdo dela na TEM telefonu, ostane lokalna izbira te naprave.
        state = _withDerivedStatus(
          remote.copyWith(currentUserId: state.currentUserId),
        );
      },
      // Firestore ob napaki (po odjavi pravila zavrnejo branje, potekel
      // žeton) poslušalca ZAKLENE za vedno. Če bi napako samo pogoltnili,
      // bi telefon ostal gluh: ves dan bi delal na zastarelih podatkih. Zato
      // poslušalca zavržemo in ga ob naslednji prijavi (bindAuthUser) ali po
      // kratkem premoru znova postavimo.
      onError: (Object _) {
        _remoteSub?.cancel();
        _remoteSub = null;
        _watchRetry?.cancel();
        _watchRetry = Timer(watchRetryDelay, () {
          if (mounted && _remoteSub == null && state.currentUserId != null) {
            _watchRemote();
          }
        });
      },
    );
  }

  void _watchConnection() {
    _connectionSub?.cancel();
    _connectionSub = _store.watchConnection().listen(
      (connected) {
        if (connected) {
          _offlineTimer?.cancel();
          _offlineTimer = null;
          final wasOffline = syncStatus.mounted && syncStatus.state.offline;
          _setSync((s) => s.copyWith(offline: false));
          if (wasOffline) _onReconnected();
        } else {
          _offlineTimer ??= Timer(offlineDelay, () {
            _offlineTimer = null;
            _setSync((s) => s.copyWith(offline: true));
          });
        }
      },
      onError: (Object _) {},
    );
  }

  /// Povezava se je vrnila: kar je nastalo brez nje, gre zdaj v bazo.
  void _onReconnected() {
    if (_pendingSaves > 0) {
      _catchingUp = _pendingSaves;
      _failedWhileCatchingUp = 0;
      _setSync((s) => s.copyWith(syncing: _catchingUp));
    }
    unawaited(recoverUnsent());
  }

  /// Pošlje spremembe, ki so ostale na telefonu izpred ponovnega zagona.
  Future<void> recoverUnsent() async {
    final uid = state.currentUserId;
    if (uid == null) return;
    _recoverRetry?.cancel();
    final before = _store.unsent().where((e) => !e.conflict).length;
    if (before > 0) _setSync((s) => s.copyWith(syncing: before));
    var left = before;
    final conflictsBefore = _store.unsent().where((e) => e.conflict).length;
    try {
      left = await _store.recoverUnsent(uid);
    } catch (e) {
      debugPrint('Pošiljanje zadržanih sprememb ni uspelo: $e');
    }
    if (!mounted) return;
    refreshUnsent();
    final after = _store.unsent();
    final waiting = after.where((e) => !e.conflict).length;
    final conflicts = after.where((e) => e.conflict).length - conflictsBefore;
    if (before > 0) {
      _setSync((s) => s.copyWith(syncing: 0));
      reportSent(before - waiting - conflicts);
    }
    if (left > 0) {
      _recoverRetry = Timer(recoverRetryDelay, recoverUnsent);
    }
  }

  /// Spremembe, ki jih strežnik ni potrdil, za pregled v aplikaciji.
  List<OutboxEntry> get unsent => _store.unsent();

  void dismissUnsent(String id) {
    _store.dismissUnsent(id);
    refreshUnsent();
  }

  void refreshUnsent() {
    final all = _store.unsent();
    _setSync((s) => s.copyWith(
          stored: all.where((e) => !e.conflict).length,
          conflicts: all.where((e) => e.conflict).length,
          storageFailing: _store.localCopyFailing,
        ));
  }

  /// Kratko obvestilo "poslano"; samo izgine.
  void reportSent(int count) {
    if (count <= 0) return;
    _setSync((s) => s.copyWith(sent: s.sent + count));
    _sentNotice?.cancel();
    _sentNotice = Timer(
      sentNoticeDuration,
      () => _setSync((s) => s.copyWith(sent: 0)),
    );
  }

  void _setSync(SyncStatus Function(SyncStatus current) change) {
    if (mounted && syncStatus.mounted) syncStatus.update(change);
  }

  /// Opozorilo o zavrnjenih zapisih je prebrano.
  void dismissSaveErrors() => _setSync((s) => s.copyWith(failed: 0));

  @override
  void dispose() {
    _watchRetry?.cancel();
    _offlineTimer?.cancel();
    for (final t in _stallTimers) {
      t.cancel();
    }
    _recoverRetry?.cancel();
    _sentNotice?.cancel();
    _remoteSub?.cancel();
    _connectionSub?.cancel();
    super.dispose();
  }

  /// Vsak zapis v bazo nosi par (prej → zdaj): shramba sme zapisati samo to,
  /// kar je ta sprememba spremenila. Glej [DataStore.save].
  void _commit(AppState next) {
    final previous = state;
    next = _stampHistory(previous, next);
    state = next;
    _track(_store.save(next, previous: previous));
    // Kopija na telefon se zapiše sinhrono, zato je izid že znan.
    final failing = _store.localCopyFailing;
    if (syncStatus.mounted &&
        failing != syncStatus.state.storageFailing) {
      _setSync((s) => s.copyWith(storageFailing: failing));
    }
  }

  /// Vsak nov dogodek v zgodovini kosa dobi VSE podatke kosa ob tistem
  /// trenutku (mere, cene, doplačila …). Na enem mestu, da ga nobena od
  /// metod, ki spreminjajo kos, ne more pozabiti.
  AppState _stampHistory(AppState previous, AppState next) {
    if (identical(previous.items, next.items)) return next;
    final before = {for (final i in previous.items) i.id: i};
    List<RugItem>? stamped;
    for (var n = 0; n < next.items.length; n++) {
      final item = next.items[n];
      final old = before[item.id];
      if (identical(old, item)) continue;
      if (item.history.length <= (old?.history.length ?? 0)) continue;
      final last = item.history.last;
      if (last.data != null) continue;
      stamped ??= [...next.items];
      stamped[n] = item.copyWith(
        history: [
          ...item.history.sublist(0, item.history.length - 1),
          last.copyWith(data: item.snapshot),
        ],
      );
    }
    return stamped == null ? next : next.copyWith(items: stamped);
  }

  /// Status naročila je izpeljan iz kosov, zato ga vsak telefon ob prejemu
  /// podatkov izračuna SAM, namesto da bi zaupal shranjenemu. Shranjen status
  /// piše telefon s svojim pogledom na kose: če sta dva telefona hkrati
  /// opravila zadnja dva kosa istega naročila, vsak vidi samo svojega, in
  /// naročilo bi za vedno obstalo v "V delu", čeprav je vse pripravljeno.
  ///
  /// Samo v pomnilniku, nikoli se ne zapiše v bazo (glej [init]).
  AppState _withDerivedStatus(AppState s) {
    final byOrder = <String, List<RugItem>>{};
    for (final i in s.items) {
      (byOrder[i.orderId] ??= []).add(i);
    }
    List<WorkOrder>? fixed;
    for (var n = 0; n < s.orders.length; n++) {
      final o = s.orders[n];
      final items = byOrder[o.id];
      if (items == null) continue;
      final derived = derivedStatus(o, items);
      if (derived == null || derived == o.status) continue;
      fixed ??= [...s.orders];
      fixed[n] = o.copyWith(
        status: derived,
        readyAt: derived.isHandoverReady ? (o.readyAt ?? _lastReadyAt(items)) : null,
      );
    }
    return fixed == null ? s : s.copyWith(orders: fixed);
  }

  DateTime? _lastReadyAt(List<RugItem> items) {
    DateTime? latest;
    for (final i in items) {
      for (final e in i.history) {
        if (e.status != RugStatus.ready) continue;
        if (latest == null || e.at.isAfter(latest)) latest = e.at;
      }
    }
    return latest;
  }

  /// Šteje zapise, ki čakajo na strežnik, in zapomni zavrnjene. Zavrnjen zapis
  /// (pravila, izbrisan dokument, napaka podpisa) bi sicer ostal neviden:
  /// telefon bi kazal spremembo, ki je v bazi ni.
  void _track(Future<void> save, {bool counted = true}) {
    if (counted) _pendingSaves++;
    _setSync((s) => s.copyWith(pending: _pendingSaves));
    var stalled = false;
    final timer = Timer(stallDelay, () {
      stalled = true;
      _stalledSaves++;
      _setSync((s) => s.copyWith(stalled: _stalledSaves));
    });
    _stallTimers.add(timer);
    save.then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) {
        debugPrint('Shranjevanje ni uspelo: $error\n$stack');
        _failedWhileCatchingUp++;
        _setSync((s) => s.copyWith(failed: s.failed + 1));
        if (mounted) refreshUnsent();
      },
    ).whenComplete(() {
      timer.cancel();
      _stallTimers.remove(timer);
      if (counted) _pendingSaves--;
      if (stalled) _stalledSaves--;
      _setSync(
        (s) => s.copyWith(pending: _pendingSaves, stalled: _stalledSaves),
      );
      if (counted && _catchingUp > 0) {
        if (_pendingSaves > 0) {
          _setSync((s) => s.copyWith(syncing: _pendingSaves));
        } else {
          final done = _catchingUp - _failedWhileCatchingUp;
          _catchingUp = 0;
          _setSync((s) => s.copyWith(syncing: 0));
          reportSent(done);
        }
      }
    });
  }

  AppUser get _actor =>
      state.currentUser ??
      const AppUser(id: 'unknown', name: 'Neznan uporabnik');

  // ---------------------------------------------------------------- uporabnik

  void setCurrentUser(String userId) =>
      _commit(state.copyWith(currentUserId: userId));

  /// Poveže prijavljeni Firebase račun z zapisom o zaposlenem.
  ///
  /// Zapis o zaposlenem je ključen z Auth UID-jem, zato je zgodovina
  /// ("kdo je skeniral ta kos") vezana na pravi račun in ne več na ime,
  /// ki si ga je kdorkoli lahko izbral s seznama.
  ///
  /// Nov zaposleni je VEDNO delavec. Vloge si nihče ne sme dodeliti sam —
  /// `firestore.rules` tak zapis zavrne, ker bi si sicer lahko kdorkoli
  /// nastavil 'admin' in dobil pravico pobrisati bazo. Prvega skrbnika
  /// ročno nastavi vodja v Firestore konzoli, nato vloge ostalim ureja v
  /// aplikaciji (Nastavitve → Zaposleni).
  void bindAuthUser({
    required String uid,
    required String email,
    String? displayName,
  }) {
    // Po odjavi in ponovni prijavi je poslušalec baze lahko mrtev (glej
    // [_watchRemote]) — brez tega bi telefon do ponovnega zagona videl samo
    // zastarele podatke.
    if (_loaded && _remoteSub == null) _watchRemote();
    scheduleMicrotask(() {
      if (mounted) unawaited(recoverUnsent());
    });

    final existing = state.user(uid);

    if (existing != null) {
      if (existing.email == email) {
        _commit(state.copyWith(currentUserId: uid));
        return;
      }
      final users = [...state.users];
      users[users.indexWhere((u) => u.id == uid)] =
          existing.copyWith(email: email);
      _commit(state.copyWith(users: users, currentUserId: uid));
      return;
    }

    final user = AppUser(
      id: uid,
      name: displayName == null || displayName.trim().isEmpty
          ? _nameFromEmail(email)
          : displayName.trim(),
      email: email,
      role: UserRole.worker,
    );
    _commit(state.copyWith(
      users: [...state.users, user],
      currentUserId: uid,
    ));
  }

  /// Ob odjavi — dejansko odjavo opravi [AuthService].
  void clearCurrentUser() => _commit(state.copyWith(clearCurrentUser: true));

  /// "marko.novak@..." → "Marko Novak", dokler si imena ne popravi sam.
  static String _nameFromEmail(String email) {
    final local = email.split('@').first.replaceAll(RegExp(r'[._\-]+'), ' ');
    final words = local.split(' ').where((w) => w.isNotEmpty).toList();
    if (words.isEmpty) return 'Zaposleni';
    return words
        .map((w) => w[0].toUpperCase() + w.substring(1).toLowerCase())
        .join(' ');
  }

  void upsertUser(AppUser user) {
    final list = [...state.users];
    final i = list.indexWhere((u) => u.id == user.id);
    if (i >= 0) {
      list[i] = user;
    } else {
      list.add(user);
    }
    _commit(state.copyWith(users: list));
  }

  AppUser createUser(String name, UserRole role) {
    final user = AppUser(id: _uuid.v4(), name: name, role: role);
    upsertUser(user);
    return user;
  }

  // ----------------------------------------------------------------- stranke

  Customer createCustomer({
    required CustomerType type,
    required String name,
    String phone = '',
    String email = '',
    String address = '',
    String city = '',
    String postalCode = '',
    String taxId = '',
    String contactPerson = '',
    double defaultDiscountPercent = 0,
    String notes = '',
  }) {
    final c = Customer(
      id: _uuid.v4(),
      type: type,
      name: name.trim(),
      phone: phone.trim(),
      email: email.trim(),
      address: address.trim(),
      city: city.trim(),
      postalCode: postalCode.trim(),
      taxId: taxId.trim(),
      contactPerson: contactPerson.trim(),
      defaultDiscountPercent: defaultDiscountPercent,
      notes: notes.trim(),
      createdAt: DateTime.now(),
    );
    _commit(state.copyWith(customers: [...state.customers, c]));
    return c;
  }

  /// [base] je zapis, kot ga je zaslon prejel ob odprtju: uveljavijo se samo
  /// polja, ki jih je uporabnik spremenil, na najnovejšem zapisu (glej
  /// [mergeEdit]). Brez [base] se zapis zamenja v celoti.
  void updateCustomer(Customer customer, {Customer? base}) {
    final list = [...state.customers];
    final i = list.indexWhere((c) => c.id == customer.id);
    if (i < 0) return;
    if (base != null) {
      final current = list[i];
      final merged = mergeEdit(current.toJson(), base.toJson(), customer.toJson());
      customer = jsonEquals(merged, current.toJson())
          ? current
          : Customer.fromJson(merged);
    }
    final oldAddress = state.customers[i].fullAddress;
    list[i] = customer;

    // Podvojene podatke na naročilih držimo usklajene. Naročilo z drugim
    // naslovom (izbranim ob vnosu) svojega obdrži.
    final orders = state.orders
        .map((o) => o.customerId == customer.id
            ? o.copyWith(
                customerName: customer.name,
                customerPhone: customer.phone,
                customerAddress: o.customerAddress == oldAddress
                    ? customer.fullAddress
                    : o.customerAddress,
              )
            : o)
        .toList();
    _commit(state.copyWith(customers: list, orders: orders));
  }

  /// Naslov, vpisan ob naročilu, si zapomni pri stranki: prvi postane naslov
  /// profila, naslednji so na izbiro. Obstoječega naslova nikoli ne zamenja.
  void rememberAddress(String customerId, CustomerAddress address) {
    final c = state.customer(customerId);
    if (c == null || address.street.trim().isEmpty) return;
    if (c.address.trim().isEmpty) {
      updateCustomer(
        c.copyWith(
          address: address.street.trim(),
          postalCode: address.postalCode.trim(),
          city: address.city.trim(),
        ),
        base: c,
      );
      return;
    }
    final key = foldForSearch(address.full);
    final known = [c.mainAddress, ...c.otherAddresses];
    if (known.any((a) => foldForSearch(a.full) == key)) return;
    updateCustomer(
      c.copyWith(otherAddresses: [...c.otherAddresses, address]),
      base: c,
    );
  }

  // ---------------------------------------------------------------- naročila

  /// Ustvari naročilo in zanj takoj generira vse kose z QR ID-ji.
  WorkOrder createOrder({
    required Customer customer,
    required OrderLocation location,
    required OrderChannel channel,
    required HandoverMode handover,
    required int itemCount,
    DateTime? pickupAt,
    DateTime? pickupWindowEnd,
    DateTime? deliveryAt,
    DateTime? deliveryWindowEnd,
    DateTime? dueAt,
    double deliveryFee = 0,
    String notes = '',
    List<String> conditions = const [],
    int? reservedSeq,
    String? address,
  }) {
    // [reservedSeq] dodeli strežnik (glej [reserveOrderSeq]). Brez njega
    // (testi, shrambe brez strežnika) vzamemo naslednjo številko iz svojega
    // števca, vendar nikoli take, ki je naročilo že ima.
    final seq = reservedSeq ?? _nextOrderSeq(location);
    if (state.order(buildOrderId(location, seq)) != null) {
      throw StateError('Naročilo ${buildOrderId(location, seq)} že obstaja');
    }
    final id = buildOrderId(location, seq);
    final now = DateTime.now();

    // Vsako novo naročilo začne v zavihku "Naročila": v "Čaka pranje" gre
    // šele s potrditvijo fizičnega prevzema (V8 §2) — tudi Pripeljano. Tisk
    // ali ponatis etikete statusa nikoli ne spremeni.
    const startStatus = RugStatus.awaitingPickup;

    final order = WorkOrder(
      id: id,
      location: location,
      channel: channel,
      handover: handover,
      status: OrderStatus.scheduledPickup,
      customerId: customer.id,
      customerName: customer.name,
      customerPhone: customer.phone,
      customerAddress: address ?? customer.fullAddress,
      itemCount: itemCount,
      pickupAt: pickupAt,
      pickupWindowEnd: pickupWindowEnd,
      deliveryAt: deliveryAt,
      deliveryWindowEnd: deliveryAt == null ? null : deliveryWindowEnd,
      dueAt: dueAt,
      deliveryFee: deliveryFee,
      notes: notes.trim(),
      createdAt: now,
      createdByName: _actor.name,
      lastItemIndex: itemCount,
    );

    final items = <RugItem>[
      for (var n = 1; n <= itemCount; n++)
        RugItem(
          id: '$id-$n',
          orderId: id,
          index: n,
          ofTotal: itemCount,
          status: startStatus,
          condition: n <= conditions.length ? conditions[n - 1] : '',
          history: [
            StatusEvent(
              status: startStatus,
              at: now,
              userId: _actor.id,
              userName: _actor.name,
              note: 'Naročilo ustvarjeno',
            ),
          ],
        ),
    ];

    _commit(state.copyWith(
      orders: [...state.orders, order],
      items: [...state.items, ...items],
      // Števec v pomnilniku nikoli ne pade; v bazo ga piše samo strežnik.
      nextOrderSeqLjubljana: location == OrderLocation.ljubljana
          ? math.max(seq + 1, state.nextOrderSeqLjubljana)
          : null,
      nextOrderSeqMaribor: location == OrderLocation.maribor
          ? math.max(seq + 1, state.nextOrderSeqMaribor)
          : null,
      nextOrderSeqCelje: location == OrderLocation.celje
          ? math.max(seq + 1, state.nextOrderSeqCelje)
          : null,
      nextOrderSeqDolenjska: location == OrderLocation.dolenjska
          ? math.max(seq + 1, state.nextOrderSeqDolenjska)
          : null,
    ));
    return order;
  }

  /// Strežnik dodeli številko za novo naročilo; podajte jo v [createOrder]
  /// kot `reservedSeq`. Brez povezave vrže napako: številke ne sme izdati
  /// telefon sam, sicer jo lahko hkrati dobi tudi drug telefon.
  Future<int> reserveOrderSeq(OrderLocation location) =>
      _store.reserveOrderSeq(location, localNext: _nextOrderSeq(location));

  /// Vedno za najvišjo znano številko: vrzeli izbrisanih naročil se ne
  /// zapolnjujejo, tudi če bi števec kdaj zaostal.
  int _nextOrderSeq(OrderLocation location) {
    var next = state.nextOrderSeq(location);
    for (final o in state.orders) {
      final n = orderSeqOf(location, o.id);
      if (n != null && n >= next) next = n + 1;
    }
    return next;
  }

  /// Strežnik dodeli številko za nov kos obstoječega naročila; podajte jo v
  /// [addItemToOrder] kot `index`.
  Future<int> reserveItemIndex(String orderId) =>
      _store.reserveItemIndex(orderId, localNext: _nextItemIndex(orderId));

  /// Prva številka kosa, ki je v tem naročilu ni imel še noben kos — tudi
  /// odstranjen ne (`lastItemIndex`).
  int _nextItemIndex(String orderId) {
    var highest = state.order(orderId)?.lastItemIndex ?? 0;
    for (final i in state.itemsOf(orderId)) {
      if (i.index > highest) highest = i.index;
    }
    return highest + 1;
  }

  /// [base] je naročilo, kot ga je zaslon prejel ob odprtju: uveljavijo se
  /// samo polja, ki jih je uporabnik spremenil, na najnovejšem naročilu (glej
  /// [mergeEdit]). Brez tega bi shranjevanje zaslona, ki je bil odprt med
  /// delom drugih, povozilo status, arhiv, Klicano in V kombi nazaj na stanje
  /// ob odprtju. Brez [base] se naročilo zamenja v celoti.
  void updateOrder(WorkOrder order, {WorkOrder? base}) {
    final list = [...state.orders];
    final i = list.indexWhere((o) => o.id == order.id);
    if (i < 0) return;
    if (base != null) {
      final current = list[i];
      final merged = mergeEdit(current.toJson(), base.toJson(), order.toJson());
      order = jsonEquals(merged, current.toJson())
          ? current
          : WorkOrder.fromJson(merged);
    }
    list[i] = order;
    _commit(state.copyWith(orders: list));
  }

  /// Izbriše odprto naročilo skupaj z vsemi njegovimi kosi (napačen vnos,
  /// podvojeno naročilo). Vrne false, če naročila ni ali je že zaključeno.
  ///
  /// Zaključeno naročilo se ne briše: hrani dokazilo o vračilu (podpis), zaradi
  /// katerega aplikacija sploh obstaja. Števec številk se ne zmanjša — natisnjena
  /// etiketa izbrisanega naročila je lahko še na preprogi, zato se številka ne
  /// sme ponovno uporabiti za drugo stranko.
  bool deleteOrder(String orderId) {
    final order = state.order(orderId);
    if (order == null || !order.status.isOpen) return false;
    _commit(state.copyWith(
      orders: state.orders.where((o) => o.id != orderId).toList(),
      items: state.items.where((i) => i.orderId != orderId).toList(),
    ));
    return true;
  }

  /// Moves an open order to the archive: it disappears from every tab,
  /// counter, alert and statistic, but nothing is deleted — items, prices,
  /// history and QR codes stay, and the order status is still derived from
  /// the items.
  ///
  /// Meant for old orders that were handed back in practice but never
  /// completed in the app. A completed order is not archived: it is already in
  /// no list, and archiving would only subtract its revenue from the
  /// statistics. Returns false if the order doesn't exist, is already
  /// archived or is completed.
  bool archiveOrder(String orderId) {
    final order = state.order(orderId);
    if (order == null || order.isArchived || !order.status.isOpen) return false;
    updateOrder(order.copyWith(archivedAt: DateTime.now()));
    return true;
  }

  /// Restores an archived order to the workflow (archived by mistake). The
  /// order is exactly as it was: same status, items, V kombi and Klicano.
  bool unarchiveOrder(String orderId) {
    final order = state.order(orderId);
    if (order == null || !order.isArchived) return false;
    updateOrder(order.copyWith(clearArchivedAt: true));
    return true;
  }

  /// Dodaj kos obstoječemu naročilu (stranka je prinesla še eno preprogo).
  ///
  /// [index] je številka, ki jo je dodelil strežnik ([reserveItemIndex]); brez
  /// nje se vzame prva, ki je v naročilu še ni imel noben kos. Številka NI
  /// enaka številu kosov: po odstranitvi kosa "-2" iz treh bi `število + 1`
  /// dalo že obstoječi "-3" in ga povozilo.
  RugItem addItemToOrder(String orderId, {int? index}) {
    final order = state.order(orderId);
    if (order == null) throw StateError('Naročilo $orderId ne obstaja');
    final existing = state.itemsOf(orderId);
    final total = existing.length + 1;
    final number = index ?? _nextItemIndex(orderId);
    if (existing.any((i) => i.id == '$orderId-$number')) {
      throw StateError('Kos $orderId-$number že obstaja');
    }
    final now = DateTime.now();

    final renumbered =
        existing.map((i) => i.copyWith(ofTotal: total)).toList();
    // Če naročilo še ni prišlo v proces, tudi nov kos počaka z ostalimi.
    final startStatus = existing.every((i) => i.status == RugStatus.awaitingPickup)
        ? RugStatus.awaitingPickup
        : RugStatus.awaitingWash;
    final fresh = RugItem(
      id: '$orderId-$number',
      orderId: orderId,
      index: number,
      ofTotal: total,
      status: startStatus,
      history: [
        StatusEvent(
          status: startStatus,
          at: now,
          userId: _actor.id,
          userName: _actor.name,
          note: 'Kos dodan naknadno',
        ),
      ],
    );

    final items = [
      ...state.items.where((i) => i.orderId != orderId),
      ...renumbered,
      fresh,
    ];
    final orders = [...state.orders];
    final oi = orders.indexWhere((o) => o.id == orderId);
    orders[oi] = order.copyWith(
      itemCount: total,
      lastItemIndex: math.max(number, order.lastItemIndex ?? 0),
    );

    _commit(_recompute(
      state.copyWith(items: items, orders: orders),
      orderId,
    ));
    return fresh;
  }

  /// Odstrani kos iz naročila (npr. napačno štetje ob sprejemu).
  ///
  /// ID-ji preostalih kosov ostanejo nespremenjeni — že natisnjena QR
  /// etiketa se ne sme premakniti na drug kos — spremeni se le `ofTotal`,
  /// da nalepke in napredek spet kažejo pravilno skupno število.
  void removeItemFromOrder(String itemId) {
    final item = state.item(itemId);
    if (item == null) return;
    final order = state.order(item.orderId);
    if (order == null) return;

    final remaining =
        state.itemsOf(item.orderId).where((i) => i.id != itemId).toList();
    if (remaining.isEmpty) {
      throw StateError('Naročilo mora imeti vsaj en kos.');
    }
    final total = remaining.length;
    final renumbered =
        remaining.map((i) => i.copyWith(ofTotal: total)).toList();

    final items = [
      ...state.items.where((i) => i.orderId != item.orderId),
      ...renumbered,
    ];
    final orders = [...state.orders];
    final oi = orders.indexWhere((o) => o.id == item.orderId);
    // Številka odstranjenega kosa se zapomni, da je ne dobi nov kos (tudi pri
    // naročilih iz časa pred `lastItemIndex`).
    orders[oi] = order.copyWith(
      itemCount: total,
      lastItemIndex: _nextItemIndex(item.orderId) - 1,
    );

    _commit(_recompute(
      state.copyWith(items: items, orders: orders),
      item.orderId,
    ));
  }

  /// Preproge smo pobrali pri stranki — vse čakajo na pranje.
  void markOrderPickedUp(String orderId, {String note = 'Prevzeto pri stranki'}) {
    final now = DateTime.now();
    final items = state.items.map((i) {
      if (i.orderId != orderId || i.status != RugStatus.awaitingPickup) return i;
      return i.copyWith(
        status: RugStatus.awaitingWash,
        history: [..._event(i, RugStatus.awaitingWash, now, note)],
      );
    }).toList();
    _commit(_recompute(state.copyWith(items: items), orderId));
  }

  /// Potrditev fizičnega prevzema (V8 §2): doplačila, ki jih delavec dejansko
  /// vidi, se zapišejo na naročilo (Vnos/Iznos) in na kose (Urin/Dlake), šele
  /// nato kosi preidejo v Čaka pranje. Hitri obračun jih pozneje samo pokaže
  /// že označena in izračuna Urin po izmerjenih m².
  void confirmPickup(
    String orderId, {
    List<AppliedExtra> orderExtras = const [],
    Map<String, List<AppliedExtra>> itemExtras = const {},
    String note = 'Prevzeto pri stranki',
  }) {
    final order = state.order(orderId);
    if (order == null) return;
    final now = DateTime.now();

    final items = state.items.map((i) {
      if (i.orderId != orderId || i.status != RugStatus.awaitingPickup) return i;
      return i.copyWith(
        status: RugStatus.awaitingWash,
        extras: itemExtras[i.id] ?? i.extras,
        history: [..._event(i, RugStatus.awaitingWash, now, note)],
      );
    }).toList();
    final orders = state.orders
        .map((o) => o.id == orderId ? o.copyWith(orderExtras: orderExtras) : o)
        .toList();
    _commit(_recompute(state.copyWith(items: items, orders: orders), orderId));
  }

  /// Stranko smo poklicali (osebni prevzem): prvi klic se zabeleži, ponovni
  /// ne prepiše časa — vrstica kaže "Klicano 6. 10. 14:30".
  ///
  /// Kliče ga vsak vstopni kanal za klic (seznam Pripravljeno, podrobnosti
  /// naročila), zato sam preveri, da je klic sploh pomemben: samo naročilo, ki
  /// čaka stranko, ima Klicano — drugje bi `_recompute` zapis tako ali tako
  /// pobrisal.
  void markCalled(String orderId) {
    final order = state.order(orderId);
    if (order == null || order.calledAt != null || order.isArchived) return;
    if (order.status != OrderStatus.awaitingCollection) return;
    updateOrder(order.copyWith(calledAt: DateTime.now()));
  }

  /// Dogovorjen termin vračila (ko stranko pokličemo in se zmenimo za dan in
  /// uro) ali, ko je [start] null, njegova odstranitev.
  ///
  /// Status se ne spremeni in novega statusa ni: naročilo je do dogovorjenega
  /// dne v Pripravljeno, ta dan pa se samo pokaže v Dostavah
  /// (`WorkOrder.isDeliveryDay`). Ker se premik izpelje iz datuma, ga sprememba
  /// datuma sama prestavi, odstranjen termin pa naročila ne premakne nikamor.
  ///
  /// Samo za naročila, ki jih vračamo mi — pri "Stranka pride po preproge" ta
  /// logika ne velja. [end] je konec časovnega okna istega dne; neveljaven
  /// (pred začetkom ali drug dan) se zavrže. Vrne false, če termin ni bil
  /// zapisan.
  bool setReturnTerm(String orderId, {DateTime? start, DateTime? end}) {
    final order = state.order(orderId);
    if (order == null || !order.isActive) return false;
    if (order.handover != HandoverMode.weDeliver) return false;

    if (start == null) {
      updateOrder(order.copyWith(
        clearDeliveryAt: true,
        clearDeliveryWindowEnd: true,
        clearVanOrder: order.inVanAt == null,
      ));
      return true;
    }
    final validEnd = end != null && !end.isBefore(start) && _sameDay(start, end);
    updateOrder(order.copyWith(
      deliveryAt: start,
      deliveryWindowEnd: validEnd ? end : null,
      clearDeliveryWindowEnd: !validEnd,
      // Nov dan je nova pot: star ročni vrstni red ne sme prehiteti ostalih.
      clearVanOrder: order.inVanAt == null && !_sameDay(order.deliveryAt, start),
    ));
    return true;
  }

  static bool _sameDay(DateTime? a, DateTime? b) =>
      a != null &&
      b != null &&
      a.year == b.year &&
      a.month == b.month &&
      a.day == b.day;

  /// Naročilo za dostavo gre v kombi → prestavi se v zavihek Dostave. Dobi
  /// mesto po ID-ju; šele ko uporabnik ročno uredi vrstni red (`reorderVan`),
  /// dobi številko `vanOrder` in se novo naročilo uvrsti za ročno urejena.
  ///
  /// To je ročna pot za naročila brez dogovorjenega termina; kombi ni pogoj za
  /// Dostave (glej [setReturnTerm]).
  void sendToVan(String orderId) {
    final order = state.order(orderId);
    if (order == null || order.status != OrderStatus.awaitingDelivery) return;
    if (order.inVanAt != null) return;
    updateOrder(order.copyWith(inVanAt: DateTime.now()));
  }

  /// Ročni vrstni red v Dostavah (V10 §3). [orderedIds] so naročila, kot jih
  /// vidi uporabnik, v novem vrstnem redu — pri filtriranem seznamu (npr. samo
  /// MB) je to podmnožica. Zasedejo natanko tista mesta v celotnem vrstnem
  /// redu, ki so jih imela prej, zato ostalih regij ne premešajo.
  void reorderVan(List<String> orderedIds) {
    final now = DateTime.now();
    final rank = _mergedRanks(
      sortedForVan(state.orders.where((o) => o.isInDeliveries(now))),
      orderedIds,
    );
    if (rank == null) return;
    _commit(state.copyWith(orders: [
      for (final o in state.orders)
        rank.containsKey(o.id) ? o.copyWith(vanOrder: rank[o.id]) : o,
    ]));
  }

  /// Ročni vrstni red v zavihku Naročila; enaka pravila kot [reorderVan].
  void reorderIntake(List<String> orderedIds) {
    final rank = _mergedRanks(
      sortedForIntake(state.orders.where(
        (o) => OrderPhase.intake.containsOrder(o, state.itemsOf(o.id)),
      )),
      orderedIds,
    );
    if (rank == null) return;
    _commit(state.copyWith(orders: [
      for (final o in state.orders)
        rank.containsKey(o.id) ? o.copyWith(intakeOrder: rank[o.id]) : o,
    ]));
  }

  /// Mesta vseh kartic, ko je na prikazanih [orderedIds] (lahko samo ena
  /// regija) uporabnik spremenil vrstni red: prikazane zasedejo svoja prejšnja
  /// mesta v novem redu, ostale se ne premaknejo.
  Map<String, int>? _mergedRanks(
    List<WorkOrder> current,
    List<String> orderedIds,
  ) {
    final all = [for (final o in current) o.id];
    final moved = orderedIds.where(all.contains).toList();
    final slots = [
      for (var i = 0; i < all.length; i++)
        if (moved.contains(all[i])) i,
    ];
    if (slots.length != moved.length) return null;
    final merged = [...all];
    for (var k = 0; k < moved.length; k++) {
      merged[slots[k]] = moved[k];
    }
    return {for (var i = 0; i < merged.length; i++) merged[i]: i};
  }

  /// Undo: naročilo ni šlo v kombi — nazaj v Pripravljeno.
  void removeFromVan(String orderId) {
    final order = state.order(orderId);
    if (order == null || order.inVanAt == null) return;
    updateOrder(order.copyWith(clearInVanAt: true));
  }

  // ---------------------------------------------------------------- preproge

  List<StatusEvent> _event(
    RugItem item,
    RugStatus status,
    DateTime at,
    String note,
  ) =>
      [
        ...item.history,
        StatusEvent(
          status: status,
          at: at,
          userId: _actor.id,
          userName: _actor.name,
          note: note,
        ),
      ];

  void _saveItem(RugItem updated) {
    final items = [...state.items];
    final i = items.indexWhere((e) => e.id == updated.id);
    if (i < 0) return;
    items[i] = updated;
    _commit(_recompute(state.copyWith(items: items), updated.orderId));
  }

  /// Kaj se zgodi ob skeniranju: naslednji korak v proizvodnji.
  ///
  /// Vrne nov status ali null, če koraka ni mogoče izvesti samodejno
  /// (npr. potrebni so mere ali potrditev cene).
  RugStatus? nextStatusFor(RugItem item) => switch (item.status) {
        // Prevzem ni samodejen korak: zahteva potrditev z doplačili
        // (`confirmPickup`), skeniranje ali tisk ga ne smeta preskočiti.
        RugStatus.awaitingPickup => null,
        RugStatus.awaitingWash => RugStatus.drying,
        // Naslednja koraka zahtevata vnos — obravnava ju UI.
        RugStatus.drying => null,
        RugStatus.finishing => null,
        RugStatus.ready => null,
        RugStatus.returned => null,
      };

  /// Premakne kos za en korak naprej, kadar vnos ni potreben.
  bool advance(String itemId, {String note = ''}) {
    final item = state.item(itemId);
    if (item == null) return false;
    // An archived order is out of the workflow — a scan must not move it.
    if (state.order(item.orderId)?.isArchived ?? false) return false;
    final next = nextStatusFor(item);
    if (next == null) return false;
    _saveItem(item.copyWith(
      status: next,
      history: _event(item, next, DateTime.now(), note),
    ));
    return true;
  }

  /// Undo zadnjega samodejnega premika (po skeniranju): kos se vrne v
  /// prejšnji status, zadnji dogodek zgodovine pa se izbriše, da v zgodovini
  /// ne ostane šum. Vrne false, če kosa ni mogoče vrniti.
  bool undoAdvance(String itemId) {
    final item = state.item(itemId);
    if (item == null || item.history.length < 2) return false;
    final history = item.history.sublist(0, item.history.length - 1);
    _saveItem(item.copyWith(status: history.last.status, history: history));
    return true;
  }

  /// Korak "iz sušilnice": mere + vrsta → izračun m² in osnovne cene.
  void setMeasurements(
    String itemId, {
    double? widthCm,
    double? lengthCm,
    double? manualM2,
    required RugType rugType,
    String notes = '',
  }) {
    final item = state.item(itemId);
    if (item == null) return;
    final updated = item.copyWith(
      status: RugStatus.finishing,
      widthCm: widthCm,
      lengthCm: lengthCm,
      manualM2: manualM2,
      clearManualM2: manualM2 == null,
      rugTypeId: rugType.id,
      rugTypeName: rugType.name,
      pricePerM2: rugType.pricePerM2,
      minChargeM2: rugType.minChargeM2,
      notes: notes,
      history: _event(
        item,
        RugStatus.finishing,
        DateTime.now(),
        'Mere in vrsta vnesene',
      ),
    );
    _saveItem(updated);
  }

  /// Končno sesanje: doplačila, popust, potrditev cene → Pripravljeno.
  void finishItem(
    String itemId, {
    required List<AppliedExtra> extras,
    required double discountPercent,
    double? priceOverride,
    String notes = '',
  }) {
    final item = state.item(itemId);
    if (item == null) return;
    final withPricing = item.copyWith(
      extras: extras,
      discountPercent: discountPercent,
      notes: notes,
    );
    final finalPrice = priceOverride ?? withPricing.computedPrice;
    _saveItem(withPricing.copyWith(
      status: RugStatus.ready,
      confirmedPrice: finalPrice,
      history: _event(
        item,
        RugStatus.ready,
        DateTime.now(),
        'Cena potrjena: ${finalPrice.toStringAsFixed(2)} €',
      ),
    ));
  }

  /// Hitri obračun (v3 spec §3/§4): mere, vrsta, doplačila in cena v enem
  /// koraku, naravnost iz Sušenja v Pripravljeno — brez postanka na
  /// "Mere in cena", da se ta status ne pokaže kot ločena čakalna vrsta.
  /// [setMeasurements] in [finishItem] ostajata za urejanje že izmerjenih
  /// kosov (npr. ročni popravek statusa nazaj na "Mere in cena").
  void finishRugFromDrying(
    String itemId, {
    double? widthCm,
    double? lengthCm,
    double? manualM2,
    required RugType rugType,
    required List<AppliedExtra> extras,
    required double discountPercent,
    double? priceOverride,
    String notes = '',
  }) {
    final item = state.item(itemId);
    if (item == null) return;
    final measured = item.copyWith(
      widthCm: widthCm,
      lengthCm: lengthCm,
      manualM2: manualM2,
      clearManualM2: manualM2 == null,
      rugTypeId: rugType.id,
      rugTypeName: rugType.name,
      pricePerM2: rugType.pricePerM2,
      minChargeM2: rugType.minChargeM2,
      extras: extras,
      discountPercent: discountPercent,
      notes: notes,
    );
    final finalPrice = priceOverride ?? measured.computedPrice;
    _saveItem(measured.copyWith(
      status: RugStatus.ready,
      confirmedPrice: finalPrice,
      history: _event(
        item,
        RugStatus.ready,
        DateTime.now(),
        'Hitri obračun potrjen: ${finalPrice.toStringAsFixed(2)} €',
      ),
    ));
  }

  /// Popravek že obračunanega kosa: vrsta, mere, doplačila, popust in končna
  /// cena. Status se ne spremeni (kos ne gre nazaj v Sušenje), površina, osnova
  /// in obračun naročila se izpeljejo iz kosa, zato se osvežijo sami.
  ///
  /// [extras] in [discountPercent] ostaneta, kot sta bila, če nista podana.
  /// V zgodovino se zapiše samo, kar se je res spremenilo; popravek brez
  /// sprememb ne naredi ničesar. Vrnjenega kosa ni mogoče popraviti.
  void editItemPricing(
    String itemId, {
    double? widthCm,
    double? lengthCm,
    double? manualM2,
    required RugType rugType,
    List<AppliedExtra>? extras,
    double? discountPercent,
    required double price,
  }) {
    final item = state.item(itemId);
    if (item == null || item.status == RugStatus.returned) return;
    final updated = item.copyWith(
      widthCm: widthCm,
      lengthCm: lengthCm,
      manualM2: manualM2,
      clearManualM2: manualM2 == null,
      rugTypeId: rugType.id,
      rugTypeName: rugType.name,
      pricePerM2: rugType.pricePerM2,
      minChargeM2: rugType.minChargeM2,
      extras: extras,
      discountPercent: discountPercent,
      confirmedPrice: price,
    );

    String extrasKey(List<AppliedExtra> list) =>
        (list.map((e) => '${e.name}|${e.kind.name}|${e.value}').toList()
              ..sort())
            .join(';');

    final changes = [
      if (updated.rugTypeId != item.rugTypeId ||
          updated.pricePerM2 != item.pricePerM2 ||
          updated.minChargeM2 != item.minChargeM2)
        'vrsta',
      if (updated.widthCm != item.widthCm ||
          updated.lengthCm != item.lengthCm ||
          updated.manualM2 != item.manualM2)
        'mere',
      if (extrasKey(updated.extras) != extrasKey(item.extras)) 'doplačila',
      if (updated.discountPercent != item.discountPercent) 'popust',
      if ((price - item.price).abs() > 0.004) 'cena',
    ];
    if (changes.isEmpty) return;

    _saveItem(updated.copyWith(
      history: _event(
        item,
        item.status,
        DateTime.now(),
        'Popravljeno (${changes.join(', ')}): ${price.toStringAsFixed(2)} €',
      ),
    ));
  }

  /// Preproga ni bila dovolj čista — nazaj v pranje.
  void sendBackToWash(String itemId, String reason) {
    final item = state.item(itemId);
    if (item == null) return;
    _saveItem(item.copyWith(
      status: RugStatus.awaitingWash,
      clearConfirmedPrice: true,
      history: _event(
        item,
        RugStatus.awaitingWash,
        DateTime.now(),
        reason.isEmpty ? 'Ponovno pranje' : 'Ponovno pranje: $reason',
      ),
    ));
  }

  /// Ročni popravek statusa (napačno skeniranje). Namenjeno administratorju.
  void overrideStatus(String itemId, RugStatus status, String reason) {
    final item = state.item(itemId);
    if (item == null) return;
    _saveItem(item.copyWith(
      status: status,
      history: _event(item, status, DateTime.now(), 'Ročni popravek: $reason'),
    ));
  }

  void updateItemNotes(String itemId, {String? notes, String? condition}) {
    final item = state.item(itemId);
    if (item == null) return;
    _saveItem(item.copyWith(notes: notes, condition: condition));
  }

  // ----------------------------------------------------------------- vračilo

  /// Zaključi naročilo: vsi kosi vrnjeni, dokazilo shranjeno.
  void completeReturn(String orderId, ReturnProof proof) {
    final now = proof.returnedAt;
    final items = state.items.map((i) {
      if (i.orderId != orderId) return i;
      return i.copyWith(
        status: RugStatus.returned,
        history: _event(
          i,
          RugStatus.returned,
          now,
          proof.isOverride
              ? 'Vrnjeno brez podpisa: ${proof.overrideReason}'
              : 'Vrnjeno in podpisano',
        ),
      );
    }).toList();

    final orders = [...state.orders];
    final oi = orders.indexWhere((o) => o.id == orderId);
    if (oi >= 0) {
      orders[oi] = orders[oi].copyWith(
        status: OrderStatus.completed,
        completedAt: now,
        returnProof: proof,
      );
    }
    _commit(state.copyWith(items: items, orders: orders));
  }

  // ------------------------------------------------------------------ cenik

  void upsertRugType(RugType type) {
    final list = [...state.rugTypes];
    final i = list.indexWhere((t) => t.id == type.id);
    if (i >= 0) {
      list[i] = type;
    } else {
      list.add(type);
    }
    _commit(state.copyWith(rugTypes: list));
  }

  RugType createRugType(String name, double pricePerM2, double minChargeM2) {
    final t = RugType(
      id: _uuid.v4(),
      name: name,
      pricePerM2: pricePerM2,
      minChargeM2: minChargeM2,
    );
    upsertRugType(t);
    return t;
  }

  /// Kosi ob izmeri prevzamejo ime in ceno vrste v svoja polja, zato brisanje
  /// šifranta ne spremeni že obračunanih kosov.
  void deleteRugType(String id) {
    _commit(state.copyWith(
      rugTypes: state.rugTypes.where((t) => t.id != id).toList(),
    ));
  }

  void upsertExtraTemplate(ExtraTemplate template) {
    final list = [...state.extraTemplates];
    final i = list.indexWhere((t) => t.id == template.id);
    if (i >= 0) {
      list[i] = template;
    } else {
      list.add(template);
    }
    _commit(state.copyWith(extraTemplates: list));
  }

  ExtraTemplate createExtraTemplate(
    String name,
    ExtraKind kind,
    double value, {
    List<double> choices = const [],
  }) {
    final t = ExtraTemplate(
      id: _uuid.v4(),
      name: name,
      kind: kind,
      value: value,
      choices: choices,
    );
    upsertExtraTemplate(t);
    return t;
  }

  /// Kosi ob obračunu prevzamejo doplačilo v svoja polja, zato brisanje
  /// šifranta ne spremeni že obračunanih kosov.
  void deleteExtraTemplate(String id) {
    _commit(state.copyWith(
      extraTemplates: state.extraTemplates.where((t) => t.id != id).toList(),
    ));
  }

  // -------------------------------------------------------------- izpeljava

  /// Status, ki ga naročilo mora imeti glede na svoje kose, ali null, če ga ne
  /// izpeljujemo (preklicano naročilo, naročilo brez kosov).
  ///
  /// Edino mesto, kjer se status naročila izračuna: uporabljata ga
  /// [_recompute] (ob spremembi) in [_withDerivedStatus] (ob prejemu).
  static OrderStatus? derivedStatus(WorkOrder order, List<RugItem> items) {
    if (order.status == OrderStatus.cancelled || items.isEmpty) return null;
    if (items.every((i) => i.status == RugStatus.returned)) {
      return OrderStatus.completed;
    }
    if (items.every((i) =>
        i.status == RugStatus.ready || i.status == RugStatus.returned)) {
      return order.handover == HandoverMode.customerCollects
          ? OrderStatus.awaitingCollection
          : OrderStatus.awaitingDelivery;
    }
    if (items.every((i) => i.status == RugStatus.awaitingPickup)) {
      return OrderStatus.scheduledPickup;
    }
    return OrderStatus.inProduction;
  }

  /// Status naročila je vedno posledica stanja kosov, nikoli ročno nastavljen.
  AppState _recompute(AppState s, String orderId) {
    final orders = [...s.orders];
    final oi = orders.indexWhere((o) => o.id == orderId);
    if (oi < 0) return s;
    final order = orders[oi];

    final items = s.itemsOf(orderId);
    final next = derivedStatus(order, items);
    if (next == null) return s;

    DateTime? readyAt = order.readyAt;
    if (next == OrderStatus.awaitingCollection ||
        next == OrderStatus.awaitingDelivery) {
      readyAt ??= DateTime.now();
    } else if (next != OrderStatus.completed) {
      readyAt = null;
    }

    // Kombi in klic veljata samo, dokler je naročilo pripravljeno za predajo:
    // če se kos vrne v pranje, mora naročilo ob naslednji pripravljenosti spet
    // skozi V kombi / Pokliči.
    final keepVan = next == OrderStatus.awaitingDelivery;
    final keepCall = next.isHandoverReady || next == OrderStatus.completed;
    // Ročno mesto v zavihku Naročila velja, dokler je naročilo tam.
    final keepIntake = next == OrderStatus.scheduledPickup;

    if (next == order.status &&
        readyAt == order.readyAt &&
        (keepVan || order.inVanAt == null) &&
        (keepCall || order.calledAt == null) &&
        (keepIntake || order.intakeOrder == null)) {
      return s;
    }
    orders[oi] = order.copyWith(
      status: next,
      readyAt: readyAt,
      clearReadyAt: readyAt == null,
      clearInVanAt: !keepVan && next != OrderStatus.completed,
      clearCalledAt: !keepCall,
      clearIntakeOrder: !keepIntake,
    );
    return s.copyWith(orders: orders);
  }
}
