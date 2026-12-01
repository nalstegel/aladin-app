import '../core/order_id.dart';
import '../models/enums.dart';
import '../models/order.dart';
import '../models/rug_item.dart';
import 'app_state.dart';

/// Pet zavihkov strani Naročila, vsi na isti ravni (V8 §1):
///
/// * **Naročila**, **Pripravljeno** in **Dostave** prikazujejo cela naročila,
/// * **Čaka pranje** in **Sušenje** prikazujeta posamezne kose, grupirane po
///   naročilu — pri pranju in sušenju delamo s posameznim tepihom.
///
/// **Dostave** je zjutraj pregled vsega, kar ta dan peljemo: naročila za
/// dostavo, ki imajo dogovorjen dan vračila danes (ali prej, če še niso
/// predana), in ročno označena V kombi. Brez termina in brez kombija ostanejo v
/// Pripravljeno. Premik je samo posledica datuma (`WorkOrder.isDeliveryDay`),
/// nov status ne obstaja.
///
/// Zaključena naročila tu niso prikazana — najdeš jih v zgodovini stranke.
enum OrderPhase { intake, washing, drying, ready, deliveries }

extension OrderPhaseX on OrderPhase {
  String get label => switch (this) {
        OrderPhase.intake => 'Naročila',
        OrderPhase.washing => 'Čaka pranje',
        OrderPhase.drying => 'Sušenje',
        OrderPhase.ready => 'Pripravljeno',
        OrderPhase.deliveries => 'Dostave',
      };

  /// Ali zavihek prikazuje posamezne kose (in ne celih naročil).
  bool get showsItems =>
      this == OrderPhase.washing || this == OrderPhase.drying;

  /// Ali je kos v tem koraku. "Mere in cena" nima svojega zavihka in šteje
  /// pod Sušenje (glej `Repository.finishRugFromDrying`).
  bool containsItem(RugItem item) => switch (this) {
        OrderPhase.intake => item.status == RugStatus.awaitingPickup,
        OrderPhase.washing => item.status == RugStatus.awaitingWash,
        OrderPhase.drying => item.status == RugStatus.drying ||
            item.status == RugStatus.finishing,
        OrderPhase.ready => item.status == RugStatus.ready,
        OrderPhase.deliveries => false,
      };

  /// Ali se naročilo pokaže v tem zavihku. Naročila in Pripravljeno sta
  /// izključujoča (celo naročilo še ni v procesu / je v celoti pripravljeno),
  /// Čaka pranje in Sušenje pa pokažeta naročilo, če je vsaj en kos tam.
  ///
  /// Pripravljeno in Dostave sta odvisna od datuma, zato [now] (privzeto
  /// zdaj) odloča, ali je dogovorjeni dan vračila že prišel.
  bool containsOrder(WorkOrder order, List<RugItem> items, {DateTime? now}) {
    if (!order.isActive) return false;
    return switch (this) {
      OrderPhase.intake => order.status == OrderStatus.scheduledPickup,
      // Pripravljeno: v celoti pripravljeno in še ne na seznamu za dostavo.
      OrderPhase.ready =>
        order.status.isHandoverReady &&
            !order.isInDeliveries(now ?? DateTime.now()),
      OrderPhase.deliveries => order.isInDeliveries(now ?? DateTime.now()),
      _ => items.any(containsItem),
    };
  }
}

/// Vrstni red naročil v Dostavah (V10 §3): privzeto po ID-ju, kot povsod. Ko
/// uporabnik z vlečenjem spremeni vrstni red, se ta shrani v `vanOrder` in
/// ostane — ročno razvrščena naročila so pred njimi, naročila, ki so v Dostave
/// prišla pozneje (brez številke), pa za njimi, spet po ID-ju.
List<WorkOrder> sortedForVan(Iterable<WorkOrder> orders) =>
    _sortedManually(orders, (o) => o.vanOrder);

/// Vrstni red naročil v zavihku Naročila: enako kot v Dostavah, le da je ročno
/// mesto v `intakeOrder`.
List<WorkOrder> sortedForIntake(Iterable<WorkOrder> orders) =>
    _sortedManually(orders, (o) => o.intakeOrder);

List<WorkOrder> _sortedManually(
  Iterable<WorkOrder> orders,
  int? Function(WorkOrder) rank,
) {
  return orders.toList()
    ..sort((a, b) {
      final ar = rank(a);
      final br = rank(b);
      if (ar != null && br != null) {
        final c = ar.compareTo(br);
        return c != 0 ? c : compareOrderIds(a.id, b.id);
      }
      if (ar != null) return -1;
      if (br != null) return 1;
      return compareOrderIds(a.id, b.id);
    });
}

