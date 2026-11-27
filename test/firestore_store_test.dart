// Napačne različice Firestora so namenoma Fake-i sealed razredov.
// ignore_for_file: subtype_of_sealed_class

import 'dart:async';
import 'dart:convert';

import 'package:aladin/data/app_state.dart';
import 'package:aladin/data/repository.dart';
import 'package:aladin/data/seed.dart';
import 'package:aladin/data/store.dart';
import 'package:aladin/models/customer.dart';
import 'package:aladin/models/enums.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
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

class _Op {
  _Op.set(this.collection, this.id, this.data, {this.merge = false})
    : delete = false;
  _Op.delete(this.collection, this.id)
    : delete = true,
      data = null,
      merge = false;

  final String collection;
  final String id;
  final Map<String, dynamic>? data;
  final bool delete;
  final bool merge;

  String get key => '$collection/$id';
}

class _FakeDb extends Fake implements FirebaseFirestore {
  final server = <String, _Rows>{};
  final local = <String, _Rows>{};

  /// En vnos na `commit()`: ključi zapisanih dokumentov, npr. `items/1-2`.
  final batches = <List<String>>[];

  bool online = true;
  final _pending = <(List<_Op>, Completer<void>)>[];
  final _listeners = <String, List<void Function()>>{};

  _Rows _rows(Map<String, _Rows> db, String c) => db.putIfAbsent(c, () => {});

  /// Napolni "strežnik" in lokalni pogled z istimi podatki.
  void seed(String collection, String id, Map<String, dynamic> json) {
    _rows(server, collection)[id] = _copy(json);
    _rows(local, collection)[id] = _copy(json);
  }

  void _apply(Map<String, _Rows> db, List<_Op> ops) {
    for (final op in ops) {
      final rows = _rows(db, op.collection);
      if (op.delete) {
        rows.remove(op.id);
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

  Future<void> commit(List<_Op> ops) {
    batches.add([for (final o in ops) o.key]);
    _apply(local, ops);
    _notify(ops.map((o) => o.collection));
    if (!online) {
      final c = Completer<void>();
      _pending.add((ops, c));
      return c.future;
    }
    // Potrditev strežnika pride PO lokalnem posnetku.
    return Future<void>.delayed(
      const Duration(milliseconds: 5),
      () => _apply(server, ops),
    );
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

  /// Telefon spet dobi signal: čakajoči zapisi gredo na strežnik po vrsti,
  /// nato telefon prejme strežniško stanje.
  void reconnect() {
    online = true;
    for (final (ops, c) in _pending) {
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

class _DSnap extends Fake implements DocumentSnapshot<Map<String, dynamic>> {
  _DSnap(this._data);
  final Map<String, dynamic>? _data;
  @override
  Map<String, dynamic>? data() => _data;
}

class _FakeCollection extends Fake
    implements CollectionReference<Map<String, dynamic>> {
  _FakeCollection(this.db, this.name);
  final _FakeDb db;
  final String name;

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
      _DSnap(db._rows(db.local, col)[docId]);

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
        data as Map<String, dynamic>,
        merge: options?.merge ?? false,
      ),
    );
  }

  @override
  void delete(DocumentReference document) {
    final d = document as _FakeDoc;
    ops.add(_Op.delete(d.col, d.docId));
  }

  @override
  Future<void> commit() => db.commit(ops);
}

class _FakeStorage extends Fake implements FirebaseStorage {}

// ---------------------------------------------------------------------------

Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 30));

void main() {
  group('Repository + FirestoreStore', _repositoryTests);
  group('FirestoreStore', _storeTests);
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
}
