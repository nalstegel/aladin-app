import 'package:flutter/foundation.dart';

import 'local_files.dart';

/// Ena sprememba dokumenta, kot jo je naredil ta telefon.
class OutboxWrite {
  const OutboxWrite({
    required this.collection,
    required this.id,
    required this.historyId,
    this.before,
    this.after,
  });

  final String collection;
  final String id;

  /// Zapis v zbirki `history`, ki gre v bazo v ISTEM paketu kot sprememba: če
  /// obstaja, je sprememba že v bazi.
  final String historyId;

  /// null = nov dokument.
  final Map<String, dynamic>? before;

  /// null = izbrisan dokument.
  final Map<String, dynamic>? after;

  String get key => '$collection/$id';

  Map<String, dynamic> toJson() => {
        'collection': collection,
        'id': id,
        'historyId': historyId,
        'before': before,
        'after': after,
      };

  factory OutboxWrite.fromJson(Map<String, dynamic> j) => OutboxWrite(
        collection: j['collection'] as String,
        id: j['id'] as String,
        historyId: j['historyId'] as String,
        before: j['before'] as Map<String, dynamic>?,
        after: j['after'] as Map<String, dynamic>?,
      );
}

/// Eno shranjevanje (ena dejanje zaposlenega), ki ga strežnik še ni potrdil.
class OutboxEntry {
  const OutboxEntry({
    required this.id,
    required this.at,
    required this.userId,
    required this.userName,
    required this.writes,
    this.conflict = false,
  });

  final String id;
  final DateTime at;
  final String userId;
  final String userName;
  final List<OutboxWrite> writes;

  /// Baza ima medtem drugačne podatke, zato spremembe ne zapišemo sami: ostane
  /// tu, da jo zaposleni pregleda.
  final bool conflict;

  OutboxEntry copyWith({List<OutboxWrite>? writes, bool? conflict}) =>
      OutboxEntry(
        id: id,
        at: at,
        userId: userId,
        userName: userName,
        writes: writes ?? this.writes,
        conflict: conflict ?? this.conflict,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'at': at.toIso8601String(),
        'userId': userId,
        'userName': userName,
        'conflict': conflict,
        'writes': [for (final w in writes) w.toJson()],
      };

  factory OutboxEntry.fromJson(Map<String, dynamic> j) => OutboxEntry(
        id: j['id'] as String,
        at: DateTime.parse(j['at'] as String),
        userId: j['userId'] as String? ?? '',
        userName: j['userName'] as String? ?? '',
        conflict: j['conflict'] as bool? ?? false,
        writes: [
          for (final w in j['writes'] as List)
            OutboxWrite.fromJson(w as Map<String, dynamic>),
        ],
      );
}

/// Lastna kopija vsega, kar še ni potrjeno v bazi.
///
/// Firestore ima svojo čakalno vrsto, a je vezana na prijavljenega uporabnika,
/// zavrnjen zapis pa po ponovnem zagonu iz nje izgine brez sledu. Ta kopija
/// ostane, dokler strežnik spremembe ne potrdi.
class Outbox {
  Outbox(this._files);
  final LocalFiles _files;
  static const _folder = 'outbox';

  /// Ali zadnji poskus pisanja na telefon ni uspel (poln, pokvarjen).
  bool get failing => _failing;
  bool _failing = false;

  /// Preveri, ali je na telefon mogoče pisati.
  void check() {
    try {
      _files
        ..write('check', 'check', const {'ok': true})
        ..delete('check', 'check');
      _failing = false;
    } catch (e) {
      debugPrint('Na telefon ni mogoče pisati: $e');
      _failing = true;
    }
  }

  List<OutboxEntry> list() {
    final out = <OutboxEntry>[];
    final Map<String, Map<String, dynamic>> files;
    try {
      files = _files.readAll(_folder);
    } catch (e) {
      debugPrint('Kopij na telefonu ni mogoče prebrati: $e');
      _failing = true;
      return out;
    }
    for (final j in files.values) {
      try {
        out.add(OutboxEntry.fromJson(j));
      } catch (e) {
        debugPrint('Neveljaven zapis v čakalni vrsti: $e');
      }
    }
    return out..sort((a, b) => a.id.compareTo(b.id));
  }

  /// Napaka diska ne sme ustaviti dela: Firestore spremembo še vedno dobi.
  void put(OutboxEntry e) {
    try {
      _files.write(_folder, e.id, e.toJson());
      _failing = false;
    } catch (err) {
      debugPrint('Kopije spremembe ni bilo mogoče zapisati: $err');
      _failing = true;
    }
  }

  void remove(String id) {
    try {
      _files.delete(_folder, id);
    } catch (err) {
      debugPrint('Kopije spremembe ni bilo mogoče odstraniti: $err');
    }
  }
}
