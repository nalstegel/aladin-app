import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:path_provider/path_provider.dart';

import '../core/order_id.dart';
import '../models/app_user.dart';
import '../models/catalog.dart';
import '../models/customer.dart';
import '../models/enums.dart';
import '../models/order.dart';
import '../models/rug_item.dart';
import 'app_state.dart';
import 'json_diff.dart';
import 'outbox.dart';

const _uuid = Uuid();

/// Vmesnik do shrambe. Zamenjava shrambe pomeni novo izvedbo tega vmesnika.
abstract class DataStore {
  Future<AppState?> load();

  /// Shrani spremembo [previous] → [state].
  ///
  /// [previous] je stanje, iz katerega je [state] nastalo (to, kar je
  /// Repository imel tik pred spremembo). Shramba sme zapisati SAMO tisto, kar
  /// se med njima razlikuje — nikoli "vsega, kar se ji zdi spremenjeno" glede
  /// na lasten spomin. Telefon ima lahko zastarel pogled na bazo (brez
  /// signala, mrtev poslušalec), zato bi vsak zapis dokumenta, ki ga ta
  /// sprememba ni zadela, povozil delo drugih telefonov.
  Future<void> save(AppState state, {required AppState previous});

  /// Rezervira številko za novo naročilo na območju [location] in jo vrne.
  ///
  /// Številko mora dodeliti STREŽNIK: če bi jo vzel vsak telefon iz svojega
  /// števca, bi dva telefona (ali telefon brez signala) lahko izdala isto
  /// številko, drugi zapis pa bi prvo naročilo in njegove kose povozil.
  /// Brez povezave zato ne uspe (vrže napako). [localNext] je najnižja
  /// številka, ki jo telefon sam še šteje za prosto; shrambe brez strežnika
  /// jo vrnejo kar same.
  Future<int> reserveOrderSeq(OrderLocation location, {required int localNext});

  /// Enako za številko novega kosa v obstoječem naročilu (`LJ-005-4`).
  Future<int> reserveItemIndex(String orderId, {required int localNext});

  /// Tok sprememb, ki so jih naredile DRUGE naprave.
  ///
  /// Shrambe brez sinhronizacije (lokalna datoteka, pomnilnik) vrnejo prazen
  /// tok — takrat aplikacija deluje kot prej, samo brez živih posodobitev.
  ///
  /// Emitirano stanje NE vsebuje `currentUserId` — kdo je prijavljen, je
  /// stvar posamezne naprave. Za to poskrbi [Repository].
  Stream<AppState> watch() => const Stream<AppState>.empty();

  /// `true`, dokler telefon doseže strežnik, `false`, ko ga ne več.
  ///
  /// Shrambe brez strežnika vrnejo prazen tok — takrat se stanje povezave
  /// ne prikazuje.
  Stream<bool> watchConnection() => const Stream<bool>.empty();

  /// Konča se, ko strežnik potrdi vse zapise, ki na tej napravi še čakajo —
  /// tudi tiste izpred ponovnega zagona aplikacije.
  Future<void> pendingWrites() async {}

  /// Spremembe, ki jih je ta telefon naredil, strežnik pa jih ni potrdil (tudi
  /// izpred ponovnega zagona).
  List<OutboxEntry> unsent() => const [];

  /// Pošlje nepotrjene spremembe uporabnika [uid]; vrne, koliko jih je treba
  /// poskusiti znova. Kar je baza medtem spremenila, ostane v [unsent] kot
  /// `conflict`.
  Future<int> recoverUnsent(String uid) async => 0;

  /// Zaposleni je spremembo pregledal.
  void dismissUnsent(String id) {}

  /// Kopije sprememb na telefon ni mogoče zapisati.
  bool get localCopyFailing => false;

  /// Preveri [localCopyFailing], preden je kaj za zapisati.
  void checkLocalCopy() {}
}

/// Shramba v pomnilniku — uporabna v testih.
class InMemoryStore implements DataStore {
  AppState? _state;

  @override
  Future<AppState?> load() async => _state;

  @override
  Future<void> save(AppState state, {AppState? previous}) async =>
      _state = state;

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
  Stream<AppState> watch() => const Stream<AppState>.empty();

  @override
  Stream<bool> watchConnection() => const Stream<bool>.empty();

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
}

/// Lokalni zapis stanja v JSON datoteko na napravi.
class LocalStore implements DataStore {
  static const _fileName = 'aladin_data.json';
  File? _file;

  Future<File> _resolve() async {
    if (_file != null) return _file!;
    final dir = await getApplicationDocumentsDirectory();
    return _file = File('${dir.path}/$_fileName');
  }

  @override
  Future<AppState?> load() async {
    try {
      final f = await _resolve();
      if (!await f.exists()) return null;
      final raw = await f.readAsString();
      if (raw.trim().isEmpty) return null;
      return AppState.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      // Poškodovana datoteka ne sme blokirati aplikacije — začnemo na novo.
      return null;
    }
  }

