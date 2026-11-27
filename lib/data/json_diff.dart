/// Globoka primerjava JSON vrednosti (zapisi in seznami po vsebini).
bool jsonEquals(Object? a, Object? b) {
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final k in a.keys) {
      if (!b.containsKey(k) || !jsonEquals(a[k], b[k])) return false;
    }
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!jsonEquals(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}

/// Polja najvišje ravni, ki se med [before] in [after] razlikujejo (nova
/// vrednost celotnega polja). Polja, ki jih v [after] ni več, so v
/// [removed].
({Map<String, dynamic> changed, List<String> removed}) diffJson(
  Map<String, dynamic> before,
  Map<String, dynamic> after,
) {
  final changed = <String, dynamic>{};
  for (final e in after.entries) {
    if (!before.containsKey(e.key) || !jsonEquals(before[e.key], e.value)) {
      changed[e.key] = e.value;
    }
  }
  final removed = [
    for (final k in before.keys)
      if (!after.containsKey(k)) k,
  ];
  return (changed: changed, removed: removed);
}

/// Uveljavi samo popravke uporabnika (`base` → `edited`) na NAJNOVEJŠEM zapisu
/// [current].
///
/// Zaslon za urejanje drži kopijo zapisa iz trenutka, ko se je odprl. Če bi
/// ob shranjevanju zapisali kar to kopijo, bi povozili vse, kar se je medtem
/// spremenilo (status, arhiv, Klicano, V kombi …) — na tem ali na drugem
/// telefonu. Zato se prenesejo samo polja, ki jih je uporabnik res spremenil.
Map<String, dynamic> mergeEdit(
  Map<String, dynamic> current,
  Map<String, dynamic> base,
  Map<String, dynamic> edited,
) {
  final d = diffJson(base, edited);
  final merged = {...current, ...d.changed};
  for (final k in d.removed) {
    merged.remove(k);
  }
  return merged;
}
