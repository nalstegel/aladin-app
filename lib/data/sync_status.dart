import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Kaj ta telefon ve o shranjevanju — da zaposleni ne dela "na slepo".
///
/// Brez tega se neuspel zapis ni videl nikjer: telefon je kazal spremembo,
/// baza pa je ni dobila, in ob naslednjem zagonu je delo "izginilo".
class SyncStatus {
  const SyncStatus({this.pending = 0, this.failed = 0, this.offline = false});

  /// Zapisi, ki jih strežnik še ni potrdil (brez signala ostanejo v vrsti na
  /// telefonu in gredo v bazo, ko se povezava vrne).
  final int pending;

  /// Zapisi, ki jih je baza zavrnila — teh sprememb v bazi NI.
  final int failed;

  /// Telefon strežnika ne doseže: ne pošilja in ne prejema sprememb drugih.
  final bool offline;

  bool get needsAttention => failed > 0 || offline;

  SyncStatus copyWith({int? pending, int? failed, bool? offline}) => SyncStatus(
        pending: pending ?? this.pending,
        failed: failed ?? this.failed,
        offline: offline ?? this.offline,
      );
}

/// Hrani [SyncStatus]; piše vanj [Repository], bere ga trak v `AppShell`.
class SyncStatusNotifier extends StateNotifier<SyncStatus> {
  SyncStatusNotifier() : super(const SyncStatus());

  void update(SyncStatus Function(SyncStatus current) change) {
    state = change(state);
  }
}
