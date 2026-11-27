// Napačne različice Firestora so namenoma Fake-i sealed razredov.
// ignore_for_file: subtype_of_sealed_class

import 'dart:async';
import 'dart:convert';

import 'package:aladin/core/order_id.dart';
import 'package:aladin/data/app_state.dart';
import 'package:aladin/data/repository.dart';
import 'package:aladin/data/seed.dart';
import 'package:aladin/data/store.dart';
import 'package:aladin/models/customer.dart';
import 'package:aladin/models/status_event.dart';
import 'package:aladin/models/enums.dart';
import 'package:aladin/models/return_proof.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
// ignore: depend_on_referenced_packages
import 'package:cloud_firestore_platform_interface/cloud_firestore_platform_interface.dart'
    show FieldValuePlatform;
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter_test/flutter_test.dart';

// ---------------------------------------------------------------------------
// Minimalen posnetek Firestora, dovolj za pravi `FirestoreStore`: strežniški
// podatki, lokalni pogled telefona (z latency compensation — lasten zapis se
// pokaže takoj, potrditev strežnika pride pozneje), brez povezave in drug
// telefon, ki piše v isto bazo.
// ---------------------------------------------------------------------------

typedef _Rows = Map<String, Map<String, dynamic>>;

Map<String, dynamic> _copy(Map<String, dynamic> m) =>
    jsonDecode(jsonEncode(m)) as Map<String, dynamic>;

/// Kaj pomeni `FieldValue` — v testih ga preberemo iz platformske ovojnice.
({String type, dynamic value}) _fieldValue(FieldValue v) {
  final d = FieldValuePlatform.getDelegate(v) as dynamic;
  return (type: (d.type as Enum).name, value: d.value);
}

class _Op {
  _Op.set(this.collection, this.id, this.data, {this.merge = false})
    : delete = false,
      update = false;
  _Op.update(this.collection, this.id, this.data)
    : delete = false,
      update = true,
      merge = false;
  _Op.delete(this.collection, this.id)
    : delete = true,
      update = false,
      data = null,
      merge = false;

  final String collection;
  final String id;
  final Map<String, dynamic>? data;
  final bool delete;
  final bool update;
  final bool merge;

  String get key => '$collection/$id';
}

class _FakeDb extends Fake implements FirebaseFirestore {
  final server = <String, _Rows>{};
  final local = <String, _Rows>{};

  /// En vnos na `commit()`: ključi zapisanih dokumentov, npr. `items/1-2`.
  final batches = <List<String>>[];

  /// Polja, ki jih je zadnji `update` poslal za posamezen dokument.
  final updatedFields = <String, Set<String>>{};

  /// Napake, ki jih je strežnik vrnil na `commit()`.
  final rejected = <FirebaseException>[];

  bool online = true;
  final _pending = <(List<_Op>, Completer<void>)>[];
  final _listeners = <String, List<void Function()>>{};

  _Rows _rows(Map<String, _Rows> db, String c) => db.putIfAbsent(c, () => {});

  /// Napolni "strežnik" in lokalni pogled z istimi podatki.
  void seed(String collection, String id, Map<String, dynamic> json) {
    _rows(server, collection)[id] = _copy(json);
    _rows(local, collection)[id] = _copy(json);
  }

  /// Strežnik zavrne `update` dokumenta, ki ne obstaja.
  bool _missingTarget(Map<String, _Rows> db, List<_Op> ops) => ops.any(
    (o) => o.update && !_rows(db, o.collection).containsKey(o.id),
  );

  void _apply(Map<String, _Rows> db, List<_Op> ops) {
    for (final op in ops) {
      final rows = _rows(db, op.collection);
      if (op.delete) {
        rows.remove(op.id);
      } else if (op.update) {
        final doc = rows[op.id]!;
        for (final e in op.data!.entries) {
          final v = e.value;
          if (v is FieldValue) {
            final f = _fieldValue(v);
            final list = [...(doc[e.key] as List? ?? const [])];
            switch (f.type) {
              case 'delete':
                doc.remove(e.key);
              case 'arrayUnion':
                for (final x in f.value as List) {
                  final copy = jsonDecode(jsonEncode(x));
                  if (!list.any((y) => jsonEncode(y) == jsonEncode(copy))) {
                    list.add(copy);
                  }
                }
                doc[e.key] = list;
              case 'arrayRemove':
                final gone = [for (final x in f.value as List) jsonEncode(x)];
                list.removeWhere((y) => gone.contains(jsonEncode(y)));
                doc[e.key] = list;
              default:
                throw UnimplementedError(f.type);
            }
          } else {
            doc[e.key] = jsonDecode(jsonEncode(v));
          }
        }
      } else if (op.merge) {
        rows[op.id] = {...?rows[op.id], ..._copy(op.data!)};
      } else {
        rows[op.id] = _copy(op.data!);
      }
    }
  }

