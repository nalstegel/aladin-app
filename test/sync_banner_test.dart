import 'package:aladin/data/providers.dart';
import 'package:aladin/data/repository.dart';
import 'package:aladin/data/store.dart';
import 'package:aladin/data/sync_status.dart';
import 'package:aladin/ui/widgets/sync_banner.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

Future<SyncStatusNotifier> _pump(
  WidgetTester tester,
  SyncStatus status,
) async {
  final notifier = SyncStatusNotifier()..update((_) => status);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        syncStatusProvider.overrideWith((ref) => notifier),
        repositoryProvider.overrideWith(
          (ref) => Repository(InMemoryStore(), syncStatus: notifier),
        ),
      ],
      child: const MaterialApp(
        home: Scaffold(bottomNavigationBar: SyncBanner()),
      ),
    ),
  );
  return notifier;
}

void main() {
  testWidgets('brez težav trak ni viden', (tester) async {
    await _pump(tester, const SyncStatus(pending: 2));

    expect(find.byKey(const ValueKey('sync-failed')), findsNothing);
    expect(find.byKey(const ValueKey('sync-offline')), findsNothing);
    expect(find.text('Brez povezave'), findsNothing);
  });

  testWidgets('brez povezave pokaže število čakajočih zapisov', (tester) async {
    await _pump(tester, const SyncStatus(pending: 3, offline: true));

    expect(find.text('Brez povezave'), findsOneWidget);
    expect(find.textContaining('V čakalni vrsti: 3'), findsOneWidget);
    expect(find.byKey(const ValueKey('sync-failed')), findsNothing);
  });

  testWidgets('zavrnjen zapis ostane, dokler ga ne potrdimo', (tester) async {
    final notifier = await _pump(tester, const SyncStatus(failed: 1));

    expect(
      find.text('Nekaterih sprememb ni bilo mogoče shraniti'),
      findsOneWidget,
    );

    await tester.tap(find.text('V redu'));
    await tester.pump();

    expect(notifier.state.failed, 0);
    expect(
      find.text('Nekaterih sprememb ni bilo mogoče shraniti'),
      findsNothing,
    );
  });
}