  @override
  Future<void> save(AppState state, {AppState? previous}) async {
    final f = await _resolve();
    await f.writeAsString(jsonEncode(state.toJson()));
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
  Stream<AppState> watch() => const Stream<AppState>.empty();

  @override
  Stream<bool> watchConnection() => const Stream<bool>.empty();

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
}

/// Polja, ki se med [before] in [after] razlikujejo (najvišja raven).
///
/// Navadno polje dobi novo vrednost v celoti. Polje s seznamom dogodkov
/// ([appendOnlyFields], `history` kosa), ki mu je bilo samo DODANO na konec,
/// se zapiše z `arrayUnion`: če je drug telefon medtem dodal svoj dogodek, ga
/// zapis tega telefona ne zbriše, ampak doda svojega zraven. Seznam, ki mu je
/// bil odvzet rep (razveljavitev), se zapiše z `arrayRemove`. Drugi seznami
/// (doplačila) se vedno zamenjajo v celoti: `arrayUnion` bi enak element
/// pogoltnil. Polje, ki ga v [after] ni več, dobi `FieldValue.delete()`. Prazen
/// rezultat pomeni, da se dokument ni spremenil.
Map<String, Object?> changedFields(
  Map<String, dynamic> before,
  Map<String, dynamic> after, {
  Set<String> appendOnlyFields = const {'history'},
}) {
  final d = diffJson(before, after);
  final patch = <String, Object?>{};
  for (final e in d.changed.entries) {
    final old = before[e.key];
    final now = e.value;
    if (old is List && now is List && appendOnlyFields.contains(e.key)) {
      if (now.length > old.length &&
          jsonEquals(old, now.sublist(0, old.length))) {
        patch[e.key] = FieldValue.arrayUnion(now.sublist(old.length));
        continue;
      }
      if (now.length < old.length &&
          jsonEquals(now, old.sublist(0, now.length))) {
        patch[e.key] = FieldValue.arrayRemove(old.sublist(now.length));
        continue;
      }
    }
    patch[e.key] = now;
  }
  for (final k in d.removed) {
    patch[k] = FieldValue.delete();
  }
  return patch;
}

/// En zapis v bazo, s ključem (`items/1847-2`) za sporočilo o napaki.
class _Write {
  _Write(this.key, this.apply, [this.log]);
  final String key;
  final void Function(WriteBatch) apply;

  /// Zapis v zgodovini, ki gre v isti paket.
  final Map<String, dynamic>? log;
}

/// Nekateri zapisi sprememb baza ni sprejela (zapisi, ki so propadli).
class SaveFailure implements Exception {
  SaveFailure(this.keys);

  /// Dokumenti, ki jih ni bilo mogoče zapisati, npr. `items/1847-2`.
  final List<String> keys;

  @override
  String toString() => 'SaveFailure(${keys.join(', ')})';
}

/// Skupna shramba v Firebase — vsi zaposleni na vseh telefonih delijo isto
/// stanje. `currentUserId` (kdo je prijavljen na TEM telefonu) namenoma NI
/// del sinhroniziranih podatkov — prijava na enem telefonu ne sme prepisati
/// prijave na vseh ostalih. Sejo hrani Firebase Auth sam, tudi brez
/// povezave, zato je tu ni treba posebej shranjevati.
class FirestoreStore implements DataStore {
  FirestoreStore({
    FirebaseFirestore? firestore,
    FirebaseStorage? storage,
    this._outbox,
  })  : _db = firestore ?? FirebaseFirestore.instance,
        _storage = storage ?? FirebaseStorage.instance;

  /// Kopija nepotrjenih sprememb na napravi.
  final Outbox? _outbox;

  /// Zapisi v [_outbox], na katerih potrditev čaka ta seja.
  final _inFlight = <String>{};
  bool _recovering = false;

  final FirebaseFirestore _db;
  final FirebaseStorage _storage;

  /// Največ zapisov v enem paketu (Firestore jih sprejme 500).
  static const _maxBatchWrites = 400;

  /// Vsak zapis ima v paketu še svoj zapis v zgodovini.
  static const _maxLoggedWrites = 200;

  /// Naročila, katerih podpis se prav zdaj nalaga v Storage.
  final _uploading = <String>{};

  CollectionReference<Map<String, dynamic>> get _customers =>
      _db.collection('customers');
  CollectionReference<Map<String, dynamic>> get _orders =>
      _db.collection('orders');
  CollectionReference<Map<String, dynamic>> get _items =>
      _db.collection('items');
  CollectionReference<Map<String, dynamic>> get _rugTypes =>
      _db.collection('rugTypes');
  CollectionReference<Map<String, dynamic>> get _extraTemplates =>
      _db.collection('extraTemplates');
  CollectionReference<Map<String, dynamic>> get _users =>
      _db.collection('users');
  /// Zgodovina sprememb: samo dodajanje (pravila prepovedo spreminjanje in
  /// brisanje), da je ne more povoziti nobena napaka aplikacije.
  CollectionReference<Map<String, dynamic>> get _history =>
      _db.collection('history');
  DocumentReference<Map<String, dynamic>> get _counters =>
      _db.collection('meta').doc('counters');

