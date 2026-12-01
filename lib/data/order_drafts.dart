import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../core/order_id.dart';
import '../models/customer.dart';
import '../models/enums.dart';
import 'local_files.dart';
import 'repository.dart';

/// Naročilo, sprejeto brez povezave: shranjeno na telefonu, čaka na številko.
///
/// Številko dodeli strežnik, zato nastane pravo naročilo (in etiketa) šele, ko
/// se povezava vrne. Številke ostanejo po vrsti in se ne morejo podvojiti.
class OrderDraft {
  const OrderDraft({
    required this.id,
    required this.at,
    required this.customer,
    required this.location,
    required this.channel,
    required this.handover,
    required this.itemCount,
    this.pickupAt,
    this.pickupWindowEnd,
    this.deliveryAt,
    this.deliveryWindowEnd,
    this.dueAt,
    this.deliveryFee = 0,
    this.notes = '',
    this.address,
    this.seq,
    this.orderId,
  });

  final String id;
  final DateTime at;
  final Customer customer;
  final OrderLocation location;
  final OrderChannel channel;
  final HandoverMode handover;
  final int itemCount;
  final DateTime? pickupAt;
  final DateTime? pickupWindowEnd;
  final DateTime? deliveryAt;
  final DateTime? deliveryWindowEnd;
  final DateTime? dueAt;
  final double deliveryFee;
  final String notes;

  /// Naslov za to naročilo; null = naslov iz profila stranke.
  final String? address;

  /// Številka, ki jo je strežnik že dodelil (zapisana PRED ustvarjanjem, da
  /// zaprtje aplikacije vmes ne ustvari dveh naročil).
  final int? seq;

  /// Nastalo naročilo; osnutek ostane viden, dokler ni etikete.
  final String? orderId;

  bool get isDone => orderId != null;

  OrderDraft copyWith({int? seq, String? orderId, bool clearSeq = false}) =>
      OrderDraft(
        id: id,
        at: at,
        customer: customer,
        location: location,
        channel: channel,
        handover: handover,
        itemCount: itemCount,
        pickupAt: pickupAt,
        pickupWindowEnd: pickupWindowEnd,
        deliveryAt: deliveryAt,
        deliveryWindowEnd: deliveryWindowEnd,
        dueAt: dueAt,
        deliveryFee: deliveryFee,
        notes: notes,
        address: address,
        seq: clearSeq ? null : (seq ?? this.seq),
        orderId: orderId ?? this.orderId,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'at': at.toIso8601String(),
        'customer': customer.toJson(),
        'location': location.name,
        'channel': channel.name,
        'handover': handover.name,
        'itemCount': itemCount,
        'pickupAt': pickupAt?.toIso8601String(),
        'pickupWindowEnd': pickupWindowEnd?.toIso8601String(),
        'deliveryAt': deliveryAt?.toIso8601String(),
        'deliveryWindowEnd': deliveryWindowEnd?.toIso8601String(),
        'dueAt': dueAt?.toIso8601String(),
        'deliveryFee': deliveryFee,
        'notes': notes,
        'address': address,
        'seq': seq,
        'orderId': orderId,
      };

  factory OrderDraft.fromJson(Map<String, dynamic> j) {
    DateTime? d(String k) =>
        j[k] == null ? null : DateTime.parse(j[k] as String);
    return OrderDraft(
      id: j['id'] as String,
      at: DateTime.parse(j['at'] as String),
      customer: Customer.fromJson(j['customer'] as Map<String, dynamic>),
      location: OrderLocation.values.byName(j['location'] as String),
      channel: OrderChannel.values.byName(j['channel'] as String),
      handover: HandoverMode.values.byName(j['handover'] as String),
      itemCount: j['itemCount'] as int,
      pickupAt: d('pickupAt'),
      pickupWindowEnd: d('pickupWindowEnd'),
      deliveryAt: d('deliveryAt'),
      deliveryWindowEnd: d('deliveryWindowEnd'),
      dueAt: d('dueAt'),
      deliveryFee: (j['deliveryFee'] as num?)?.toDouble() ?? 0,
      notes: j['notes'] as String? ?? '',
      address: j['address'] as String?,
      seq: j['seq'] as int?,
      orderId: j['orderId'] as String?,
    );
  }
}

