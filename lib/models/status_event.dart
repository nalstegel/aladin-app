import 'enums.dart';

/// Zapis v zgodovini preproge — kdo je kdaj kaj naredil.
class StatusEvent {
  final RugStatus status;
  final DateTime at;
  final String userId;
  final String userName;
  final String note;

  /// Vsi podatki kosa ob tem dogodku (mere, vrsta, cene, doplačila, popust,
  /// opombe, stanje …), da se iz zgodovine vidi, kaj je veljalo takrat — tudi
  /// če bi se kos pozneje povozil. Starejši dogodki tega polja nimajo.
  final Map<String, dynamic>? data;

  const StatusEvent({
    required this.status,
    required this.at,
    required this.userId,
    required this.userName,
    this.note = '',
    this.data,
  });

  StatusEvent copyWith({Map<String, dynamic>? data}) => StatusEvent(
        status: status,
        at: at,
        userId: userId,
        userName: userName,
        note: note,
        data: data ?? this.data,
      );

  Map<String, dynamic> toJson() => {
        'status': status.name,
        'at': at.toIso8601String(),
        'userId': userId,
        'userName': userName,
        'note': note,
        if (data != null) 'data': data,
      };

  factory StatusEvent.fromJson(Map<String, dynamic> j) => StatusEvent(
        status: RugStatus.values.byName(j['status'] as String),
        at: DateTime.parse(j['at'] as String),
        userId: j['userId'] as String? ?? '',
        userName: j['userName'] as String? ?? '',
        note: j['note'] as String? ?? '',
        data: (j['data'] as Map?)?.cast<String, dynamic>(),
      );
}
