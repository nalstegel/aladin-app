import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Majhni JSON zapisi na napravi, ki preživijo zaprtje aplikacije.
///
/// Branje in pisanje je NAMENOMA sinhrono: kopija mora biti na disku, preden
/// gre sprememba v Firestore, hkrati pa je ne sme zadržati noben `await`
/// (glej `FirestoreStore.save`).
abstract class LocalFiles {
  Map<String, Map<String, dynamic>> readAll(String folder);

  /// [durable]: počaka, da je zapis zares na disku (preživi tudi izpad
  /// baterije). Za vnos med tipkanjem bi bilo to prepočasno; zaprtje aplikacije
  /// preživi tudi brez tega.
  void write(
    String folder,
    String id,
    Map<String, dynamic> json, {
    bool durable = true,
  });
  void delete(String folder, String id);
}

/// V pomnilniku — testi in privzeto, dokler `main` ne poda mape.
class MemoryFiles implements LocalFiles {
  final _data = <String, Map<String, String>>{};

  @override
  Map<String, Map<String, dynamic>> readAll(String folder) => {
        for (final e in (_data[folder] ?? const <String, String>{}).entries)
          e.key: jsonDecode(e.value) as Map<String, dynamic>,
      };

  @override
  void write(
    String folder,
    String id,
    Map<String, dynamic> json, {
    bool durable = true,
  }) =>
      (_data[folder] ??= {})[id] = jsonEncode(json);

  @override
  void delete(String folder, String id) => _data[folder]?.remove(id);
}

/// Ko mape na napravi ni mogoče odpreti: aplikacija dela, a to tudi pove.
class UnavailableFiles implements LocalFiles {
  @override
  Map<String, Map<String, dynamic>> readAll(String folder) => const {};

  @override
  void write(
    String folder,
    String id,
    Map<String, dynamic> json, {
    bool durable = true,
  }) =>
      throw const FileSystemException('Shramba na telefonu ni na voljo');

  @override
  void delete(String folder, String id) {}
}

/// Ena datoteka na zapis v mapi aplikacije.
class DiskFiles implements LocalFiles {
  DiskFiles(this.root);
  final Directory root;

  Directory _dir(String folder) =>
      Directory('${root.path}/$folder')..createSync(recursive: true);

  @override
  Map<String, Map<String, dynamic>> readAll(String folder) {
    final out = <String, Map<String, dynamic>>{};
    for (final f in _dir(folder).listSync().whereType<File>()) {
      if (!f.path.endsWith('.json')) continue;
      final name = f.uri.pathSegments.last;
      try {
        out[name.substring(0, name.length - 5)] =
            jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      } catch (e) {
        // Poškodovane datoteke ne brišemo: lahko je edina sled dela.
        debugPrint('Neberljiv lokalni zapis $name: $e');
      }
    }
    return out;
  }

  @override
  void write(
    String folder,
    String id,
    Map<String, dynamic> json, {
    bool durable = true,
  }) {
    final path = '${_dir(folder).path}/$id.json';
    // Najprej v začasno datoteko: izpad med pisanjem ne pusti pol zapisa.
    File('$path.tmp').writeAsStringSync(jsonEncode(json), flush: durable);
    File('$path.tmp').renameSync(path);
  }

  @override
  void delete(String folder, String id) {
    final f = File('${_dir(folder).path}/$id.json');
    if (f.existsSync()) f.deleteSync();
  }
}
