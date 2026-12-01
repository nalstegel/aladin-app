import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/order_id.dart';
import '../models/app_user.dart';
import '../models/enums.dart';
import '../models/order.dart';
import '../models/rug_item.dart';
import 'app_state.dart';
import 'local_files.dart';
import 'order_drafts.dart';
import 'outbox.dart';
import 'repository.dart';
import 'store.dart';
import 'sync_status.dart';

/// Mapa na napravi; `main` jo nadomesti z [DiskFiles].
final localFilesProvider = Provider<LocalFiles>((ref) => MemoryFiles());

final storeProvider = Provider<DataStore>(
  (ref) => FirestoreStore(outbox: Outbox(ref.watch(localFilesProvider))),
);

final syncStatusProvider =
    StateNotifierProvider<SyncStatusNotifier, SyncStatus>(
  (ref) => SyncStatusNotifier(),
);

final repositoryProvider =
    StateNotifierProvider<Repository, AppState>((ref) {
  return Repository(
    ref.watch(storeProvider),
    syncStatus: ref.read(syncStatusProvider.notifier),
  );
});

/// Naročila, sprejeta brez povezave, ki čakajo na številko.
final orderDraftsProvider =
    StateNotifierProvider<OrderDraftsNotifier, List<OrderDraft>>((ref) {
  final drafts = OrderDraftsNotifier(
    ref.watch(localFilesProvider),
    () => ref.read(repositoryProvider.notifier),
  );
  // Povezava se je vrnila ali se je zaposleni prijavil.
  ref.listen(syncStatusProvider.select((s) => s.offline), (_, offline) {
    if (!offline) drafts.process();
  });
  ref.listen(
    repositoryProvider.select((s) => s.currentUserId),
    (_, uid) {
      if (uid != null) drafts.process();
    },
    fireImmediately: true,
  );
  return drafts;
});

/// Naloži shranjene podatke, preden pokažemo aplikacijo.
final bootstrapProvider = FutureProvider<void>((ref) async {
  await ref.read(repositoryProvider.notifier).init();
});

final currentUserProvider = Provider<AppUser?>(
  (ref) => ref.watch(repositoryProvider).currentUser,
);

/// Ura, ki se osveži vsako minuto — obvestila so odvisna od časa (24 h, konec
/// delovnika), zato se sama od sebe ne smejo ustaviti, ko se podatki ne
/// spremenijo.
///
/// Testi widgetov, ki izrišejo zaslon z [todayProvider] ali zvoncem, jo
/// morajo nadomestiti z `Stream.value(...)`: periodični časovnik sicer ostane
/// viseti ("A Timer is still pending").
final minuteClockProvider = StreamProvider<DateTime>((ref) async* {
  yield DateTime.now();
  yield* Stream.periodic(const Duration(minutes: 1), (_) => DateTime.now());
});

/// Današnji datum (polnoč). Spremeni se samo ob polnoči, zato ga seznami, ki so
/// odvisni od dneva (Pripravljeno ↔ Dostave), opazujejo: naročilo z
/// dogovorjenim vračilom se samo prestavi, tudi če aplikacija stoji odprta čez
/// noč.
final todayProvider = Provider<DateTime>((ref) {
  final now = ref.watch(minuteClockProvider).valueOrNull ?? DateTime.now();
  return DateTime(now.year, now.month, now.day);
});

/// Odprta naročila enega kanala, po ID-ju.
final ordersByChannelProvider =
    Provider.family<List<WorkOrder>, OrderChannel>((ref, channel) {
  final state = ref.watch(repositoryProvider);
  final list = state.orders
      .where((o) => o.channel == channel && o.isActive)
      .toList();
  list.sort((a, b) => compareOrderIds(a.id, b.id));
  return list;
});

final completedOrdersProvider =
    Provider.family<List<WorkOrder>, OrderChannel>((ref, channel) {
  final state = ref.watch(repositoryProvider);
  final list = state.orders
      .where((o) =>
          o.channel == channel && !o.status.isOpen && !o.isArchived)
      .toList();
  list.sort((a, b) =>
      (b.completedAt ?? b.createdAt).compareTo(a.completedAt ?? a.createdAt));
  return list;
});