  @override
  Future<AppState?> load() async {
    final snaps = await Future.wait([
      _customers.get(),
      _orders.get(),
      _items.get(),
      _rugTypes.get(),
      _extraTemplates.get(),
      _users.get(),
    ]);
    final counters = await _counters.get();

    // Prazen projekt (prvi zagon) — naj Repository zapiše seed podatke.
    if (snaps[0].docs.isEmpty && snaps[1].docs.isEmpty && snaps[5].docs.isEmpty) {
      // Prazen predpomnilnik ne dokazuje, da je baza prazna: telefon, ki je
      // nameščen na novo in nima signala, bi sicer v pravo bazo zapisal
      // demo podatke (in ponastavil števce naročil). Strežnik mora to
      // potrditi; brez povezave se prebere napaka, aplikacija pa pokaže
      // zaslon z napako namesto da piše.
      final confirm = await _users.get(const GetOptions(source: Source.server));
      if (confirm.docs.isEmpty) return null;
      throw StateError(
        'Predpomnilnik je prazen, baza pa ne. Poskusite znova z internetom.',
      );
    }

    final state = AppState(
      customers: snaps[0].docs.map((d) => Customer.fromJson(d.data())).toList(),
      orders: snaps[1].docs.map((d) => WorkOrder.fromJson(d.data())).toList(),
      items: snaps[2].docs.map((d) => RugItem.fromJson(d.data())).toList(),
      rugTypes: snaps[3].docs.map((d) => RugType.fromJson(d.data())).toList(),
      extraTemplates:
          snaps[4].docs.map((d) => ExtraTemplate.fromJson(d.data())).toList(),
      users: snaps[5].docs.map((d) => AppUser.fromJson(d.data())).toList(),
      nextOrderSeqLjubljana:
          (counters.data()?['nextOrderSeqLjubljana'] as num?)?.toInt() ?? 1,
      nextOrderSeqMaribor:
          (counters.data()?['nextOrderSeqMaribor'] as num?)?.toInt() ?? 1,
      nextOrderSeqCelje:
          (counters.data()?['nextOrderSeqCelje'] as num?)?.toInt() ?? 1,
      nextOrderSeqDolenjska:
          (counters.data()?['nextOrderSeqDolenjska'] as num?)?.toInt() ?? 1,
    );
    return state;
  }

  /// Posluša vse zbirke hkrati in ob vsaki spremembi sestavi novo stanje.
  ///
  /// Firestore ob naročilu takoj vrne trenutno vsebino, nato pa samo še
  /// spremembe. Lastne zapise vidimo takoj (Firestore jih v posnetek doda
  /// še preden jih strežnik potrdi), zato tok ne "povozi" sprememb, ki jih
  /// je pravkar naredil ta telefon.
  /// Firestore ob izgubi povezave (po nekaj sekundah) javi, da je posnetek
  /// samo iz predpomnilnika; ko se povezava vrne, javi spet strežniški.
  @override
  Stream<bool> watchConnection() => _counters
      .snapshots(includeMetadataChanges: true)
      .map((s) => !s.metadata.isFromCache)
      .handleError((Object _) {});

  @override
  Future<void> pendingWrites() async {
    try {
      await _db.waitForPendingWrites();
    } catch (_) {
      // Ob menjavi uporabnika Firestore čakanje prekliče.
    }
  }