  void _notify(Iterable<String> collections) {
    for (final c in collections.toSet()) {
      for (final l in List.of(_listeners[c] ?? const <void Function()>[])) {
        l();
      }
    }
  }

  /// Strežnik zapis zavrne: ničesar ne zapiše, telefon pa se vrne na
  /// strežniški pogled (Firestore ob zavrnjenem zapisu prekliče lokalni zapis).
  FirebaseException _reject(List<_Op> ops) {
    final error = FirebaseException(
      plugin: 'cloud_firestore',
      code: 'not-found',
    );
    rejected.add(error);
    for (final c in ops.map((o) => o.collection).toSet()) {
      local[c] = {
        for (final r in _rows(server, c).entries) r.key: _copy(r.value),
      };
    }
    _notify(ops.map((o) => o.collection));
    return error;
  }

  /// Zbirka `history` je samo dodajanje; pravila je lahko še ne dovoljujejo.
  bool historyRejected = false;

  Future<void> commit(List<_Op> ops) {
    if (ops.every((o) => o.collection == 'history')) {
      if (historyRejected) {
        return Future<void>.error(
          FirebaseException(
            plugin: 'cloud_firestore',
            code: 'permission-denied',
          ),
        );
      }
      _apply(local, ops);
      return Future<void>.delayed(
        const Duration(milliseconds: 5),
        () => _apply(server, ops),
      );
    }
    batches.add([for (final o in ops) o.key]);
    for (final o in ops.where((o) => o.update)) {
      updatedFields[o.key] = o.data!.keys.toSet();
    }
    if (!_missingTarget(local, ops)) _apply(local, ops);
    _notify(ops.map((o) => o.collection));
    if (!online) {
      final c = Completer<void>();
      _pending.add((ops, c));
      return c.future;
    }
    // Potrditev strežnika pride PO lokalnem posnetku.
    return Future<void>.delayed(const Duration(milliseconds: 5), () {
      if (_missingTarget(server, ops)) throw _reject(ops);
      _apply(server, ops);
    });
  }

  /// Drug telefon (ali karkoli drugega) spremeni dokument na strežniku.
  /// [deliver] = false: ta telefon spremembe ne dobi (mrtev poslušalec,
  /// zakasnel posnetek, ni signala).
  void remoteWrite(
    String collection,
    String id,
    Map<String, dynamic> json, {
    bool deliver = true,
  }) {
    _rows(server, collection)[id] = _copy(json);
    if (deliver) {
      _rows(local, collection)[id] = _copy(json);
      _notify([collection]);
    }
  }

  /// Drug telefon izbriše dokument na strežniku.
  void remoteDelete(String collection, String id, {bool deliver = true}) {
    _rows(server, collection).remove(id);
    if (deliver) {
      _rows(local, collection).remove(id);
      _notify([collection]);
    }
  }

  /// Telefon izgubi signal (poslušalci to javijo kot "iz predpomnilnika").
  void goOffline() {
    online = false;
    _notify(['meta']);
  }

  /// Telefon spet dobi signal: čakajoči zapisi gredo na strežnik po vrsti,
  /// nato telefon prejme strežniško stanje.
  void reconnect() {
    online = true;
    for (final (ops, c) in _pending) {
      if (_missingTarget(server, ops)) {
        c.completeError(_reject(ops));
        continue;
      }
      _apply(server, ops);
      c.complete();
    }
    _pending.clear();
    local
      ..clear()
      ..addAll({
        for (final e in server.entries)
          e.key: {for (final r in e.value.entries) r.key: _copy(r.value)},
      });
    _notify(local.keys);
  }

  @override
  CollectionReference<Map<String, dynamic>> collection(String path) =>
      _FakeCollection(this, path);

  @override
  WriteBatch batch() => _FakeBatch(this);

