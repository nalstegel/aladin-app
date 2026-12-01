import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/order_drafts.dart';
import '../../data/providers.dart';
import '../../data/repository.dart';
import '../../models/enums.dart';

/// Številko kosa dodeli strežnik, da je ne more dobiti dva telefona hkrati.
const orderNumberOfflineMessage =
    'Brez povezave s strežnikom ni mogoče dodeliti številke. Poskusite znova, '
    'ko je internet.';

const orderDraftSavedMessage =
    'Ni povezave: naročilo je shranjeno na telefonu. Številko in etiketo dobi '
    'samo, ko se povezava vrne (zaslon Danes).';

/// Številka za novo naročilo ali null, če je strežnik ne more dodeliti — takrat
/// naročilo počaka kot osnutek ([OrderDraft]).
Future<int?> tryReserveOrderSeq(WidgetRef ref, OrderLocation location) async {
  if (ref.read(syncStatusProvider).offline) return null;
  try {
    return await ref.read(repositoryProvider.notifier).reserveOrderSeq(location);
  } catch (_) {
    return null;
  }
}

/// Shrani naročilo na telefon in pove, kaj bo z njim. Vrne false, če ga ni
/// bilo mogoče shraniti (vnos mora ostati na zaslonu).
bool saveOrderDraft(BuildContext context, WidgetRef ref, OrderDraft draft) {
  final messenger = ScaffoldMessenger.of(context);
  try {
    ref.read(orderDraftsProvider.notifier).add(draft);
  } catch (_) {
    messenger.showSnackBar(const SnackBar(
      content: Text('Naročila ni bilo mogoče shraniti na telefon.'),
    ));
    return false;
  }
  messenger.showSnackBar(const SnackBar(
    content: Text(orderDraftSavedMessage),
    duration: Duration(seconds: 6),
  ));
  return true;
}

/// Rezervira številko za nov kos obstoječega naročila.
Future<int?> reserveItemIndexOrExplain(
  BuildContext context,
  Repository repo,
  String orderId,
) =>
    _explainFailure(context, () => repo.reserveItemIndex(orderId));

Future<int?> _explainFailure(
  BuildContext context,
  Future<int> Function() reserve,
) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    return await reserve();
  } catch (_) {
    messenger.showSnackBar(
      const SnackBar(
        content: Text(orderNumberOfflineMessage),
        duration: Duration(seconds: 6),
      ),
    );
    return null;
  }
}
