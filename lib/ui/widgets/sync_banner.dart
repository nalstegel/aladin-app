import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme.dart';
import '../../data/providers.dart';

/// Trak nad spodnjo vrstico: pove, kdaj telefon dela "na slepo".
///
/// - **Zavrnjen zapis**: baza spremembe ni sprejela, torej je v njej ni. Trak
///   ostane, dokler ga zaposleni ne potrdi.
/// - **Brez povezave**: telefon ne prejema sprememb drugih in svoje pošlje
///   šele, ko se povezava vrne. Zastarel pogled je bil vzrok izgube podatkov
///   (plan.md §4.20), zato naj ga zaposleni vidi.
///
/// Brez težav ni nič: trak je takrat visok 0.
class SyncBanner extends ConsumerWidget {
  const SyncBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (failed, offline, waiting) = ref.watch(
      syncStatusProvider.select(
        (s) => (s.failed, s.offline, s.offline ? s.pending : 0),
      ),
    );
    if (failed == 0 && !offline) return const SizedBox.shrink();

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (failed > 0)
          _Bar(
            key: const ValueKey('sync-failed'),
            background: AppColors.text,
            foreground: Colors.white,
            icon: Icons.error_outline,
            title: 'Nekaterih sprememb ni bilo mogoče shraniti',
            message: 'Preverite, ali so vidne, in jih po potrebi vnesite znova.',
            actionLabel: 'V redu',
            onAction: () =>
                ref.read(repositoryProvider.notifier).dismissSaveErrors(),
          ),
        if (offline)
          _Bar(
            key: const ValueKey('sync-offline'),
            background: const Color(0xFFFEF3C7),
            foreground: const Color(0xFF92400E),
            icon: Icons.cloud_off_outlined,
            title: 'Brez povezave',
            message: 'Sprememb drugih telefonov ne vidite. Vaše se pošljejo, '
                'ko se povezava vrne.'
                '${waiting > 0 ? ' V čakalni vrsti: $waiting.' : ''}',
          ),
      ],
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