  /// Transakcije tečejo ena za drugo (kot da bi Firestore ob sporu ponovil).
  Future<void> _txChain = Future.value();

  @override
  Future<T> runTransaction<T>(
    TransactionHandler<T> transactionHandler, {
    Duration timeout = const Duration(seconds: 30),
    int maxAttempts = 5,
  }) {
    final run = _txChain.then((_) async {
      if (!online) {
        throw FirebaseException(plugin: 'cloud_firestore', code: 'unavailable');
      }
      final tx = _FakeTx(this);
      final result = await transactionHandler(tx);
      _apply(server, tx.ops);
      _apply(local, tx.ops);
      _notify(tx.ops.map((o) => o.collection));
      return result;
    });
    _txChain = run.then((_) {}, onError: (Object _) {});
    return run;
  }
}

class _FakeTx extends Fake implements Transaction {
  _FakeTx(this.db);
  final _FakeDb db;
  final ops = <_Op>[];

  /// Transakcija bere strežnik, ne predpomnilnika.
  @override
  Future<DocumentSnapshot<T>> get<T extends Object?>(
    DocumentReference<T> documentReference,
  ) async {
    final d = documentReference as _FakeDoc;
    final row = db._rows(db.server, d.col)[d.docId];
    return _DSnap(row == null ? null : _copy(row)) as DocumentSnapshot<T>;
  }

  @override
  Transaction set<T>(
    DocumentReference<T> documentReference,
    T data, [
    SetOptions? options,
  ]) {
    final d = documentReference as _FakeDoc;
    ops.add(
      _Op.set(
        d.col,
        d.docId,
        _plain(data as Map<String, dynamic>),
        merge: options?.merge ?? false,
      ),
    );
    return this;
  }

  @override
  Transaction update(
    DocumentReference documentReference,
    Map<Object, Object?> data,
  ) {
    final d = documentReference as _FakeDoc;
    ops.add(_Op.update(d.col, d.docId, data.cast<String, dynamic>()));
    return this;
  }
}

class _QDoc extends Fake
    implements QueryDocumentSnapshot<Map<String, dynamic>> {
  _QDoc(this._data);
  final Map<String, dynamic> _data;
  @override
  Map<String, dynamic> data() => _data;
}

class _QSnap extends Fake implements QuerySnapshot<Map<String, dynamic>> {
  _QSnap(this.docs);
  @override
  final List<QueryDocumentSnapshot<Map<String, dynamic>>> docs;
}

class _Meta extends Fake implements SnapshotMetadata {
  _Meta(this.isFromCache);
  @override
  final bool isFromCache;
}

class _DSnap extends Fake implements DocumentSnapshot<Map<String, dynamic>> {
  _DSnap(this._data, {bool fromCache = false}) : _meta = _Meta(fromCache);
  final Map<String, dynamic>? _data;
  final SnapshotMetadata _meta;
  @override
  Map<String, dynamic>? data() => _data;
  @override
  bool get exists => _data != null;
  @override
  SnapshotMetadata get metadata => _meta;
}

class _FakeCollection extends Fake
    implements CollectionReference<Map<String, dynamic>> {
  _FakeCollection(this.db, this.name);
  final _FakeDb db;
  final String name;

  @override
  String get id => name;

  QuerySnapshot<Map<String, dynamic>> _snap() => _QSnap([
    for (final r in db._rows(db.local, name).values) _QDoc(_copy(r)),
  ]);

  @override
  DocumentReference<Map<String, dynamic>> doc([String? path]) =>
      _FakeDoc(db, name, path!);

  @override
  Future<QuerySnapshot<Map<String, dynamic>>> get([GetOptions? options]) async {
    // Branje s strežnika brez povezave ne vrne predpomnilnika, ampak napako.
    if (options?.source == Source.server && !db.online) {
      throw FirebaseException(plugin: 'cloud_firestore', code: 'unavailable');
    }
    return _snap();
  }

  @override
  Stream<QuerySnapshot<Map<String, dynamic>>> snapshots({
    bool includeMetadataChanges = false,
    ListenSource source = ListenSource.defaultSource,
  }) => _listen(db, name, _snap);
}

class _FakeDoc extends Fake implements DocumentReference<Map<String, dynamic>> {
  _FakeDoc(this.db, this.col, this.docId);
  final _FakeDb db;
  final String col;
  final String docId;

  @override
  String get id => docId;

