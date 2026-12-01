// Napačne različice Firestora so namenoma Fake-i sealed razredov.
// ignore_for_file: subtype_of_sealed_class

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:aladin/core/order_id.dart';
import 'package:aladin/data/app_state.dart';
import 'package:aladin/data/local_files.dart';
import 'package:aladin/data/order_drafts.dart';
import 'package:aladin/data/outbox.dart';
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
          } else if (e.key.contains('.')) {
            // "returnProof.signatureUrl" spremeni eno polje v gnezdenem zapisu.
            final path = e.key.split('.');
            final nested = {...(doc[path[0]] as Map? ?? const {})};
            nested[path[1]] = v;
            doc[path[0]] = nested.cast<String, dynamic>();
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
  FirebaseException _reject(List<_Op> ops, {String code = 'not-found'}) {
    final error = FirebaseException(
      plugin: 'cloud_firestore',
      code: code,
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

  /// Pravila: zapis v zgodovini se sme samo ustvariti, nikoli prepisati.
  bool _historyDenied(List<_Op> ops) => ops.any(
    (o) =>
        o.collection == 'history' &&
        (historyRejected || _rows(server, 'history').containsKey(o.id)),
  );

  void _deliver(List<_Op> ops) {
    if (_missingTarget(server, ops)) throw _reject(ops);
    if (_historyDenied(ops)) throw _reject(ops, code: 'permission-denied');
    _apply(server, ops);
  }

  Future<void> commit(List<_Op> ops) {
    final data = ops.where((o) => o.collection != 'history');
    batches.add([for (final o in data) o.key]);
    for (final o in data.where((o) => o.update)) {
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
    return Future<void>.delayed(
      const Duration(milliseconds: 5),
      () => _deliver(ops),
    );
  }

  /// Firestorova vrsta obstane: povezava je, zapisi pa ne gredo nikamor.
  bool queueStuck = false;

  /// Firestore izgubi svojo vrsto (zavrnitev po zagonu, druga prijava …).
  void dropQueue() {
    _pending.clear();
    local
      ..clear()
      ..addAll({
        for (final e in server.entries)
          e.key: {for (final r in e.value.entries) r.key: _copy(r.value)},
      });
    _notify(local.keys);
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
      try {
        _deliver(ops);
        c.complete();
      } catch (e) {
        c.completeError(e);
      }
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

  @override
  Future<void> waitForPendingWrites() =>
      queueStuck
          ? Future.value()
          : Future.wait([for (final (_, c) in _pending) c.future]);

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
  ]) async => options?.source == Source.server
      ? _DSnap(db._rows(db.server, col)[docId])
      : _snap();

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

/// Storage, pri katerem nalaganje visi, dokler ga test ne konča.
class _UploadStorage extends Fake implements FirebaseStorage {
  final _done = Completer<void>();
  void finish() => _done.complete();

  @override
  Reference ref([String? path]) => _UploadRef(_done.future);
}

class _UploadRef extends Fake implements Reference {
  _UploadRef(this.done);
  final Future<void> done;

  @override
  UploadTask putData(Uint8List data, [SettableMetadata? metadata]) =>
      _UploadTask(done);

  @override
  Future<String> getDownloadURL() async => 'https://podpis.example/x.png';
}

class _UploadTask extends Fake implements UploadTask {
  _UploadTask(this.done);
  final Future<void> done;

  @override
  Future<R> then<R>(
    FutureOr<R> Function(TaskSnapshot) onValue, {
    Function? onError,
  }) =>
      done.then((_) => onValue(_TaskSnapshot()), onError: onError);
}

class _TaskSnapshot extends Fake implements TaskSnapshot {}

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
      expect(db.rejected, isNotEmpty);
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

  /// Pripravljeno naročilo in dokazilo s podpisom.
  (String, ReturnProof) signedReturn(Repository r) {
    final order = r.state.orders.firstWhere(
      (o) => r.state.itemsOf(o.id).every((i) => i.status == RugStatus.ready),
    );
    return (
      order.id,
      ReturnProof(
        returnedAt: DateTime.now(),
        userId: 'u-marko',
        userName: 'Marko',
        scannedItemIds: const [],
        signatureBase64: 'UE5HREFUQQ==',
      ),
    );
  }

  Future<Repository> withStorage(_UploadStorage storage) async {
    final r = Repository(FirestoreStore(firestore: db, storage: storage));
    await r.init();
    await _settle();
    r.setCurrentUser('u-marko');
    addTearDown(r.dispose);
    return r;
  }

  test('nalaganje podpisa obstane: vračilo in vse delo za njim je v bazi',
      () async {
    // Vzrok izgube 25.–27. 11. 2026: zapis je čakal na podpis, vse naslednje
    // delo pa za njim, samo v pomnilniku telefona.
    final r = await withStorage(_UploadStorage());
    final (orderId, proof) = signedReturn(r);
    final rug = r.state.items.firstWhere(
      (i) => i.orderId != orderId && i.status == RugStatus.drying,
    );

    r.completeReturn(orderId, proof);
    r.setMeasurements(
      rug.id,
      widthCm: 200,
      lengthCm: 300,
      rugType: r.state.rugTypes.first,
    );
    final darja = r.createCustomer(type: CustomerType.private, name: 'Darja');
    final order = r.createOrder(
      customer: darja,
      location: lj(),
      channel: OrderChannel.dropoff,
      handover: HandoverMode.customerCollects,
      itemCount: 1,
      reservedSeq: 295,
    );
    await _settle();

    final saved = db.server['orders']![orderId]!;
    expect(saved['status'], 'completed');
    expect((saved['returnProof'] as Map)['signatureBase64'], 'UE5HREFUQQ==');
    expect(db.server['items']![rug.id]!['lengthCm'], 300);
    expect(db.server['customers']!.containsKey(darja.id), isTrue);
    expect(db.server['orders']!.containsKey(order.id), isTrue);

    // Posnetek z drugega telefona ne sme ničesar vrniti nazaj.
    final x = r.state.items.firstWhere((i) => i.id != rug.id);
    db.remoteWrite('items', x.id, x.toJson());
    db._notify(['customers', 'orders', 'items', 'meta']);
    await _settle();

    expect(r.state.order(orderId)!.status, OrderStatus.completed);
    expect(r.state.item(rug.id)!.lengthCm, 300);
    expect(r.state.customer(darja.id)?.name, 'Darja');
    expect(r.state.order(order.id), isNotNull);
    expect(r.syncStatus.state.pending, 0, reason: 'podpis ni čakajoč zapis');
  });

  test('brez povezave je vračilo takoj v čakalni vrsti naprave', () async {
    final r = await withStorage(_UploadStorage());
    final (orderId, proof) = signedReturn(r);
    db.goOffline();

    r.completeReturn(orderId, proof);

    expect(db.local['orders']![orderId]!['status'], 'completed',
        reason: 'zaprtje aplikacije takoj po podpisu ne sme izgubiti vračila');
    db.reconnect();
    await _settle();
    expect(db.server['orders']![orderId]!['status'], 'completed');
  });

  test('naložen podpis zamenja base64 z URL-jem in ne povozi ničesar drugega',
      () async {
    final storage = _UploadStorage();
    final r = await withStorage(storage);
    final (orderId, proof) = signedReturn(r);
    r.completeReturn(orderId, proof);
    await _settle();

    // Med nalaganjem drug telefon spremeni opombo naročila.
    db.remoteWrite('orders', orderId, {
      ...db.server['orders']![orderId]!,
      'notes': 'DRUGI TELEFON',
    });
    storage.finish();
    await _settle();

    final doc = db.server['orders']![orderId]!;
    final saved = doc['returnProof'] as Map;
    expect(saved['signatureUrl'], 'https://podpis.example/x.png');
    expect(saved['signatureBase64'], isNull);
    expect(saved['userName'], 'Marko');
    expect(doc['notes'], 'DRUGI TELEFON');
    expect(doc['status'], 'completed');
    expect(r.state.order(orderId)!.returnProof!.hasSignature, isTrue);
  });

  test('zapisi izpred ponovnega zagona se štejejo med čakajoče', () async {
    db.goOffline();
    touch(pieces().first, 'pred zagonom');

    final r = Repository(
      FirestoreStore(firestore: db, storage: _FakeStorage()),
      stallDelay: const Duration(milliseconds: 20),
    );
    addTearDown(r.dispose);
    await r.init();
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(r.syncStatus.state.stalled, 1);

    db.reconnect();
    await _settle();
    expect(r.syncStatus.state.pending, 0);
    expect(r.syncStatus.state.stalled, 0);
  });

  // ------------------------------------------------ kopija na telefonu

  Future<Repository> phone(LocalFiles files, {String user = 'u-marko'}) async {
    final r = Repository(
      FirestoreStore(
        firestore: db,
        storage: _FakeStorage(),
        outbox: Outbox(files),
      ),
      sentNoticeDuration: const Duration(milliseconds: 500),
    );
    await r.init();
    await _settle();
    r.setCurrentUser(user);
    addTearDown(r.dispose);
    return r;
  }

  test('sprememba je na disku pred pošiljanjem in izgine ob potrditvi',
      () async {
    final files = MemoryFiles();
    final r = await phone(files);

    r.updateItemNotes(pieces().first, notes: 'x');
    expect(Outbox(files).list(), hasLength(1));
    await _settle();
    expect(Outbox(files).list(), isEmpty);
  });

  test('Firestore izgubi vrsto, aplikacija se zapre: delo pride v bazo',
      () async {
    final files = MemoryFiles();
    final r = await phone(files);
    final rug = r.state.items.firstWhere((i) => i.status == RugStatus.drying);
    db.goOffline();
    r.setMeasurements(
      rug.id,
      widthCm: 200,
      lengthCm: 300,
      rugType: r.state.rugTypes.first,
    );
    final miha = r.createCustomer(type: CustomerType.private, name: 'Miha');
    final order = r.createOrder(
      customer: miha,
      location: lj(),
      channel: OrderChannel.dropoff,
      handover: HandoverMode.customerCollects,
      itemCount: 2,
      reservedSeq: 400,
    );
    db.dropQueue();
    db.online = true;

    final again = await phone(files); // nov zagon
    expect(again.state.customer(miha.id), isNull);
    expect(again.syncStatus.state.stored, 3);
    await again.recoverUnsent();
    await _settle();

    expect(db.server['items']![rug.id]!['lengthCm'], 300);
    expect(db.server['customers']![miha.id]!['name'], 'Miha');
    expect(db.server['orders']!.containsKey(order.id), isTrue);
    expect(db.server['items']!.containsKey('${order.id}-2'), isTrue);
    expect(again.state.order(order.id), isNotNull);
    expect(Outbox(files).list(), isEmpty);
    expect(again.syncStatus.state.sent, 3, reason: 'obvestilo o uspehu');
    expect(again.syncStatus.state.stored, 0);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(again.syncStatus.state.sent, 0, reason: 'obvestilo samo izgine');
  });

  test('ista sprememba se ne zapiše dvakrat in ne povozi novejše', () async {
    final files = MemoryFiles();
    final r = await phone(files);
    final id = pieces().first;
    db.goOffline();
    r.updateItemNotes(id, notes: 'moje');

    // Firestorova vrsta obstane, kopijo pošlje nov zagon.
    db
      ..online = true
      ..queueStuck = true;
    final again = await phone(files);
    await again.recoverUnsent();
    expect(db.server['items']![id]!['notes'], 'moje');

    // Nekdo opombo popravi, NATO se stara vrsta vendarle sprosti.
    db.remoteWrite('items', id, {
      ...db.server['items']![id]!,
      'notes': 'novejše',
    });
    db.reconnect();
    await _settle();

    expect(db.server['items']![id]!['notes'], 'novejše');
    expect(r.syncStatus.state.failed, 0, reason: 'sprememba JE v bazi');
  });

  test('zadržana sprememba ne povozi tega, kar je medtem spremenil drug',
      () async {
    final files = MemoryFiles();
    final r = await phone(files);
    final id = pieces().first;
    db.goOffline();
    r.updateItemNotes(id, notes: 'moje', condition: 'madež');
    db.dropQueue();
    db.remoteWrite('items', id, {
      ...db.server['items']![id]!,
      'notes': 'DRUGI TELEFON',
    });
    db.online = true;

    final again = await phone(files);
    await again.recoverUnsent();
    await _settle();

    expect(db.server['items']![id]!['notes'], 'DRUGI TELEFON');
    expect(db.server['items']![id]!['condition'], 'madež');
    expect(again.syncStatus.state.conflicts, 1);
    expect(again.unsent.single.writes.single.after!['notes'], 'moje',
        reason: 'izgubiti se ne sme niti to, česar ne pošljemo');
    again.dismissUnsent(again.unsent.single.id);
    expect(again.syncStatus.state.conflicts, 0);
  });

  test('nova stranka z zasedenim ID-jem naročila ne povozi naročila',
      () async {
    final files = MemoryFiles();
    final r = await phone(files);
    db.goOffline();
    final o = r.createOrder(
      customer: r.state.customers.first,
      location: lj(),
      channel: OrderChannel.dropoff,
      handover: HandoverMode.customerCollects,
      itemCount: 1,
      reservedSeq: 295,
    );
    db.dropQueue();
    db.remoteWrite('orders', o.id, {
      ...o.toJson(),
      'customerName': 'Miran Kepič',
    });
    db.online = true;

    final again = await phone(files);
    await again.recoverUnsent();
    await _settle();

    expect(db.server['orders']![o.id]!['customerName'], 'Miran Kepič');
    expect(again.syncStatus.state.conflicts, 1);
  });

  test('brez povezave ostane na telefonu; spremembe drugega uporabnika počakajo',
      () async {
    final files = MemoryFiles();
    final r = await phone(files);
    db.goOffline();
    r.updateItemNotes(pieces().first, notes: 'moje');
    db.dropQueue();

    final again = await phone(files);
    await again.recoverUnsent();
    expect(Outbox(files).list(), hasLength(1));

    db.online = true;
    final other = await phone(files, user: 'u-nal');
    await other.recoverUnsent();
    expect(Outbox(files).list(), hasLength(1));
  });

  test('vrnitev povezave: pošiljam → uspelo', () async {
    final files = MemoryFiles();
    final r = Repository(
      FirestoreStore(
        firestore: db,
        storage: _FakeStorage(),
        outbox: Outbox(files),
      ),
      offlineDelay: const Duration(milliseconds: 10),
    );
    addTearDown(r.dispose);
    await r.init();
    await _settle();
    r.setCurrentUser('u-marko');
    final seen = <int>[];
    r.syncStatus.addListener((s) => seen.add(s.syncing));
    db.goOffline();
    await Future<void>.delayed(const Duration(milliseconds: 40));
    r
      ..updateItemNotes(pieces()[0], notes: 'a')
      ..updateItemNotes(pieces()[1], notes: 'b');
    expect(r.syncStatus.state.pending, 2);
    db.online = true;
    db._notify(['meta']); // povezava je, zapisi še potujejo
    await Future<void>.delayed(const Duration(milliseconds: 5));
    expect(r.syncStatus.state.syncing, 2);
    db.reconnect();
    await _settle();
    expect(seen, contains(2));
    expect(r.syncStatus.state.syncing, 0);
    expect(r.syncStatus.state.sent, 2);
  });

  test('telefon ne more pisati: delo gre v bazo, opozorilo pa se pokaže',
      () async {
    final r = await phone(UnavailableFiles());
    expect(r.syncStatus.state.storageFailing, isTrue,
        reason: 'pokaže se že ob zagonu, pred prvim delom');
    final id = pieces().first;

    r.updateItemNotes(id, notes: 'x');
    await _settle();

    expect(db.server['items']![id]!['notes'], 'x');
    expect(r.syncStatus.state.storageFailing, isTrue);
    expect(r.syncStatus.state.checked, isTrue);
  });

  // ---------------------------------------------- naročila brez povezave

  OrderDraft draft(Repository r, String id, {int? seq}) => OrderDraft(
        id: id,
        at: DateTime(2026, 12, 1, 8, id.codeUnitAt(0)),
        customer: r.state.customers.first,
        location: lj(),
        channel: OrderChannel.dropoff,
        handover: HandoverMode.customerCollects,
        itemCount: 2,
        notes: id,
        seq: seq,
      );

  test('naročila brez povezave dobijo številke po vrsti, ko se vrne', () async {
    final files = MemoryFiles();
    final r = await phone(files);
    final d = OrderDraftsNotifier(files, () => r);
    addTearDown(d.dispose);
    db.goOffline();
    d
      ..add(draft(r, 'a'))
      ..add(draft(r, 'b'));
    await d.process();
    expect(d.state.every((x) => !x.isDone), isTrue);

    // Aplikacija se zapre in znova odpre.
    final d2 = OrderDraftsNotifier(files, () => r);
    addTearDown(d2.dispose);
    expect(d2.state, hasLength(2));
    db.reconnect();
    await _settle();
    await d2.process();
    await _settle();

    expect([for (final x in d2.state) x.orderId], ['LJ-007', 'LJ-008']);
    expect(db.server['orders']!['LJ-007']!['notes'], 'a');
    expect(db.server['orders']!['LJ-008']!['notes'], 'b');
    d2.remove('a');
    expect(files.readAll('drafts').keys, ['b']);
  });

  test('zaprtje med dodelitvijo in shranjevanjem ne ustvari dveh naročil',
      () async {
    final files = MemoryFiles();
    final r = await phone(files);
    final seq = await r.reserveOrderSeq(lj());
    final first = OrderDraftsNotifier(files, () => r);
    addTearDown(first.dispose);
    first.add(draft(r, 'a', seq: seq)); // številka je že zapisana
    await first.process();
    await _settle();
    // Kot da "ustvarjeno" ni bilo zapisano.
    files.write('drafts', 'a', draft(r, 'a', seq: seq).toJson());

    final again = OrderDraftsNotifier(files, () => r);
    addTearDown(again.dispose);
    await again.process();
    await _settle();

    final mine = r.state.orders.where((o) => o.notes == 'a');
    expect(mine.map((o) => o.id), [buildOrderId(lj(), seq)]);
  });

  // --------------------------------------------------------- številke

  test('števec, ki zaostaja, ne zapolni vrzeli izbrisanih naročil', () async {
    final order = repo.createOrder(
      customer: repo.state.customers.first,
      location: lj(),
      channel: OrderChannel.dropoff,
      handover: HandoverMode.customerCollects,
      itemCount: 1,
      reservedSeq: 50,
    );
    await _settle();
    db.server['meta']!['counters']!['nextOrderSeqLjubljana'] = 1;
    final others = {for (final o in repo.state.orders) o.id};
    repo.deleteOrder('LJ-003');
    await _settle();

    expect(await repo.reserveOrderSeq(lj()), 51);
    expect({for (final o in repo.state.orders) o.id},
        others.difference({'LJ-003'}));
    expect(repo.state.order(order.id), isNotNull);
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
