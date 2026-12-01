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

  testWidgets('sinhronizacija: pošiljam, uspelo, ni uspelo', (tester) async {
    final n = await _pump(tester, const SyncStatus(syncing: 3, pending: 3));
    expect(find.text('Sinhronizacija …'), findsOneWidget);
    expect(find.textContaining('s telefona: 3'), findsOneWidget);

    n.update((_) => const SyncStatus(sent: 3));
    await tester.pump();
    expect(find.text('Sinhronizacija uspela'), findsOneWidget);
    expect(find.text('Sinhronizacija …'), findsNothing);

    n.update((_) => const SyncStatus(conflicts: 2));
    await tester.pump();
    expect(find.text('Sinhronizacija ni uspela: 2'), findsOneWidget);
    expect(find.text('Preglej'), findsOneWidget);

    n.update((_) => const SyncStatus());
    await tester.pump();
    expect(find.textContaining('Sinhronizacija'), findsNothing);
  });

  testWidgets('stalna oznaka pove, ali je vse v bazi', (tester) async {
    final n = await _pump(tester, const SyncStatus());
    expect(find.text('Preverjam …'), findsOneWidget);

    n.update((_) => const SyncStatus(checked: true));
    await tester.pump();
    expect(find.text('Vse s tega telefona je v bazi'), findsOneWidget);

    for (final s in const [
      SyncStatus(checked: true, pending: 2),
      SyncStatus(checked: true, stored: 1),
      SyncStatus(checked: true, offline: true),
      SyncStatus(checked: true, failed: 1),
      SyncStatus(checked: true, conflicts: 1),
      SyncStatus(checked: true, stalled: 1),
    ]) {
      n.update((_) => s);
      await tester.pump();
      expect(find.text('Vse s tega telefona je v bazi'), findsNothing);
    }
  });

  testWidgets('poln telefon pokaže opozorilo', (tester) async {
    await _pump(tester, const SyncStatus(storageFailing: true));
    expect(find.text('Na telefon ni mogoče shraniti kopije'), findsOneWidget);
  });

  testWidgets('obstal zapis se pokaže, čeprav je telefon povezan',
      (tester) async {
    await _pump(tester, const SyncStatus(pending: 2, stalled: 1));

    expect(find.text('Spremembe še niso v bazi'), findsOneWidget);
    expect(find.textContaining('V čakalni vrsti: 2'), findsOneWidget);
    expect(find.text('Brez povezave'), findsNothing);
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