  @override
  String get path => '$col/$docId';

  DocumentSnapshot<Map<String, dynamic>> _snap() =>
      _DSnap(db._rows(db.local, col)[docId], fromCache: !db.online);

  @override
  Future<DocumentSnapshot<Map<String, dynamic>>> get([
    GetOptions? options,
  ]) async => _snap();

  @override
  Stream<DocumentSnapshot<Map<String, dynamic>>> snapshots({
    bool includeMetadataChanges = false,
    ListenSource source = ListenSource.defaultSource,
  }) => _listen(db, col, _snap);
}

Stream<S> _listen<S>(_FakeDb db, String collection, S Function() build) {
  late StreamController<S> c;
  void push() => c.add(build());
  c = StreamController<S>(
    onListen: () {
      db._listeners.putIfAbsent(collection, () => []).add(push);
      push();
    },
    onCancel: () => db._listeners[collection]?.remove(push),
  );
  return c.stream;
}

class _FakeBatch extends Fake implements WriteBatch {
  _FakeBatch(this.db);
  final _FakeDb db;
  final ops = <_Op>[];

  @override
  void set<T>(DocumentReference<T> document, T data, [SetOptions? options]) {
    final d = document as _FakeDoc;
    ops.add(
      _Op.set(
        d.col,
        d.docId,
        _plain(data as Map<String, dynamic>),
        merge: options?.merge ?? false,
      ),
    );
  }

  @override
  void update<T>(DocumentReference<T> document, T data) {
    final d = document as _FakeDoc;
    ops.add(_Op.update(d.col, d.docId, data as Map<String, dynamic>));
  }

  @override
  void delete(DocumentReference document) {
    final d = document as _FakeDoc;
    ops.add(_Op.delete(d.col, d.docId));
  }

  @override
  Future<void> commit() => db.commit(ops);
}

/// `FieldValue.serverTimestamp()` je v fake bazi samo besedilo.
Map<String, dynamic> _plain(Map<String, dynamic> m) => {
  for (final e in m.entries) e.key: e.value is FieldValue ? 'SERVER' : e.value,
};

class _FakeStorage extends Fake implements FirebaseStorage {}

// ---------------------------------------------------------------------------

Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 30));

void main() {
  group('Repository + FirestoreStore', _repositoryTests);
  group('FirestoreStore', _storeTests);
  group('changedFields', _changedFieldsTests);
}

void _storeTests() {
  FirestoreStore store(_FakeDb db) =>
      FirestoreStore(firestore: db, storage: _FakeStorage());

  test('prazna baza na strežniku: prvi zagon (null → seed)', () async {
    final db = _FakeDb();
    expect(await store(db).load(), isNull);
  });

  test('prazen predpomnilnik brez povezave NE pomeni prazne baze', () async {
    final db = _FakeDb()..online = false;
    final repo = Repository(store(db));

    // Brez te zaščite bi telefon po novi namestitvi brez signala zapisal demo
    // podatke v pravo bazo in ponastavil števce naročil.
    await expectLater(repo.init(), throwsA(isA<FirebaseException>()));
    expect(db.batches, isEmpty);
    repo.dispose();
  });

  test('veliko zapisov gre v več paketov po največ 400', () async {
    final db = _FakeDb();
    final big = AppState(
      customers: [
        for (var n = 0; n < 1000; n++)
          Customer(
            id: 'c-$n',
            type: CustomerType.private,
            name: 'Stranka $n',
            createdAt: DateTime(2026, 1, 1),
          ),
      ],
    );

    await store(db).save(big, previous: const AppState());

    expect(db.batches.map((b) => b.length), [400, 400, 200]);
    expect(db.server['customers']!.length, 1000);
  });
}

