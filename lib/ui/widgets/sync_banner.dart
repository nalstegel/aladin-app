import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme.dart';
import '../../data/providers.dart';
import '../more/backup_screen.dart';

/// Trak nad spodnjo vrstico: pove, kdaj telefon dela "na slepo".
///
/// - **Zavrnjen zapis**: baza spremembe ni sprejela, torej je v njej ni. Trak
///   ostane, dokler ga zaposleni ne potrdi.
/// - **Brez povezave**: telefon ne prejema sprememb drugih in svoje pošlje
///   šele, ko se povezava vrne. Zastarel pogled je bil vzrok izgube podatkov
///   (plan.md §4.20), zato naj ga zaposleni vidi.
///
/// - **Zapis obstane**: povezava je videti v redu, strežnik pa zapisa dolgo ne
///   potrdi. Delo je takrat samo na tem telefonu.
///
/// - **Sinhronizacija**: ko se povezava vrne, pove, da pošilja, nato da je
///   uspelo (samo izgine) ali da kaj ni šlo (ostane).
///
/// Brez težav ni nič: trak je takrat visok 0.
class SyncBanner extends ConsumerWidget {
  const SyncBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(syncStatusProvider);
    final drafts = ref.watch(
      orderDraftsProvider.select((l) => l.where((d) => !d.isDone).length),
    );
    final waiting = s.pending + s.stored + drafts;
    const amber = Color(0xFFFEF3C7);
    const brown = Color(0xFF92400E);
    void open() => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const BackupScreen()),
        );

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (s.storageFailing)
          const _Bar(
            key: ValueKey('sync-storage'),
            background: AppColors.text,
            foreground: Colors.white,
            icon: Icons.sd_card_alert_outlined,
            title: 'Na telefon ni mogoče shraniti kopije',
            message: 'Sprostite prostor na telefonu. Do takrat delajte samo z '
                'internetom in aplikacije ne zapirajte, dokler ni vse v bazi.',
          ),
        if (s.failed > 0)
          _Bar(
            key: const ValueKey('sync-failed'),
            background: AppColors.text,
            foreground: Colors.white,
            icon: Icons.error_outline,
            title: 'Nekaterih sprememb ni bilo mogoče shraniti',
            message: 'Kopija je na telefonu (Več → Varnostne kopije).',
            actionLabel: 'V redu',
            onAction: () =>
                ref.read(repositoryProvider.notifier).dismissSaveErrors(),
          ),
        if (s.conflicts > 0)
          _Bar(
            key: const ValueKey('sync-conflicts'),
            background: AppColors.text,
            foreground: Colors.white,
            icon: Icons.error_outline,
            title: 'Sinhronizacija ni uspela: ${s.conflicts}',
            message: 'V bazi so medtem drugačni podatki. Vaše spremembe so '
                'na telefonu — preglejte jih.',
            actionLabel: 'Preglej',
            onAction: open,
          ),
        if (s.offline)
          _Bar(
            key: const ValueKey('sync-offline'),
            background: amber,
            foreground: brown,
            icon: Icons.cloud_off_outlined,
            title: 'Brez povezave',
            message: 'Sprememb drugih telefonov ne vidite. Vaše se shranijo na '
                'telefon in pošljejo, ko se povezava vrne.'
                '${waiting > 0 ? ' V čakalni vrsti: $waiting.' : ''}',
          )
        else if (s.syncing > 0)
          _Bar(
            key: const ValueKey('sync-sending'),
            background: const Color(0xFFDBEAFE),
            foreground: const Color(0xFF1E40AF),
            icon: Icons.sync,
            title: 'Sinhronizacija …',
            message: 'Pošiljam spremembe s telefona: ${s.syncing}.',
          )
        else if (s.stalled > 0 || s.stored > 0)
          _Bar(
            key: const ValueKey('sync-stalled'),
            background: amber,
            foreground: brown,
            icon: Icons.cloud_upload_outlined,
            title: 'Spremembe še niso v bazi',
            message: 'So samo na tem telefonu. Preverite internet, aplikacije '
                'ne odstranjujte in se ne odjavljajte.'
                '${waiting > 0 ? ' V čakalni vrsti: $waiting.' : ''}',
          )
        else if (s.sent > 0)
          _Bar(
            key: const ValueKey('sync-sent'),
            background: const Color(0xFFDCFCE7),
            foreground: const Color(0xFF166534),
            icon: Icons.cloud_done_outlined,
            title: 'Sinhronizacija uspela',
            message: 'V bazo poslano s telefona: ${s.sent}.',
          )
        else if (s.failed == 0 && s.conflicts == 0)
          _Mark(
            waiting: waiting,
            checked: s.checked,
          ),
      ],
    );
  }
}

/// Stalna oznaka: ali je vse delo s tega telefona že v bazi.
class _Mark extends StatelessWidget {
  const _Mark({required this.waiting, required this.checked});

  final int waiting;
  final bool checked;

  @override
  Widget build(BuildContext context) {
    final (icon, text, color) = waiting > 0
        ? (Icons.cloud_upload_outlined, 'Shranjujem v bazo: $waiting',
            AppColors.textMuted)
        : checked
            ? (Icons.cloud_done_outlined, 'Vse s tega telefona je v bazi',
                AppColors.ready)
            : (Icons.sync, 'Preverjam …', AppColors.textMuted);
    return Container(
      key: const ValueKey('sync-mark'),
      width: double.infinity,
      color: Colors.white,
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 6),
          Text(text, style: TextStyle(fontSize: 11, color: color)),
        ],
      ),
    );
  }
}

class _Bar extends StatelessWidget {
  const _Bar({
    super.key,
    required this.background,
    required this.foreground,
    required this.icon,
    required this.title,
    required this.message,
    this.actionLabel,
    this.onAction,
  });

  final Color background;
  final Color foreground;
  final IconData icon;
  final String title;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: background,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
        child: Row(
          children: [
            Icon(icon, size: 20, color: foreground),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: foreground,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    message,
                    style: TextStyle(fontSize: 12, color: foreground),
                  ),
                ],
              ),
            ),
            if (actionLabel != null)
              TextButton(
                onPressed: onAction,
                style: TextButton.styleFrom(foregroundColor: foreground),
                child: Text(actionLabel!),
              ),
          ],
        ),
      ),
    );
  }
}