  @override
  Stream<AppState> watch() {
    List<Customer>? customers;
    List<WorkOrder>? orders;
    List<RugItem>? items;
    List<RugType>? rugTypes;
    List<ExtraTemplate>? extraTemplates;
    List<AppUser>? users;
    int? nextOrderSeqLjubljana;
    int? nextOrderSeqMaribor;
    int? nextOrderSeqCelje;
    int? nextOrderSeqDolenjska;

    late final StreamController<AppState> controller;
    final subs = <StreamSubscription<dynamic>>[];

    void emit() {
      // Dokler nimamo vseh zbirk, bi bilo stanje nepopolno.
      if (customers == null ||
          orders == null ||
          items == null ||
          rugTypes == null ||
          extraTemplates == null ||
          users == null ||
          nextOrderSeqLjubljana == null ||
          nextOrderSeqMaribor == null ||
          nextOrderSeqCelje == null ||
          nextOrderSeqDolenjska == null) {
        return;
      }
      final state = AppState(
        customers: customers!,
        orders: orders!,
        items: items!,
        rugTypes: rugTypes!,
        extraTemplates: extraTemplates!,
        users: users!,
        nextOrderSeqLjubljana: nextOrderSeqLjubljana!,
        nextOrderSeqMaribor: nextOrderSeqMaribor!,
        nextOrderSeqCelje: nextOrderSeqCelje!,
        nextOrderSeqDolenjska: nextOrderSeqDolenjska!,
      );
      controller.add(state);
    }

    void start() {
      subs.addAll([
        _customers.snapshots().listen((s) {
          customers = s.docs.map((d) => Customer.fromJson(d.data())).toList();
          emit();
        }, onError: controller.addError),
        _orders.snapshots().listen((s) {
          orders = s.docs.map((d) => WorkOrder.fromJson(d.data())).toList();
          emit();
        }, onError: controller.addError),
        _items.snapshots().listen((s) {
          items = s.docs.map((d) => RugItem.fromJson(d.data())).toList();
          emit();
        }, onError: controller.addError),
        _rugTypes.snapshots().listen((s) {
          rugTypes = s.docs.map((d) => RugType.fromJson(d.data())).toList();
          emit();
        }, onError: controller.addError),
        _extraTemplates.snapshots().listen((s) {
          extraTemplates =
              s.docs.map((d) => ExtraTemplate.fromJson(d.data())).toList();
          emit();
        }, onError: controller.addError),
        _users.snapshots().listen((s) {
          users = s.docs.map((d) => AppUser.fromJson(d.data())).toList();
          emit();
        }, onError: controller.addError),
        _counters.snapshots().listen((d) {
          nextOrderSeqLjubljana =
              (d.data()?['nextOrderSeqLjubljana'] as num?)?.toInt() ??
                  const AppState().nextOrderSeqLjubljana;
          nextOrderSeqMaribor =
              (d.data()?['nextOrderSeqMaribor'] as num?)?.toInt() ??
                  const AppState().nextOrderSeqMaribor;
          nextOrderSeqCelje =
              (d.data()?['nextOrderSeqCelje'] as num?)?.toInt() ??
                  const AppState().nextOrderSeqCelje;
          nextOrderSeqDolenjska =
              (d.data()?['nextOrderSeqDolenjska'] as num?)?.toInt() ??
                  const AppState().nextOrderSeqDolenjska;
          emit();
        }, onError: controller.addError),
      ]);
    }

    controller = StreamController<AppState>(
      onListen: start,
      onCancel: () async {
        for (final s in subs) {
          await s.cancel();
        }
        subs.clear();
      },
    );
    return controller.stream;
  }

