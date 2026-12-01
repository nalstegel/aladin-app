import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/format.dart';
import '../../core/theme.dart';
import '../../data/json_diff.dart';
import '../../data/outbox.dart';
import '../../data/providers.dart';
import '../widgets/common.dart';

/// Stanje varnostnega kopiranja.
///
/// Namenoma **brez izvoza v datoteko**: izvoz bi vseboval imena, telefone in
/// naslove vseh strank in bi v trenutku, ko ga nekdo deli naprej, zapustil
/// varnostna pravila, ki te podatke sicer varujejo. Podatki so v Firestore,
/// ki jih podvaja na Googlovi strani.
class BackupScreen extends ConsumerWidget {
  const BackupScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(repositoryProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('Varnostne kopije')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          AppCard(
            accent: AppColors.ready,
            child: Row(
              children: [
                const Icon(Icons.cloud_done_outlined,
                    size: 22, color: AppColors.ready),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Podatki so v skupni bazi',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Zadnja sprememba ${Fmt.relative(_lastChange(ref))}',
                        style: const TextStyle(
                          fontSize: 13,
                          color: AppColors.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          ..._unsent(ref),
          const SectionHeader('Kaj je shranjeno'),
          AppCard(
            child: Column(
              children: [
                DetailRow('Naročila', '${state.orders.length}'),
                DetailRow('Kosi', '${state.items.length}'),
                DetailRow('Stranke', '${state.customers.length}'),
                DetailRow('Zaposleni', '${state.users.length}'),
              ],
            ),
          ),
          const SectionHeader('Kako deluje'),
          const AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _Point(
                  icon: Icons.sync,
                  text: 'Vsaka sprememba se takoj zapiše v skupno bazo in se '
                      'pokaže na vseh telefonih.',
                ),
                SizedBox(height: 12),
                _Point(
                  icon: Icons.signal_wifi_off,
                  text: 'Brez signala aplikacija dela naprej — spremembe se '
                      'shranijo v telefon in oddajo, ko se signal vrne.',
                ),
                SizedBox(height: 12),
                _Point(
                  icon: Icons.shield_outlined,
                  text: 'Kopije hrani Google v okviru storitve Firestore. '
                      'Ročno kopiranje ni potrebno.',
                ),
              ],
            ),
          ),
          const SectionHeader('Zakaj ni gumba za izvoz'),
          const AppCard(
            child: Text(
              'Izvožena datoteka bi vsebovala imena, telefonske številke in '
              'naslove vseh strank. Ko je enkrat na telefonu ali v e-pošti, je '
              'zunaj varnostnih pravil aplikacije in je ni več mogoče '
              'preklicati. Če izvoz kdaj potrebuješ (npr. za računovodstvo), '
              'ga je bolje pripraviti enkratno in ciljano, ne kot gumb, ki je '
              'vedno pri roki.',
              style: TextStyle(fontSize: 13, color: AppColors.textMuted),
            ),
          ),
        ],
      ),
    );
  }

  /// Kar je še samo na tem telefonu.
  List<Widget> _unsent(WidgetRef ref) {
    ref.watch(syncStatusProvider);
    final repo = ref.read(repositoryProvider.notifier);
    final list = repo.unsent;
    if (list.isEmpty) return const [];
    return [
      const SectionHeader('Samo na tem telefonu'),
      AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final e in list) ...[
              Text(
                '${Fmt.dateTime(e.at)} · ${e.userName}',
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              for (final w in e.writes) Text(describeUnsent(w)),
              Text(
                e.conflict
                    ? 'Ni poslano: v bazi so medtem drugačni podatki. Preverite '
                        'in po potrebi vnesite ročno.'
                    : 'Čaka na pošiljanje.',
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.textMuted,
                ),
              ),
              if (e.conflict)
                TextButton(
                  onPressed: () => repo.dismissUnsent(e.id),
                  child: const Text('Pregledano, odstrani'),
                ),
              const SizedBox(height: 10),
            ],
          ],
        ),
      ),
    ];
  }

  DateTime _lastChange(WidgetRef ref) {
    final state = ref.read(repositoryProvider);
    var latest = DateTime.fromMillisecondsSinceEpoch(0);
    for (final o in state.orders) {
      final d = o.completedAt ?? o.readyAt ?? o.createdAt;
      if (d.isAfter(latest)) latest = d;
    }
    for (final i in state.items) {
      final d = i.lastChangeAt;
      if (d != null && d.isAfter(latest)) latest = d;
    }
    return latest.millisecondsSinceEpoch == 0 ? DateTime.now() : latest;
  }
}

class _Point extends StatelessWidget {
  const _Point({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 18, color: AppColors.primary),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            text,
            style: const TextStyle(fontSize: 13, color: AppColors.textMuted),
          ),
        ),
      ],
    );
  }
}

/// Spremembo, ki ni šla v bazo, opiše tako, da jo je mogoče vnesti ročno.
String describeUnsent(OutboxWrite w) {
  final doc = w.after ?? w.before ?? const {};
  final name = doc['customerName'] ?? doc['name'] ?? '';
  final id = w.collection == 'customers' ? '' : w.id;
  final what = [id, '$name'].where((e) => e.isNotEmpty).join(' · ');
  if (w.before == null) return '$what — novo';
  if (w.after == null) return '$what — izbrisano';
  final changes = [
    for (final e in diffJson(w.before!, w.after!).changed.entries)
      if (e.value is! List && e.value is! Map) '${e.key}: ${e.value ?? '—'}',
  ];
  return '$what — ${changes.isEmpty ? 'spremenjeno' : changes.join(', ')}';
}