void _repositoryTests() {
  late _FakeDb db;
  late Repository repo;

  setUp(() async {
    db = _FakeDb();
    final seed = buildSeedState();
    for (final c in seed.customers) {
      db.seed('customers', c.id, c.toJson());
    }
    for (final o in seed.orders) {
      db.seed('orders', o.id, o.toJson());
    }
    for (final i in seed.items) {
      db.seed('items', i.id, i.toJson());
    }
    for (final t in seed.rugTypes) {
      db.seed('rugTypes', t.id, t.toJson());
    }
    for (final t in seed.extraTemplates) {
      db.seed('extraTemplates', t.id, t.toJson());
    }
    for (final u in seed.users) {
      db.seed('users', u.id, u.toJson());
    }
    db.seed('meta', 'counters', {
      'nextOrderSeqLjubljana': seed.nextOrderSeqLjubljana,
      'nextOrderSeqMaribor': seed.nextOrderSeqMaribor,
      'nextOrderSeqCelje': seed.nextOrderSeqCelje,
      'nextOrderSeqDolenjska': seed.nextOrderSeqDolenjska,
    });

    repo = Repository(FirestoreStore(firestore: db, storage: _FakeStorage()));
    await repo.init();
    await _settle();
    repo.setCurrentUser('u-marko');
    db.batches.clear();
  });

  tearDown(() => repo.dispose());

  // Seed ima nekaj deset kosov; za spremembe je vseeno, kateri so.
  List<String> pieces() => [for (final i in repo.state.items) i.id];

  void touch(String id, String notes) => repo.updateItemNotes(id, notes: notes);

  Map<String, dynamic> remoteVersion(String id, String notes) =>
      repo.state.item(id)!.copyWith(notes: notes).toJson();

  test('sprememba enega kosa zapiše samo ta kos', () async {
    final ids = pieces();
    expect(ids.length, greaterThanOrEqualTo(4));

    touch(ids[0], 'prva');
    await _settle();

    final written = db.batches.expand((b) => b).toSet();
    expect(written.where((k) => k.startsWith('items/')), {'items/${ids[0]}'});
  });

  test('zaporedne spremembe ne prepisujejo celotnih zbirk', () async {
    final ids = pieces();

    // Vsaka sprememba počaka na potrditev strežnika, tako kot v pravem
    // življenju: najprej pride lasten posnetek, nato potrditev.
    touch(ids[0], 'a');
    await _settle();
    touch(ids[1], 'b');
    await _settle();
    touch(ids[2], 'c');
    await _settle();
    touch(ids[3], 'd');
    await _settle();

    expect(db.batches.length, 4);
    for (final batch in db.batches) {
      expect(
        batch.length,
        lessThanOrEqualTo(3),
        reason: 'ena sprememba kosa ne sme pisati $batch',
      );
    }
  });

  test(
    'telefon z zastarelim pogledom ne povozi kosa, ki ga ni spremenil',
    () async {
      final ids = pieces();
      final other = ids[3];

      touch(ids[0], 'prva');
      await _settle();

      // Drug telefon spremeni kos `other`, ta telefon tega ne dobi (mrtev
      // poslušalec, zakasnel posnetek, ni signala).
      db.remoteWrite(
        'items',
        other,
        remoteVersion(other, 'DRUGI TELEFON'),
        deliver: false,
      );

      touch(ids[1], 'druga');
      await _settle();

      expect(
        db.server['items']![other]!['notes'],
        'DRUGI TELEFON',
        reason: 'zastarel telefon je povozil kos, ki ga ni spremenil',
      );
      expect(db.server['items']![ids[1]]!['notes'], 'druga');
    },
  );

  test('telefon brez signala po vrnitvi ne povozi dela drugih', () async {
    final ids = pieces();
    final other = ids[3];

    touch(ids[0], 'prva');
    await _settle();

    db.online = false;
    touch(ids[1], 'delo brez signala');
    await _settle();

    // Medtem drug telefon opravi svoje delo na strežniku.
    db.remoteWrite(
      'items',
      other,
      remoteVersion(other, 'DRUGI TELEFON'),
      deliver: false,
    );

    db.reconnect();
    await _settle();

    expect(
      db.server['items']![ids[1]]!['notes'],
      'delo brez signala',
      reason: 'lastno delo brez signala mora ostati',
    );
    expect(
      db.server['items']![other]!['notes'],
      'DRUGI TELEFON',
      reason: 'delo drugega telefona ne sme biti povoženo',
    );
  });

  test(
    'telefon z zastarelim pogledom piše samo polje, ki ga je spremenil',
    () async {
      final ids = pieces();
      final other = ids[3];

      touch(ids[0], 'prva');
      await _settle();

      // Drug telefon vpiše opombo, ta telefon je ne dobi.
      db.remoteWrite(
        'items',
        other,
        remoteVersion(other, 'DRUGI TELEFON'),
        deliver: false,
      );

      // Ta telefon pa za isti kos popravi stanje preproge.
      repo.updateItemNotes(other, condition: 'madež');
      await _settle();

      expect(db.updatedFields['items/$other'], {'condition'});
      final onServer = db.server['items']![other]!;
      expect(onServer['condition'], 'madež');
      expect(
        onServer['notes'],
        'DRUGI TELEFON',
        reason: 'opomba drugega telefona ne sme biti povožena',
      );
    },
  );

  test(
    'kosa, ki ga je drug telefon izbrisal, zastarel telefon ne obudi',
    () async {
      final ids = pieces();
      final gone = ids[3];

      db.remoteDelete('items', gone, deliver: false);

      touch(gone, 'zastarelo');
      await _settle();

      expect(
        db.server['items']!.containsKey(gone),
        isFalse,
        reason: 'napol prazen dokument bi podrl branje baze',
      );
      expect(db.rejected, hasLength(1));
      expect(
        repo.syncStatus.state.failed,
        1,
        reason: 'zavrnjen zapis mora biti viden uporabniku',
      );
    },
  );

  test('izguba povezave se pokaže, vrnitev jo skrije', () async {
    final r = Repository(
      FirestoreStore(firestore: db, storage: _FakeStorage()),
      offlineDelay: const Duration(milliseconds: 20),
    );
    await r.init();
    await _settle();
    expect(r.syncStatus.state.offline, isFalse);

    db.goOffline();
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(r.syncStatus.state.offline, isTrue);

    db.reconnect();
    await _settle();
    expect(r.syncStatus.state.offline, isFalse);
    r.dispose();
  });

  Map<String, dynamic> serverItem(String id) => db.server['items']![id]!;

  List<Map<String, dynamic>> historyDocs() => [
    for (final d in (db.server['history'] ?? const {}).values) d,
  ];

  test('vsaka sprememba kosa se zapiše v zbirko history z vsemi podatki', () async {
    final id = repo.state.items
        .firstWhere((i) => i.status == RugStatus.drying)
        .id;
    final type = repo.state.rugTypes.first;

    repo.setMeasurements(id, widthCm: 200, lengthCm: 300, rugType: type);
    await _settle();

    final entries = historyDocs().where((e) => e['id'] == id).toList();
    expect(entries, hasLength(1));
    final e = entries.single;
    expect(e['collection'], 'items');
    expect(e['op'], 'update');
    expect(e['userName'], isNotEmpty);
    expect(e['orderId'], serverItem(id)['orderId']);
    expect(
      List<String>.from(e['fields'] as List),
      containsAll(['status', 'widthCm', 'lengthCm', 'rugTypeId', 'history']),
    );

    // Stare vrednosti spremenjenih polj.
    final before = e['before'] as Map;
    expect(before['status'], 'drying');
    expect(before['widthCm'], isNull);

    // Ves kos po spremembi: mere, vrsta, cene — vsa polja.
    final snap = e['snapshot'] as Map;
    expect(snap['widthCm'], 200);
    expect(snap['lengthCm'], 300);
    expect(snap['rugTypeName'], type.name);
    expect(snap['pricePerM2'], type.pricePerM2);
    expect(snap['status'], 'finishing');
    // Izračunano, kot ga je videl zaposleni.
    final computed = e['computed'] as Map;
    expect(computed['m2'], 6);
    expect(computed['price'], greaterThan(0));
  });

  test('dogodek v zgodovini kosa nosi vse podatke kosa', () async {
    final id = repo.state.items
        .firstWhere((i) => i.status == RugStatus.drying)
        .id;
    repo.setMeasurements(
      id,
      widthCm: 200,
      lengthCm: 300,
      rugType: repo.state.rugTypes.first,
    );
    await _settle();

    final events = serverItem(id)['history'] as List;
    final data = (events.last as Map)['data'] as Map;
    expect(data['widthCm'], 200);
    expect(data['lengthCm'], 300);
    expect(data['price'], greaterThan(0));
    expect(data.containsKey('history'), isFalse);
    // Starejši dogodki ostanejo, kot so bili.
    expect((events.first as Map).containsKey('data'), isFalse);
  });

  test('dogodka dveh telefonov v zgodovini kosa se ne povozita', () async {
    final id = repo.state.items
        .firstWhere((i) => i.status == RugStatus.awaitingWash)
        .id;

    // Drug telefon doda svoj dogodek, ta telefon ga ne dobi.
    final other = repo.state.item(id)!;
    final theirs = other.copyWith(
      history: [
        ...other.history,
        StatusEvent(
          status: RugStatus.awaitingWash,
          at: DateTime.now().add(const Duration(seconds: 1)),
          userId: 'u-ana',
          userName: 'Ana',
          note: 'DRUGI TELEFON',
        ),
      ],
    );
    db.remoteWrite('items', id, theirs.toJson(), deliver: false);

    repo.advance(id); // awaitingWash → drying, nov dogodek tega telefona
    await _settle();

    final notes = [
      for (final e in serverItem(id)['history'] as List) (e as Map)['note'],
    ];
    expect(notes, contains('DRUGI TELEFON'),
        reason: 'dogodek drugega telefona ne sme izginiti');
    expect(serverItem(id)['status'], 'drying');
    expect((serverItem(id)['history'] as List).length, greaterThan(2));
  });

  test('zgodovine ni mogoče zapisati: delo vseeno gre v bazo', () async {
    db.historyRejected = true; // pravila še niso nameščena
    final id = pieces().first;

    touch(id, 'pomembno');
    await _settle();

    expect(serverItem(id)['notes'], 'pomembno');
    expect(repo.syncStatus.state.failed, 0,
        reason: 'zgodovina ni delo; neuspeh ne sme alarmirati');
  });

  test('en slab zapis ne odnese ostalih v istem paketu', () async {
    final ids = pieces();
    final good = ids[0];
    final gone = ids[1];
    db.remoteDelete('items', gone, deliver: false);

    final before = repo.state;
    final next = before.copyWith(
      items: [
        for (final i in before.items)
          if (i.id == good || i.id == gone) i.copyWith(notes: 'novo') else i,
      ],
    );

    final store = FirestoreStore(firestore: db, storage: _FakeStorage());
    await expectLater(
      store.save(next, previous: before),
      throwsA(
        isA<SaveFailure>().having((e) => e.keys, 'keys', ['items/$gone']),
      ),
    );

    expect(serverItem(good)['notes'], 'novo',
        reason: 'veljaven zapis mora uspeti');
    expect(db.server['items']!.containsKey(gone), isFalse);
  });

  test('vračilo brez signala ne izgubi podpisa: ostane v naročilu', () async {
    final order = repo.state.orders.firstWhere(
      (o) => repo.state.itemsOf(o.id).every((i) => i.status == RugStatus.ready),
    );
    final proof = ReturnProof(
      returnedAt: DateTime.now(),
      userId: 'u-marko',
      userName: 'Marko',
      scannedItemIds: [for (final i in repo.state.itemsOf(order.id)) i.id],
      signatureBase64: 'UE5HREFUQQ==',
      receivedByName: 'Stranka',
    );

    // _FakeStorage nima Storage-a: nalaganje podpisa ne uspe.
    repo.completeReturn(order.id, proof);
    await _settle();

    final doc = db.server['orders']![order.id]!;
    expect(doc['status'], 'completed');
    expect((doc['returnProof'] as Map)['signatureBase64'], 'UE5HREFUQQ==',
        reason: 'brez nalaganja mora podpis ostati v dokumentu');
    expect(repo.syncStatus.state.failed, 0);

    // V zgodovini podpis ni potreben.
    final entry = historyDocs().firstWhere((e) => e['id'] == order.id);
    final proofInLog = (entry['snapshot'] as Map)['returnProof'] as Map;
    expect(proofInLog['signatureBase64'], '(izpuščeno)');
  });

  OrderLocation lj() => OrderLocation.ljubljana;

  test('dva telefona hkrati dobita različni številki naročila', () async {
    final other = FirestoreStore(firestore: db, storage: _FakeStorage());

    final seqs = await Future.wait([
      repo.reserveOrderSeq(lj()),
      other.reserveOrderSeq(lj(), localNext: 7),
      repo.reserveOrderSeq(lj()),
    ]);

    expect(seqs.toSet(), hasLength(3), reason: 'številka se je podvojila: $seqs');
    final highest = seqs.reduce((a, b) => a > b ? a : b);
    final counters = db.server['meta']!['counters']!;
    expect(counters['nextOrderSeqLjubljana'], highest + 1);
  });

  test('zaostal števec ne more dodeliti številke obstoječega naročila', () async {
    // Števec je zaradi stare napake zaostal za naročili, ki že obstajajo.
    db.server['meta']!['counters']!['nextOrderSeqLjubljana'] = 1;

    final seq = await repo.reserveOrderSeq(lj());

    expect(db.server['orders']!.containsKey(buildOrderId(lj(), seq)), isFalse,
        reason: 'številka $seq je že zasedena');
    expect(seq, greaterThanOrEqualTo(7));
  });

  test('telefon z zastarelim števcem ne povozi naročila drugega telefona',
      () async {
    // Drug telefon je že izdal LJ-007; ta telefon tega še ne ve.
    final theirs = repo.state.orders.first.toJson()
      ..['id'] = 'LJ-007'
      ..['customerName'] = 'DRUGI TELEFON';
    db.remoteWrite('orders', 'LJ-007', theirs, deliver: false);
    db.server['meta']!['counters']!['nextOrderSeqLjubljana'] = 8;
    expect(repo.state.nextOrderSeqLjubljana, 7, reason: 'pogled je zastarel');

    final seq = await repo.reserveOrderSeq(lj());
    final order = repo.createOrder(
      customer: repo.state.customers.first,
      location: lj(),
      channel: OrderChannel.dropoff,
      handover: HandoverMode.customerCollects,
      itemCount: 2,
      reservedSeq: seq,
    );
    await _settle();

    expect(order.id, 'LJ-008');
    expect(db.server['orders']!['LJ-007']!['customerName'], 'DRUGI TELEFON',
        reason: 'naročilo drugega telefona je bilo povoženo');
    expect(db.server['orders']!['LJ-008'], isNotNull);
    expect(db.server['items']!['LJ-008-2'], isNotNull);
  });

  test('brez povezave številke naročila ni mogoče dodeliti', () async {
    db.online = false;

    await expectLater(
      repo.reserveOrderSeq(lj()),
      throwsA(isA<FirebaseException>()),
    );
  });

  test('zapis spremembe števca naročil ne vrne nazaj', () async {
    db.server['meta']!['counters']!['nextOrderSeqLjubljana'] = 50;

    touch(pieces().first, 'karkoli');
    await _settle();

    expect(db.server['meta']!['counters']!['nextOrderSeqLjubljana'], 50,
        reason: 'števca piše samo strežnik ob rezervaciji');
  });

  test('dva telefona hkrati dodata kos: različni številki', () async {
    final other = FirestoreStore(firestore: db, storage: _FakeStorage());
    final order = repo.state.orders.firstWhere(
      (o) => repo.state.itemsOf(o.id).length >= 2,
    );

    final both = await Future.wait([
      repo.reserveItemIndex(order.id),
      other.reserveItemIndex(order.id, localNext: 1),
    ]);

    expect(both.toSet(), hasLength(2), reason: 'številka kosa se je podvojila');
    expect(db.server['orders']![order.id]!['lastItemIndex'], both.reduce((a, b) => a > b ? a : b));
  });
}