  @override
  Future<void> save(AppState state, {required AppState previous}) async {
    final writes = <_Write>[];
    final outbox = <OutboxWrite>[];
    final at = DateTime.now();
    final actor = state.currentUser;
    // Prvi zagon zapiše demo podatke; to ni delo zaposlenega.
    final record = !identical(previous, const AppState());

    // Zgodovina sprememb: za VSAK zapisan dokument se v zbirko `history`
    // doda nov, nikoli spremenjen zapis z vsemi podatki dokumenta, s
    // starimi vrednostmi spremenjenih polj in z imenom zaposlenega. Če se
    // kos ali naročilo kdaj povozi ali izbriše, so podatki tu.
    //
    // Gre v ISTI paket kot sprememba. Zgodovine se ne da prepisati (pravila),
    // zato baza isto spremembo sprejme največ enkrat: naj jo pošlje Firestorova
    // čakalna vrsta ali [recoverUnsent], drugi poskus je zavrnjen v celoti.
    Map<String, dynamic>? note(
      String collection,
      String id,
      Map<String, dynamic>? before,
      Map<String, dynamic>? after,
      Map<String, dynamic>? computed,
    ) {
      if (!record) return null;
      final docId = _historyId(at, collection, id);
      outbox.add(OutboxWrite(
        collection: collection,
        id: id,
        historyId: docId,
        before: before,
        after: after,
      ));
      return _historyEntry(
        docId: docId,
        at: at,
        userId: actor?.id ?? '',
        userName: actor?.name ?? '',
        collection: collection,
        id: id,
        before: before,
        after: after,
        computed: computed,
      );
    }

    // Nov dokument se zapiše v celoti. Obstoječ se POSODOBI samo v poljih, ki
    // jih je ta sprememba spremenila: telefon z zastarelim pogledom, ki
    // npr. popravi opombo kosa, tako ne povozi statusa ali mer, ki jih je
    // medtem vnesel drug telefon. `update` (ne `set` z merge) je namenoma:
    // če je dokument medtem izbrisal drug telefon, `update` ne uspe, `set`
    // pa bi ga vrnil kot napol prazen dokument, ki ga aplikacija ne zna brati.
    void queue(
      CollectionReference<Map<String, dynamic>> col,
      String id,
      Map<String, dynamic>? before,
      Map<String, dynamic> after, [
      Map<String, dynamic>? computed,
    ]) {
      if (before == null) {
        writes.add(_Write('${col.id}/$id', (b) => b.set(col.doc(id), after),
            note(col.id, id, null, after, computed)));
        return;
      }
      final patch = changedFields(before, after);
      if (patch.isEmpty) return;
      writes.add(_Write('${col.id}/$id', (b) => b.update(col.doc(id), patch),
          note(col.id, id, before, after, computed)));
    }

    void queueDelete(
      CollectionReference<Map<String, dynamic>> col,
      String id,
      Map<String, dynamic> before,
    ) {
      writes.add(_Write('${col.id}/$id', (b) => b.delete(col.doc(id)),
          note(col.id, id, before, null, null)));
    }

    // Piše samo zapise, ki se med [previous] in [state] dejansko razlikujejo.
    // Repository ob vsaki spremembi zamenja samo prizadete objekte,
    // nedotaknjeni obdržijo isto referenco — identical() torej zanesljivo
    // loči spremenjeno od nespremenjenega.
    //
    // Baza za primerjavo je NAMENOMA [previous], ki ga poda Repository, in ne
    // spomin te shrambe o zadnjem zapisu/posnetku: ta se je ob prejetem
    // posnetku razšel z dejanskim stanjem telefona, zato je naslednja
    // sprememba zapisala VSE dokumente iz zbirke — tudi zastarele kopije, s
    // katerimi je telefon povozil delo drugih.
    void diff<T>(
      CollectionReference<Map<String, dynamic>> col,
      List<T> oldList,
      List<T> newList,
      String Function(T) idOf,
      Map<String, dynamic> Function(T) toJson, [
      Map<String, dynamic> Function(T)? computed,
    ]) {
      final oldById = {for (final e in oldList) idOf(e): e};
      final newIds = <String>{};
      for (final entity in newList) {
        final id = idOf(entity);
        newIds.add(id);
        final old = oldById[id];
        if (identical(old, entity)) continue;
        queue(col, id, old == null ? null : toJson(old), toJson(entity),
            computed?.call(entity));
      }
      for (final entry in oldById.entries) {
        if (newIds.contains(entry.key)) continue;
        queueDelete(col, entry.key, toJson(entry.value));
      }
    }

    diff(_customers, previous.customers, state.customers, (c) => c.id,
        (c) => c.toJson());
    diff(_rugTypes, previous.rugTypes, state.rugTypes, (t) => t.id,
        (t) => t.toJson());
    diff(_extraTemplates, previous.extraTemplates, state.extraTemplates,
        (t) => t.id, (t) => t.toJson());
    diff(_users, previous.users, state.users, (u) => u.id, (u) => u.toJson());
    diff(_items, previous.items, state.items, (i) => i.id, (i) => i.toJson(),
        (i) => i.computedValues);

    // Naročila posebej: podpis pri vračilu gre v bazo TAKOJ, v dokumentu
    // (base64), v Storage pa se naloži šele potem (glej [_moveSignature]).
    //
    // Pred prvim `commit()` v tej metodi ne sme biti nobenega `await`. Prej se
    // je najprej nalagal podpis: če je nalaganje obstalo (slab signal), zapis
    // ni nikoli prišel niti v čakalno vrsto Firestora, telefon pa ga je kazal,
    // dokler ga ni povozil naslednji posnetek (plan.md §4.20).
    final signatures = <String, String>{};
    final oldOrdersById = {for (final o in previous.orders) o.id: o};
    for (final order in state.orders) {
      final old = oldOrdersById[order.id];
      if (identical(old, order)) continue;
      queue(_orders, order.id, old?.toJson(), order.toJson());
      final proof = order.returnProof;
      if (proof != null &&
          (proof.signatureUrl ?? '').isEmpty &&
          (proof.signatureBase64 ?? '').isNotEmpty) {
        signatures[order.id] = proof.signatureBase64!;
      }
    }
    // Ta zanka za razliko od diff() zgoraj ne zna brisati — brez tega bi
    // izbrisano naročilo ostalo v bazi, ob naslednjem posnetku se vrnilo na
    // vse telefone, njegovi (izbrisani) kosi pa bi manjkali.
    final currentOrderIds = {for (final o in state.orders) o.id};
    for (final entry in oldOrdersById.entries) {
      if (currentOrderIds.contains(entry.key)) continue;
      queueDelete(_orders, entry.key, entry.value.toJson());
    }

    // Števce naročil piše SAMO [reserveOrderSeq] (v transakciji). Če bi jih
    // pisal tudi vsak zapis, bi telefon z zastarelim pogledom števec vrnil
    // nazaj in naslednje naročilo bi dobilo že uporabljeno številko. Izjema je
    // prvi zagon, ko baza še nima števcev.
    if (!record &&
        (state.nextOrderSeqLjubljana != previous.nextOrderSeqLjubljana ||
            state.nextOrderSeqMaribor != previous.nextOrderSeqMaribor ||
            state.nextOrderSeqCelje != previous.nextOrderSeqCelje ||
            state.nextOrderSeqDolenjska != previous.nextOrderSeqDolenjska)) {
      writes.add(_Write(
        'meta/counters',
        (b) => b.set(
          _counters,
          {
            'nextOrderSeqLjubljana': state.nextOrderSeqLjubljana,
            'nextOrderSeqMaribor': state.nextOrderSeqMaribor,
            'nextOrderSeqCelje': state.nextOrderSeqCelje,
            'nextOrderSeqDolenjska': state.nextOrderSeqDolenjska,
          },
          SetOptions(merge: true),
        ),
      ));
    }

    if (writes.isEmpty) return;

    // Kopija na disk PRED pošiljanjem (sinhrono, brez `await`).
    OutboxEntry? entry;
    if (_outbox != null && outbox.isNotEmpty) {
      entry = OutboxEntry(
        id: '${at.microsecondsSinceEpoch}-${_uuid.v4().substring(0, 6)}',
        at: at,
        userId: actor?.id ?? '',
        userName: actor?.name ?? '',
        writes: outbox,
      );
      _outbox.put(entry);
      _inFlight.add(entry.id);
    }

    // Vsi paketi gredo v čakalno vrsto Firestora takoj in po vrsti, šele nato
    // čakamo na potrditev — brez signala se potrditev ne zgodi, zapisi pa
    // so v vrsti na napravi in gredo na strežnik ob vrnitvi povezave.
    final size = record ? _maxLoggedWrites : _maxBatchWrites;
    final commits = <Future<List<String>>>[];
    for (var i = 0; i < writes.length; i += size) {
      commits.add(_commitChunk(writes.skip(i).take(size).toList()));
    }

    for (final s in signatures.entries) {
      unawaited(_moveSignature(s.key, s.value));
    }

    final failed = [for (final keys in await Future.wait(commits)) ...keys];
    if (entry != null) {
      _inFlight.remove(entry.id);
      // Potrjeno: kopije ne potrebujemo več. Zavrnjeno ostane.
      final left = [
        for (final w in entry.writes)
          if (failed.contains(w.key)) w,
      ];
      if (left.isEmpty) {
        _outbox!.remove(entry.id);
      } else {
        _outbox!.put(entry.copyWith(writes: left));
      }
    }
    if (failed.isNotEmpty) throw SaveFailure(failed);
  }

