import 'package:flutter/material.dart';

import '../../data/repository.dart';
import '../../models/enums.dart';

/// Številko naročila (ali kosa) dodeli strežnik, da je ne more dobiti dva
/// telefona hkrati. Brez povezave zato novega naročila ni mogoče ustvariti.
const orderNumberOfflineMessage =
    'Brez povezave s strežnikom ni mogoče dodeliti številke. Poskusite znova, '
    'ko je internet.';

/// Rezervira številko za novo naročilo; ob napaki pokaže sporočilo in vrne null.
Future<int?> reserveOrderSeqOrExplain(
  BuildContext context,
  Repository repo,
  OrderLocation location,
) =>
    _explainFailure(context, () => repo.reserveOrderSeq(location));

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