void _changedFieldsTests() {
  test('nespremenjen dokument nima polj za zapis', () {
    expect(
      changedFields(
        {
          'a': 1,
          'b': [1, 2],
        },
        {
          'a': 1,
          'b': [1, 2],
        },
      ),
      isEmpty,
    );
  });

  test('vrne samo spremenjena polja, seznami in zapisi v celoti', () {
    final patch = changedFields(
      {
        'status': 'drying',
        'notes': '',
        'history': [
          {'s': 'a'},
        ],
        'proof': {'x': 1, 'y': 2},
      },
      {
        'status': 'finishing',
        'notes': '',
        'history': [
          {'s': 'a'},
          {'s': 'b'},
        ],
        'proof': {'x': 1, 'y': 2},
      },
    );
    expect(patch.keys.toSet(), {'status', 'history'});
    expect(patch['status'], 'finishing');
    // Dodan dogodek se zapiše z arrayUnion, da ne zbriše dogodka drugega
    // telefona.
    expect(
      patch['history'],
      FieldValue.arrayUnion([
        {'s': 'b'},
      ]),
    );
  });

  test('polje, ki ga ni več, se izbriše; novo polje se doda', () {
    final patch = changedFields({'a': 1, 'gone': 2}, {'a': 1, 'new': 3});
    expect(patch['new'], 3);
    expect(patch['gone'], isA<FieldValue>());
    expect(patch.containsKey('a'), isFalse);
  });
}