  void _addLog(WriteBatch batch, Map<String, dynamic>? log) {
    if (log == null) return;
    batch.set(_history.doc(log['docId'] as String),
        Map<String, dynamic>.of(log)..remove('docId'));
  }

  /// Zapiše paket. Če ga strežnik zavrne (npr. `update` dokumenta, ki ga je
  /// drug telefon izbrisal), poskusi vsak zapis posebej: ena slaba sprememba
  /// ne sme odnesti vseh ostalih. Vrne ključe zapisov, ki so res propadli.
  Future<List<String>> _commitChunk(List<_Write> chunk) async {
    final batch = _db.batch();
    for (final w in chunk) {
      w.apply(batch);
      _addLog(batch, w.log);
    }
    try {
      await batch.commit();
      return const [];
    } catch (e) {
      debugPrint('Paket zapisov zavrnjen ($e), poskušam posamično.');
      if (chunk.length == 1 && chunk.first.log == null) {
        return [chunk.first.key];
      }
    }
    final results = await Future.wait([
      for (final w in chunk) _commitOne(w, tried: chunk.length == 1),
    ]);
    return [
      for (var i = 0; i < chunk.length; i++)
        if (!results[i]) chunk[i].key,
    ];
  }

  /// [tried]: zapis je bil že sam v paketu, ki je bil zavrnjen.
  Future<bool> _commitOne(_Write w, {required bool tried}) async {
    if (!tried) {
      try {
        final both = _db.batch();
        w.apply(both);
        _addLog(both, w.log);
        await both.commit();
        return true;
      } catch (e) {
        debugPrint('Zapis ${w.key} zavrnjen: $e');
        if (w.log == null) return false;
      }
    }
    // Zavrnjeno, ker je sprememba že v bazi?
    if (await _inHistory(w.log!['docId'] as String)) return true;
    // Zgodovina ne sme ustaviti dela (npr. pravila zanjo niso nameščena).
    try {
      final alone = _db.batch();
      w.apply(alone);
      await alone.commit();
      return true;
    } catch (e) {
      debugPrint('Zapis ${w.key} zavrnjen: $e');
      return false;
    }
  }

  Future<bool> _inHistory(String docId) async {
    try {
      final d = await _history
          .doc(docId)
          .get(const GetOptions(source: Source.server));
      return d.exists;
    } catch (_) {
      return false;
    }
  }

