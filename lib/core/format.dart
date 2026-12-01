import 'package:intl/intl.dart';

/// Slovensko oblikovanje datumov, cen in površin.
class Fmt {
  static final _date = DateFormat('d. M. yyyy');
  static final _dateShort = DateFormat('d. M.');
  static final _time = DateFormat('HH:mm');
  static final _dateTime = DateFormat('d. M. yyyy ob HH:mm');

  static const _dni = [
    'ponedeljek',
    'torek',
    'sreda',
    'četrtek',
    'petek',
    'sobota',
    'nedelja',
  ];

  static String date(DateTime? d) => d == null ? '—' : _date.format(d);
  static String dateShort(DateTime? d) => d == null ? '—' : _dateShort.format(d);
  static String time(DateTime? d) => d == null ? '—' : _time.format(d);
  static String dateTime(DateTime? d) => d == null ? '—' : _dateTime.format(d);

  /// Dogovorjen je samo dan: termin od 00:00 do 23:59.
  static bool isAllDay(DateTime? start, DateTime? end) =>
      start != null &&
      end != null &&
      start.hour == 0 &&
      start.minute == 0 &&
      end.hour == 23 &&
      end.minute == 59;

  /// "08:00–10:00" za časovno okno prevzema ali vračila, ali samo uro, če okno
  /// nima konca ali se konča ob začetku (točna ura).
  static String timeRange(DateTime? start, DateTime? end) {
    if (start == null) return '—';
    if (isAllDay(start, end)) return 'ura ni dogovorjena';
    if (end == null || end == start) return time(start);
    return '${time(start)}–${time(end)}';
  }

  /// "Jutri, 3. 11. · 08:00–10:00" — dan in časovno okno dogovorjenega vračila.
  static String dayWindow(DateTime? start, DateTime? end) =>
      start == null ? '—' : '${dayHeader(start)} · ${timeRange(start, end)}';

  static String weekday(DateTime d) => _dni[d.weekday - 1];

  /// "danes", "jutri", "sreda, 12. 3." — kot na listu, ki ga zamenjujemo.
  static String dayHeader(DateTime d) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final target = DateTime(d.year, d.month, d.day);
    final diff = target.difference(today).inDays;
    if (diff == 0) return 'Danes, ${_dateShort.format(d)}';
    if (diff == 1) return 'Jutri, ${_dateShort.format(d)}';
    if (diff == -1) return 'Včeraj, ${_dateShort.format(d)}';
    final name = weekday(d);
    return '${name[0].toUpperCase()}${name.substring(1)}, ${_dateShort.format(d)}';
  }

  static String money(double v) =>
      '${v.toStringAsFixed(2).replaceAll('.', ',')} €';

  static String m2(double v) =>
      '${v.toStringAsFixed(2).replaceAll('.', ',')} m²';

  static String cm(double? v) =>
      v == null ? '—' : '${v.toStringAsFixed(0)} cm';

  /// "2,00 × 3,00 m"
  static String dimensions(double? wCm, double? lCm) {
    if (wCm == null || lCm == null) return '—';
    String m(double c) => (c / 100).toStringAsFixed(2).replaceAll('.', ',');
    return '${m(wCm)} × ${m(lCm)} m';
  }

  /// Slovenska množina: 0 = ednina (1, 21, …), 1 = dvojina (2, 22, …),
  /// 2 = množina za 3 in 4, 3 = ostalo. Zadnja števka odloča, razen pri 11–14
  /// (11 kosov, ne "11 kos").
  static int pluralForm(int n) {
    final mod100 = n % 100;
    final mod10 = n % 10;
    if (mod100 == 1 || (mod10 == 1 && mod100 != 11)) return 0;
    if (mod100 == 2 || (mod10 == 2 && mod100 != 12)) return 1;
    if ((mod10 == 3 || mod10 == 4) && mod100 != 13 && mod100 != 14) return 2;
    return 3;
  }

  static String _plural(
    int n,
    String one,
    String two,
    String few,
    String many,
  ) => '$n ${[one, two, few, many][pluralForm(n)]}';

  /// "1 kos", "2 kosa", "3 kosi", "5 kosov"
  static String pieces(int n) => _plural(n, 'kos', 'kosa', 'kosi', 'kosov');

  /// "1 naročilo", "2 naročili", "3 naročila", "5 naročil" — za števce, ki
  /// štejejo naročila (in ne kosov), da enota ni nikoli skrita (V10 §5).
  static String orders(int n) =>
      _plural(n, 'naročilo', 'naročili', 'naročila', 'naročil');

  /// "031353517" → "031 353 517", "+38631353517" → "+386 31 353 517".
  /// Vse, kar ni prepoznana slovenska številka, ostane kot je bilo vpisano.
  static String phone(String raw) {
    final digits = raw.replaceAll(RegExp(r'[\s/\-().]'), '');
    String groups(String d) => d.length == 8
        ? '${d.substring(0, 2)} ${d.substring(2, 5)} ${d.substring(5)}'
        : d;
    if (RegExp(r'^0\d{8}$').hasMatch(digits)) {
      return '${digits.substring(0, 3)} ${digits.substring(3, 6)} '
          '${digits.substring(6)}';
    }
    for (final prefix in ['+386', '00386']) {
      if (digits.startsWith(prefix) && digits.length == prefix.length + 8) {
        return '+386 ${groups(digits.substring(prefix.length))}';
      }
    }
    return raw.trim();
  }

  /// Povprečen čas v statistiki: "40 min", "18 h", "3,5 d". Dolžina namesto
  /// sklanjanja ("3,5 dneva"), da ni slovničnih izjem.
  static String duration(Duration d) {
    if (d.inHours < 1) return '${d.inMinutes} min';
    if (d.inHours < 24) return '${d.inHours} h';
    final days = d.inMinutes / Duration.minutesPerDay;
    return '${days.toStringAsFixed(1).replaceAll('.', ',')} d';
  }

  static String relative(DateTime d) {
    final diff = DateTime.now().difference(d);
    if (diff.inMinutes < 1) return 'pravkar';
    if (diff.inMinutes < 60) return 'pred ${diff.inMinutes} min';
    if (diff.inHours < 24) return 'pred ${diff.inHours} h';
    if (diff.inDays == 1) return 'včeraj';
    if (diff.inDays < 7) return 'pred ${diff.inDays} dnevi';
    return date(d);
  }
}
