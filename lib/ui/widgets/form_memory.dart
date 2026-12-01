import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme.dart';
import '../../data/local_files.dart';
import '../../data/providers.dart';
import '../../models/rug_item.dart';

/// Nedokončan vnos preživi zaprtje aplikacije.
///
/// Vsak `setState` zapiše polja na telefon. Ko zaposleni obrazec sam zapre ali
/// shrani, se zapis izbriše; če se aplikacija vmes ugasne, ostane in se ob
/// naslednjem odprtju istega obrazca obnovi.
mixin FormMemory<T extends ConsumerStatefulWidget> on ConsumerState<T> {
  static const _folder = 'forms';
  static const _maxAge = Duration(days: 3);

  late final LocalFiles _files = ref.read(localFilesProvider);
  bool _ready = false;

  /// Ali so na zaslonu obnovljena polja (za opombo [RestoredNote]).
  bool formRestored = false;

  /// Ime zapisa; samo znaki, dovoljeni v imenu datoteke.
  String get formKey;

  /// Stanje podatkov, na katere se vnos nanaša. Če se je medtem spremenilo
  /// (kos je obračunal nekdo drug), se star vnos zavrže.
  String get formVersion => '';

  /// null = ni česa zapomniti.
  Map<String, dynamic>? formToJson();
  void formFromJson(Map<String, dynamic> json);

  /// Obrazec, ki je vedno na zaslonu, vnosa ob zaprtju ne zavrže.
  bool get keepFormOnClose => false;

  /// Na koncu `initState`.
  void restoreForm() {
    try {
      final j = _files.readAll(_folder)[formKey];
      if (j != null) {
        final at = DateTime.parse(j['at'] as String);
        if (j['version'] == formVersion &&
            DateTime.now().difference(at) < _maxAge) {
          formFromJson(j['data'] as Map<String, dynamic>);
          formRestored = true;
        } else {
          _files.delete(_folder, formKey);
        }
      }
    } catch (e) {
      debugPrint('Vnosa ni bilo mogoče obnoviti: $e');
    }
    _ready = true;
  }

  void rememberForm() {
    if (!_ready || !mounted) return;
    try {
      final data = formToJson();
      if (data == null) {
        _files.delete(_folder, formKey);
      } else {
        _files.write(
          _folder,
          formKey,
          {
            'at': DateTime.now().toIso8601String(),
            'version': formVersion,
            'data': data,
          },
          durable: false,
        );
      }
    } catch (e) {
      debugPrint('Vnosa ni bilo mogoče zapomniti: $e');
    }
  }

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    rememberForm();
  }

  @override
  void dispose() {
    if (_ready && !keepFormOnClose) {
      try {
        _files.delete(_folder, formKey);
      } catch (_) {}
    }
    super.dispose();
  }
}

/// Vnos za kos velja, dokler se kos ni premaknil ali spremenil.
String itemFormVersion(RugItem i) =>
    '${i.status.name}|${i.history.length}|${i.widthCm}|${i.lengthCm}|${i.price}';

class RestoredNote extends StatelessWidget {
  const RestoredNote({super.key});

  @override
  Widget build(BuildContext context) => const Padding(
        padding: EdgeInsets.only(bottom: 10),
        child: Text(
          'Obnovljen nedokončan vnos — preverite, preden potrdite.',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: AppColors.primary,
          ),
        ),
      );
}
