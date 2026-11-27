import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:path_provider/path_provider.dart';

import '../models/app_user.dart';
import '../models/catalog.dart';
import '../models/customer.dart';
import '../models/order.dart';
import '../models/rug_item.dart';
import 'app_state.dart';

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
  Future<void> clear();

  /// Tok sprememb, ki so jih naredile DRUGE naprave.
  ///
  /// Shrambe brez sinhronizacije (lokalna datoteka, pomnilnik) vrnejo prazen
  /// tok — takrat aplikacija deluje kot prej, samo brez živih posodobitev.
  ///
  /// Emitirano stanje NE vsebuje `currentUserId` — kdo je prijavljen, je
  /// stvar posamezne naprave. Za to poskrbi [Repository].
  Stream<AppState> watch() => const Stream<AppState>.empty();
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
  Future<void> clear() async => _state = null;

  @override
  Stream<AppState> watch() => const Stream<AppState>.empty();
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
  Future<void> clear() async {
    final f = await _resolve();
    if (await f.exists()) await f.delete();
  }

  @override
  Stream<AppState> watch() => const Stream<AppState>.empty();
}

/// Skupna shramba v Firebase — vsi zaposleni na vseh telefonih delijo isto
/// stanje. `currentUserId` (kdo je prijavljen na TEM telefonu) namenoma NI
/// del sinhroniziranih podatkov — prijava na enem telefonu ne sme prepisati
/// prijave na vseh ostalih. Sejo hrani Firebase Auth sam, tudi brez
/// povezave, zato je tu ni treba posebej shranjevati.
class FirestoreStore implements DataStore {
  FirestoreStore({FirebaseFirestore? firestore, FirebaseStorage? storage})
      : _db = firestore ?? FirebaseFirestore.instance,
        _storage = storage ?? FirebaseStorage.instance;

  final FirebaseFirestore _db;
  final FirebaseStorage _storage;

  /// Največ zapisov v enem paketu (Firestore jih sprejme 500).
  static const _maxBatchWrites = 400;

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
    final writes = <void Function(WriteBatch)>[];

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
      Map<String, dynamic> Function(T) toJson,
    ) {
      final oldById = {for (final e in oldList) idOf(e): e};
      final newIds = <String>{};
      for (final entity in newList) {
        final id = idOf(entity);
        newIds.add(id);
        if (identical(oldById[id], entity)) continue;
        final data = toJson(entity);
        writes.add((b) => b.set(col.doc(id), data));
      }
      for (final id in oldById.keys) {
        if (newIds.contains(id)) continue;
        writes.add((b) => b.delete(col.doc(id)));
      }
    }

    diff(_customers, previous.customers, state.customers, (c) => c.id,
        (c) => c.toJson());
    diff(_rugTypes, previous.rugTypes, state.rugTypes, (t) => t.id,
        (t) => t.toJson());
    diff(_extraTemplates, previous.extraTemplates, state.extraTemplates,
        (t) => t.id, (t) => t.toJson());
    diff(_users, previous.users, state.users, (u) => u.id, (u) => u.toJson());
    diff(_items, previous.items, state.items, (i) => i.id, (i) => i.toJson());

    // Naročila posebej: podpis pri vračilu naložimo v Storage, preden
    // zapišemo dokument, da Firestore dokument ostane majhen.
    final oldOrdersById = {for (final o in previous.orders) o.id: o};
    for (final order in state.orders) {
      if (identical(oldOrdersById[order.id], order)) continue;
      var payload = order.toJson();
      final proof = order.returnProof;
      if (proof != null &&
          (proof.signatureUrl == null || proof.signatureUrl!.isEmpty) &&
          proof.signatureBase64 != null &&
          proof.signatureBase64!.isNotEmpty) {
        final url = await _uploadSignature(order.id, proof.signatureBase64!);
        payload = order
            .copyWith(
              returnProof: proof.copyWith(
                signatureUrl: url,
                clearSignatureBase64: true,
              ),
            )
            .toJson();
      }
      final id = order.id;
      writes.add((b) => b.set(_orders.doc(id), payload));
    }
    // Ta zanka za razliko od diff() zgoraj ne zna brisati — brez tega bi
    // izbrisano naročilo ostalo v bazi, ob naslednjem posnetku se vrnilo na
    // vse telefone, njegovi (izbrisani) kosi pa bi manjkali.
    final currentOrderIds = {for (final o in state.orders) o.id};
    for (final id in oldOrdersById.keys) {
      if (currentOrderIds.contains(id)) continue;
      writes.add((b) => b.delete(_orders.doc(id)));
    }

    if (state.nextOrderSeqLjubljana != previous.nextOrderSeqLjubljana ||
        state.nextOrderSeqMaribor != previous.nextOrderSeqMaribor ||
        state.nextOrderSeqCelje != previous.nextOrderSeqCelje ||
        state.nextOrderSeqDolenjska != previous.nextOrderSeqDolenjska) {
      writes.add((b) => b.set(
            _counters,
            {
              'nextOrderSeqLjubljana': state.nextOrderSeqLjubljana,
              'nextOrderSeqMaribor': state.nextOrderSeqMaribor,
              'nextOrderSeqCelje': state.nextOrderSeqCelje,
              'nextOrderSeqDolenjska': state.nextOrderSeqDolenjska,
            },
            SetOptions(merge: true),
          ));
    }

    if (writes.isEmpty) return;

    // Vsi paketi gredo v čakalno vrsto Firestora takoj in po vrsti, šele nato
    // čakamo na potrditev — brez signala se potrditev ne zgodi, zapisi pa
    // so v vrsti na napravi in gredo na strežnik ob vrnitvi povezave.
    final commits = <Future<void>>[];
    for (var i = 0; i < writes.length; i += _maxBatchWrites) {
      final batch = _db.batch();
      for (final write in writes.skip(i).take(_maxBatchWrites)) {
        write(batch);
      }
      commits.add(batch.commit());
    }
    await Future.wait(commits);
  }

  Future<String> _uploadSignature(String orderId, String base64Png) async {
    final bytes = base64Decode(base64Png);
    final ref = _storage.ref('signatures/$orderId.png');
    await ref.putData(bytes, SettableMetadata(contentType: 'image/png'));
    return ref.getDownloadURL();
  }

  @override
  Future<void> clear() async {
    for (final col in [
      _customers,
      _orders,
      _items,
      _rugTypes,
      _extraTemplates,
      _users,
    ]) {
      final snap = await col.get();
      for (var i = 0; i < snap.docs.length; i += 400) {
        final chunk = _db.batch();
        for (final d in snap.docs.skip(i).take(400)) {
          chunk.delete(d.reference);
        }
        await chunk.commit();
      }
    }
    await _counters.delete();
  }
}