/// Kaj je danes za pobrati (dostava) — nadomešča list na mizi.
final todayPickupsProvider = Provider<List<WorkOrder>>((ref) {
  final state = ref.watch(repositoryProvider);
  final list = state.orders
      .where((o) =>
          o.isActive &&
          o.status == OrderStatus.scheduledPickup &&
          o.pickupAt != null &&
          !_isAfterToday(o.pickupAt!))
      .toList();
  list.sort((a, b) => compareOrderIds(a.id, b.id));
  return list;
});

/// Kaj je danes za vrniti: natanko naročila v zavihku Dostave — dogovorjen
/// termin vračila danes (ali prej) ali V kombi.
final todayDeliveriesProvider = Provider<List<WorkOrder>>((ref) {
  final state = ref.watch(repositoryProvider);
  final today = ref.watch(todayProvider);
  final list = state.orders
      .where((o) => o.isActive && o.isInDeliveries(today))
      .toList();
  list.sort((a, b) => compareOrderIds(a.id, b.id));
  return list;
});

/// Števci po statusih za nadzorno ploščo.
final productionCountsProvider = Provider<Map<RugStatus, int>>((ref) {
  final state = ref.watch(repositoryProvider);
  final counts = <RugStatus, int>{for (final s in RugStatus.values) s: 0};
  for (final i in state.items) {
    final order = state.order(i.orderId);
    if (order == null || !order.isActive) continue;
    counts[i.status] = (counts[i.status] ?? 0) + 1;
  }
  return counts;
});

/// Resnični problemi za blok "Potrebna akcija" na Danes (V8 §1). Normalno
/// čakanje stranke ali nepotekel rok vračila tu NI problem.
class ActionNeeded {
  const ActionNeeded({
    required this.pickupLate,
    required this.notCalled,
    required this.stuckItems,
  });

  /// Naš prevzem pri stranki je zamujen.
  final List<WorkOrder> pickupLate;

  /// Pripravljeno za osebni prevzem, stranka še ni bila poklicana.
  final List<WorkOrder> notCalled;

  /// Kosi, obtičali v "Mere in cena" — Hitri obračun jih v normalnem poteku
  /// preskoči, zato tam ne bi smelo biti nič.
  final List<RugItem> stuckItems;

  int get total => pickupLate.length + notCalled.length + stuckItems.length;
}

final actionNeededProvider = Provider<ActionNeeded>((ref) {
  final state = ref.watch(repositoryProvider);
  final now = DateTime.now();
  final late = state.orders.where((o) => o.isPickupOverdue(now)).toList()
    ..sort((a, b) => compareOrderIds(a.id, b.id));
  final notCalled = state.orders
      .where((o) =>
          o.isActive &&
          o.status == OrderStatus.awaitingCollection &&
          o.calledAt == null)
      .toList()
    ..sort((a, b) => compareOrderIds(a.id, b.id));
  final stuck = state.items.where((i) {
    if (i.status != RugStatus.finishing) return false;
    final order = state.order(i.orderId);
    return order != null && order.isActive;
  }).toList();
  return ActionNeeded(pickupLate: late, notCalled: notCalled, stuckItems: stuck);
});

final itemProvider = Provider.family<RugItem?, String>(
  (ref, id) => ref.watch(repositoryProvider).item(id),
);

final orderProvider = Provider.family<WorkOrder?, String>(
  (ref, id) => ref.watch(repositoryProvider).order(id),
);

final orderItemsProvider = Provider.family<List<RugItem>, String>(
  (ref, id) => ref.watch(repositoryProvider).itemsOf(id),
);

bool _isAfterToday(DateTime d) {
  final now = DateTime.now();
  final endOfToday = DateTime(now.year, now.month, now.day, 23, 59, 59);
  return d.isAfter(endOfToday);
}