  @override
  List<OutboxEntry> unsent() => [
        for (final e in _outbox?.list() ?? const <OutboxEntry>[])
          if (!_inFlight.contains(e.id)) e,
      ];

  @override
  void dismissUnsent(String id) => _outbox?.remove(id);

  @override
  bool get localCopyFailing => _outbox?.failing ?? false;

  @override
  void checkLocalCopy() => _outbox?.check();

  @override
  Future<int> recoverUnsent(String uid) async {
    // Samo svoje: spremembe drugega uporabnika čakajo v NJEGOVI Firestorovi
    // vrsti in gredo v bazo, ko se prijavi.
    List<OutboxEntry> todo() => [
          for (final e in unsent())
            if (e.userId == uid && !e.conflict) e,
        ];
    if (_recovering || todo().isEmpty) return 0;
    _recovering = true;
    try {
      // Najprej naj Firestore pošlje, kar ima sam.
      try {
        await _db.waitForPendingWrites().timeout(_reserveTimeout);
      } catch (_) {}

      for (final e in todo()) {
        final conflicts = <OutboxWrite>[];
        for (var i = 0; i < e.writes.length; i++) {
          try {
            final ok = await _recoverWrite(e, e.writes[i]);
            if (!ok) conflicts.add(e.writes[i]);
          } on FirebaseException catch (err) {
            if (err.code == 'permission-denied' ||
                err.code == 'invalid-argument') {
              conflicts.add(e.writes[i]);
              continue;
            }
            // Ni povezave: ostane za pozneje, vrstni red se ohrani.
            return todo().length;
          } on TimeoutException {
            return todo().length;
          }
        }
        if (conflicts.isEmpty) {
          _outbox!.remove(e.id);
        } else {
          _outbox!.put(e.copyWith(writes: conflicts, conflict: true));
        }
      }
      return todo().length;
    } finally {
      _recovering = false;
    }
  }

  /// Zapiše eno zadržano spremembo, če je v bazi še ni. Nikoli ne povozi
  /// tega, kar je medtem spremenil kdo drug: takrat vrne false.
  Future<bool> _recoverWrite(OutboxEntry e, OutboxWrite w) {
    final ref = _db.collection(w.collection).doc(w.id);
    final marker = _history.doc(w.historyId);
    return _db.runTransaction<bool>((tx) async {
      if ((await tx.get(marker)).exists) return true;
      final doc = await tx.get(ref);
      final now = doc.data();
      final before = w.before;
      final after = w.after;
      void log() => tx.set(
            marker,
            _historyEntry(
              docId: w.historyId,
              at: e.at,
              userId: e.userId,
              userName: e.userName,
              collection: w.collection,
              id: w.id,
              before: before,
              after: after,
              computed: null,
            )..remove('docId'),
          );

      if (before == null) {
        if (now != null) return jsonEquals(now, after);
        tx.set(ref, after!);
        log();
        return true;
      }
      if (after == null) {
        if (now == null) return true;
        if (!jsonEquals(now, before)) return false;
        tx.delete(ref);
        log();
        return true;
      }
      if (now == null) return false;

      final patch = <String, Object?>{};
      var clean = true;
      for (final p in changedFields(before, after).entries) {
        if (p.key == 'history' && p.value is FieldValue) {
          patch[p.key] = p.value; // dodan dogodek ne povozi ničesar
        } else if (jsonEquals(now[p.key], before[p.key])) {
          patch[p.key] = p.value;
        } else if (!jsonEquals(now[p.key], after[p.key]) &&
            // Status naročila je izpeljan iz kosov, ni podatek zase.
            !(w.collection == 'orders' &&
                (p.key == 'status' || p.key == 'readyAt'))) {
          clean = false;
        }
      }
      if (patch.isNotEmpty) {
        tx.update(ref, patch.cast<Object, Object?>());
      }
      log();
      return clean;
    }, timeout: _reserveTimeout).timeout(_reserveTimeout * 2);
  }

  String _historyId(DateTime at, String collection, String id) =>
      '${at.toUtc().toIso8601String()}_${collection}_${id}_'
      '${_uuid.v4().substring(0, 6)}';