class OrderDraftsNotifier extends StateNotifier<List<OrderDraft>> {
  OrderDraftsNotifier(
    this._files,
    this._repo, {
    this.retryDelay = const Duration(seconds: 30),
  }) : super(const []) {
    final list = <OrderDraft>[];
    var files = const <String, Map<String, dynamic>>{};
    try {
      files = _files.readAll(_folder);
    } catch (e) {
      debugPrint('Osnutkov ni mogoče prebrati: $e');
    }
    for (final j in files.values) {
      try {
        list.add(OrderDraft.fromJson(j));
      } catch (e) {
        debugPrint('Neveljaven osnutek naročila: $e');
      }
    }
    list.sort((a, b) => a.at.compareTo(b.at));
    state = list;
  }

  static const _folder = 'drafts';
  final LocalFiles _files;
  final Repository Function() _repo;
  final Duration retryDelay;
  Timer? _retry;
  bool _running = false;

  /// Shrani na disk; napako vrže, da zaslon ne pove "shranjeno", če ni.
  void add(OrderDraft draft) {
    _files.write(_folder, draft.id, draft.toJson());
    state = [...state, draft];
    _schedule();
  }

  static String newId() => const Uuid().v4();

  void remove(String id) {
    _files.delete(_folder, id);
    state = [for (final d in state) if (d.id != id) d];
  }

  void _put(OrderDraft draft) {
    _files.write(_folder, draft.id, draft.toJson());
    state = [for (final d in state) d.id == draft.id ? draft : d];
  }

  void _schedule() {
    _retry?.cancel();
    if (state.any((d) => !d.isDone)) _retry = Timer(retryDelay, process);
  }

  /// Iz osnutkov naredi naročila, po vrsti sprejema. Brez povezave ne naredi
  /// ničesar in poskusi pozneje.
  Future<void> process() async {
    if (_running || !mounted) return;
    _running = true;
    var created = 0;
    try {
      for (final waiting in [...state.where((d) => !d.isDone)]) {
        final repo = _repo();
        if (!repo.isLoaded || repo.state.currentUserId == null) break;
        var d = waiting;
        if (d.seq == null) {
          final seq = await repo.reserveOrderSeq(d.location);
          // Med čakanjem ga je zaposleni lahko preklical.
          if (!mounted || !state.any((x) => x.id == d.id)) break;
          d = d.copyWith(seq: seq);
          _put(d);
        }
        final orderId = buildOrderId(d.location, d.seq!);
        final existing = _repo().state.order(orderId);
        if (existing != null && existing.customerId != d.customer.id) {
          _put(d.copyWith(clearSeq: true)); // zasedena: vzame naslednjo
          continue;
        }
        if (existing == null) {
          _repo().createOrder(
            customer: _repo().state.customer(d.customer.id) ?? d.customer,
            location: d.location,
            channel: d.channel,
            handover: d.handover,
            itemCount: d.itemCount,
            pickupAt: d.pickupAt,
            pickupWindowEnd: d.pickupWindowEnd,
            deliveryAt: d.deliveryAt,
            deliveryWindowEnd: d.deliveryWindowEnd,
            dueAt: d.dueAt,
            deliveryFee: d.deliveryFee,
            notes: d.notes,
            address: d.address,
            reservedSeq: d.seq,
          );
        }
        _put(d.copyWith(orderId: orderId));
        created++;
      }
    } catch (e) {
      debugPrint('Osnutki naročil čakajo na povezavo: $e');
    } finally {
      _running = false;
    }
    if (!mounted) return;
    if (created > 0) _repo().reportSent(created);
    _schedule();
  }

  @override
  void dispose() {
    _retry?.cancel();
    super.dispose();
  }
}
