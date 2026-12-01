import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Kaj ta telefon ve o shranjevanju — da zaposleni ne dela "na slepo".
///
/// Brez tega se neuspel zapis ni videl nikjer: telefon je kazal spremembo,
/// baza pa je ni dobila, in ob naslednjem zagonu je delo "izginilo".
class SyncStatus {
  const SyncStatus({
    this.pending = 0,
    this.failed = 0,
    this.offline = false,
    this.stalled = 0,
    this.stored = 0,
    this.conflicts = 0,
    this.syncing = 0,
    this.sent = 0,
    this.storageFailing = false,
    this.checked = false,
  });

  /// Zapisi, ki jih strežnik še ni potrdil (brez signala ostanejo v vrsti na
  /// telefonu in gredo v bazo, ko se povezava vrne).
  final int pending;

  /// Zapisi, ki jih je baza zavrnila — teh sprememb v bazi NI.
  final int failed;

  /// Telefon strežnika ne doseže: ne pošilja in ne prejema sprememb drugih.
  final bool offline;

  /// Zapisi, ki na potrditev čakajo predolgo, čeprav je povezava videti v redu.
  /// Na drugih telefonih jih ni.
  final int stalled;

  /// Spremembe izpred ponovnega zagona, ki so še samo na tem telefonu.
  final int stored;

  /// Spremembe, ki jih ni mogoče poslati same, ker ima baza medtem drugačne
  /// podatke. Ostanejo na telefonu (Več → Varnostne kopije).
  final int conflicts;

  /// Koliko zadržanih sprememb se prav zdaj pošilja.
  final int syncing;

  /// Koliko zadržanih sprememb je bilo pravkar poslanih (kratko obvestilo).
  final int sent;

  /// Varnostne kopije na telefon ni mogoče zapisati (poln ali pokvarjen).
  final bool storageFailing;

  /// Ali je po zagonu že preverjeno, da na telefonu ni starih zapisov.
  final bool checked;

  bool get needsAttention =>
      storageFailing ||
      failed > 0 || offline || stalled > 0 || conflicts > 0 || stored > 0;

  SyncStatus copyWith({
    int? pending,
    int? failed,
    bool? offline,
    int? stalled,
    int? stored,
    int? conflicts,
    int? syncing,
    int? sent,
    bool? storageFailing,
    bool? checked,
  }) =>
      SyncStatus(
        pending: pending ?? this.pending,
        failed: failed ?? this.failed,
        offline: offline ?? this.offline,
        stalled: stalled ?? this.stalled,
        stored: stored ?? this.stored,
        conflicts: conflicts ?? this.conflicts,
        syncing: syncing ?? this.syncing,
        sent: sent ?? this.sent,
        storageFailing: storageFailing ?? this.storageFailing,
        checked: checked ?? this.checked,
      );
}

/// Hrani [SyncStatus]; piše vanj [Repository], bere ga trak v `AppShell`.
class SyncStatusNotifier extends StateNotifier<SyncStatus> {
  SyncStatusNotifier() : super(const SyncStatus());

  void update(SyncStatus Function(SyncStatus current) change) {
    state = change(state);
  }
}
