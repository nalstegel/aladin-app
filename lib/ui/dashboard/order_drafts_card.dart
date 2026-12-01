import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/format.dart';
import '../../core/theme.dart';
import '../../data/order_drafts.dart';
import '../../data/providers.dart';
import '../../models/enums.dart';
import '../orders/pickup_sheet.dart';
import '../widgets/common.dart';

/// Naročila, sprejeta brez povezave: najprej čakajo na številko, nato na
/// etiketo. Brez njih kartice ni.
class OrderDraftsCard extends ConsumerWidget {
  const OrderDraftsCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final drafts = ref.watch(orderDraftsProvider);
    if (drafts.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Sprejeto brez povezave',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
            ),
            for (final d in drafts) _row(context, ref, d),
          ],
        ),
      ),
    );
  }

  Widget _row(BuildContext context, WidgetRef ref, OrderDraft d) {
    final notifier = ref.read(orderDraftsProvider.notifier);
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${d.orderId ?? d.location.label} · ${d.customer.name}',
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  '${Fmt.pieces(d.itemCount)} · ${Fmt.dateTime(d.at)} · '
                  '${d.isDone ? 'natisnite etikete' : 'čaka na številko'}',
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.textMuted,
                  ),
                ),
              ],
            ),
          ),
          if (d.isDone)
            TextButton(
              onPressed: () {
                final order =
                    ref.read(repositoryProvider).order(d.orderId!);
                notifier.remove(d.id);
                if (order != null) continueAfterOrderCreated(context, order);
              },
              child: const Text('Etikete'),
            )
          else
            IconButton(
              tooltip: 'Prekliči naročilo',
              icon: const Icon(Icons.close, size: 20),
              onPressed: () => _confirmCancel(context, notifier, d),
            ),
        ],
      ),
    );
  }

  Future<void> _confirmCancel(
    BuildContext context,
    OrderDraftsNotifier notifier,
    OrderDraft d,
  ) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Prekličem naročilo?'),
        content: Text(
          '${d.customer.name} · ${Fmt.pieces(d.itemCount)}\n\n'
          'Naročilo je samo na tem telefonu in še nima številke.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Obdrži'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Prekliči naročilo'),
          ),
        ],
      ),
    );
    if (ok == true) notifier.remove(d.id);
  }
}