/// Zavihki, v katerih se naročilo trenutno nahaja — za prikaz rezultatov
/// iskanja ("v katerem tabu je").
List<OrderPhase> phasesOf(
  WorkOrder order,
  List<RugItem> items, {
  DateTime? now,
}) =>
    [
      for (final p in OrderPhase.values)
        if (p.containsOrder(order, items, now: now)) p,
    ];

/// Kosi enega naročila v zavihku Čaka pranje / Sušenje.
class PhaseGroup {
  const PhaseGroup({
    required this.order,
    required this.items,
    required this.readySiblings,
    required this.arrivedAt,
  });

  final WorkOrder order;

  /// Kosi tega naročila, ki so v tem koraku, po vrsti (KOS 1, 2, …).
  final List<RugItem> items;

  /// Samo v Sušenju: kosi istega naročila, ki so že obračunani, a naročilo
  /// še ni v celoti pripravljeno. Prikazani so sivo, da ne izginejo iz
  /// pregleda, dokler čakajo na ostale kose.
  final List<RugItem> readySiblings;

  /// Kdaj je naročilo prišlo v proces — prikazano na kartici.
  final DateTime arrivedAt;
}

/// Skupine kosov za zavihek Čaka pranje ali Sušenje, razvrščene po ID-ju
/// naročila (najmanjši zgoraj).
List<PhaseGroup> groupsFor(
  AppState state,
  OrderPhase phase, {
  OrderChannel? channel,
}) {
  assert(phase.showsItems);
  final groups = <PhaseGroup>[];
  for (final order in state.orders) {
    if (!order.isActive) continue;
    if (channel != null && order.channel != channel) continue;
    final all = state.itemsOf(order.id);
    final inPhase = all.where(phase.containsItem).toList()
      ..sort((a, b) => a.index.compareTo(b.index));
    if (inPhase.isEmpty) continue;

    final ready = phase == OrderPhase.drying && !order.status.isHandoverReady
        ? (all.where((i) => i.status == RugStatus.ready).toList()
          ..sort((a, b) => a.index.compareTo(b.index)))
        : const <RugItem>[];

    groups.add(PhaseGroup(
      order: order,
      items: inPhase,
      readySiblings: ready,
      arrivedAt: _arrivedAt(order, all),
    ));
  }
  groups.sort((a, b) => compareOrderIds(a.order.id, b.order.id));
  return groups;
}

/// Najzgodnejši prihod katerega koli kosa naročila; za stare zapise brez
/// zgodovine pa čas ustvarjanja naročila.
DateTime _arrivedAt(WorkOrder order, List<RugItem> items) {
  DateTime? earliest;
  for (final i in items) {
    final at = i.arrivedAt;
    if (at != null && (earliest == null || at.isBefore(earliest))) {
      earliest = at;
    }
  }
  return earliest ?? order.createdAt;
}

/// Iskanje čez stran Naročila (QA v4 §8): po ID-ju naročila ali kosa, imenu
/// stranke, telefonu ali naslovu. Šumnike lahko izpustiš ("klopcavar").
bool matchesSearch(WorkOrder order, List<RugItem> items, String query) {
  final q = foldForSearch(query.trim());
  if (q.isEmpty) return false;

  if (foldForSearch(order.id).contains(q)) return true;
  if (items.any((i) => foldForSearch(i.id).contains(q))) return true;
  if (foldForSearch(order.customerName).contains(q)) return true;
  if (foldForSearch(order.customerAddress).contains(q)) return true;

  // Telefon primerjamo samo po števkah, da "031 353" najde "031353517".
  final digits = q.replaceAll(RegExp(r'\D'), '');
  if (digits.length >= 3 &&
      order.customerPhone.replaceAll(RegExp(r'\D'), '').contains(digits)) {
    return true;
  }
  return false;
}

/// Male črke brez šumnikov.
String foldForSearch(String s) => s
    .toLowerCase()
    .replaceAll('č', 'c')
    .replaceAll('ć', 'c')
    .replaceAll('š', 's')
    .replaceAll('ž', 'z')
    .replaceAll('đ', 'd');

/// Števci ob zavihkih: pri Čaka pranje / Sušenje so to kosi, drugje naročila.
Map<OrderPhase, int> phaseCounts(
  AppState state, {
  OrderChannel? channel,
  DateTime? now,
}) {
  final counts = {for (final p in OrderPhase.values) p: 0};
  for (final order in state.orders) {
    if (!order.isActive) continue;
    if (channel != null && order.channel != channel) continue;
    final items = state.itemsOf(order.id);
    for (final p in OrderPhase.values) {
      if (p.showsItems) {
        counts[p] = counts[p]! + items.where(p.containsItem).length;
      } else if (p.containsOrder(order, items, now: now)) {
        counts[p] = counts[p]! + 1;
      }
    }
  }
  return counts;
}