  /// Zapis v zbirki `history`.
  Map<String, dynamic> _historyEntry({
    required String docId,
    required DateTime at,
    required String userId,
    required String userName,
    required String collection,
    required String id,
    required Map<String, dynamic>? before,
    required Map<String, dynamic>? after,
    required Map<String, dynamic>? computed,
  }) {
    final op = before == null ? 'create' : (after == null ? 'delete' : 'update');
    final changed = op == 'update' ? diffJson(before!, after!) : null;
    final keys = changed == null
        ? const <String>[]
        : [...changed.changed.keys, ...changed.removed];
    final doc = after ?? before!;
    return {
      'docId': docId,
      'at': at.toIso8601String(),
      'serverAt': FieldValue.serverTimestamp(),
      'collection': collection,
      'id': id,
      if (doc['orderId'] is String) 'orderId': doc['orderId']
      else if (collection == 'orders') 'orderId': id,
      'op': op,
      'userId': userId,
      'userName': userName,
      if (op == 'update') 'fields': keys,
      // Stare vrednosti spremenjenih polj (ob brisanju ves dokument).
      if (op == 'update')
        'before': {for (final k in keys) k: _slim(before![k])}
      else if (op == 'delete')
        'before': _slim(before),
      // Ves dokument po spremembi: vsa polja, mere, cene, zgodovina …
      if (after != null) 'snapshot': _slim(after),
      // Izračunano, kot ga je videl zaposleni: m², osnovna cena, cena …
      'computed': ?computed,
    };
  }

  /// Podpis (base64) v zgodovini ni potreben in bi jo po nepotrebnem napihnil.
  Object? _slim(Object? value) {
    if (value is Map) {
      return {
        for (final e in value.entries)
          e.key: e.key == 'signatureBase64' && e.value != null
              ? '(izpuščeno)'
              : _slim(e.value),
      };
    }
    if (value is List) return [for (final e in value) _slim(e)];
    return value;
  }

  /// Koliko časa čakamo na strežnik, preden rečemo, da ni povezave.
  static const _reserveTimeout = Duration(seconds: 12);

  static String _counterField(OrderLocation location) => switch (location) {
        OrderLocation.ljubljana => 'nextOrderSeqLjubljana',
        OrderLocation.maribor => 'nextOrderSeqMaribor',
        OrderLocation.celje => 'nextOrderSeqCelje',
        OrderLocation.dolenjska => 'nextOrderSeqDolenjska',
      };

  @override
  Future<int> reserveOrderSeq(
    OrderLocation location, {
    required int localNext,
  }) {
    final field = _counterField(location);
    return _db.runTransaction<int>((tx) async {
      final counters = await tx.get(_counters);
      var seq = math.max(
        math.max((counters.data()?[field] as num?)?.toInt() ?? 1, localNext),
        1,
      );
      // Števec je lahko zaradi starih napak zaostal (ali pa je bila baza
      // ponastavljena): naročila, ki že obstaja, ne smemo povoziti.
      for (var i = 0; i < 2000; i++) {
        final taken = await tx.get(_orders.doc(buildOrderId(location, seq)));
        if (!taken.exists) break;
        seq++;
      }
      tx.set(_counters, {field: seq + 1}, SetOptions(merge: true));
      return seq;
    }, timeout: _reserveTimeout).timeout(_reserveTimeout * 2);
  }

  @override
  Future<int> reserveItemIndex(String orderId, {required int localNext}) {
    return _db.runTransaction<int>((tx) async {
      final orderRef = _orders.doc(orderId);
      final order = await tx.get(orderRef);
      if (!order.exists) return localNext;
      var index = math.max(
        math.max(((order.data()?['lastItemIndex'] as num?)?.toInt() ?? 0) + 1,
            localNext),
        1,
      );
      // Starejša naročila nimajo `lastItemIndex`: kos s to številko že
      // obstaja, če je bil dodan, preden je polje nastalo.
      for (var i = 0; i < 500; i++) {
        final taken = await tx.get(_items.doc('$orderId-$index'));
        if (!taken.exists) break;
        index++;
      }
      tx.update(orderRef, {'lastItemIndex': index});
      return index;
    }, timeout: _reserveTimeout).timeout(_reserveTimeout * 2);
  }

  /// Naloži podpis v Storage in ga v že zapisanem naročilu zamenja z URL-jem,
  /// da dokument ostane majhen. Če ne uspe, podpis ostane v naročilu in
  /// aplikacija ga prikaže od tam — vračilo je varno v obeh primerih.
  Future<void> _moveSignature(String orderId, String base64Png) async {
    if (!_uploading.add(orderId)) return;
    try {
      final url = await _uploadSignature(orderId, base64Png);
      // Samo ti dve polji: med nalaganjem je lahko kdo spremenil naročilo.
      final batch = _db.batch()
        ..update(_orders.doc(orderId), <String, dynamic>{
          'returnProof.signatureUrl': url,
          'returnProof.signatureBase64': null,
        });
      await batch.commit();
    } catch (e) {
      debugPrint('Podpis $orderId ostane v naročilu, nalaganje ni uspelo: $e');
    } finally {
      _uploading.remove(orderId);
    }
  }

  Future<String> _uploadSignature(String orderId, String base64Png) async {
    final bytes = base64Decode(base64Png);
    final ref = _storage.ref('signatures/$orderId.png');
    await ref.putData(bytes, SettableMetadata(contentType: 'image/png'));
    return ref.getDownloadURL();
  }
}
