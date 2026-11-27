import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme.dart';
import '../../data/providers.dart';
import '../../data/push.dart';
import '../widgets/common.dart';

class AppSettingsScreen extends ConsumerWidget {
  const AppSettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(currentUserProvider);
    final pushEnabled = ref.watch(pushEnabledProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('Nastavitve')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          const SectionHeader('Obvestila'),
          AppCard(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
            child: SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text(
                'Potisna obvestila',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
              ),
              subtitle: Text(
                (user?.isAdmin ?? false)
                    ? 'Pripravljena naročila, zamude in jutranji povzetek '
                        'dneva. Kot administrator dobiš tudi dnevni, tedenski '
                        'in mesečni povzetek prometa.'
                    : 'Pripravljena naročila, zamude in jutranji povzetek '
                        'dneva.',
                style: const TextStyle(fontSize: 12),
              ),
              value: pushEnabled.valueOrNull ?? false,
              onChanged: pushEnabled.isLoading
                  ? null
                  : (v) async {
                      final actual = await ref
                          .read(pushServiceProvider)
                          .setEnabled(v, isAdmin: user?.isAdmin ?? false);
                      ref.invalidate(pushEnabledProvider);
                      if (!context.mounted) return;
                      if (v && !actual) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text(
                              'Obvestila so zavrnjena v nastavitvah telefona.',
                            ),
                          ),
                        );
                      }
                    },
            ),
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(4, 8, 4, 0),
            child: Text(
              'Obvestila so vezana na ta telefon. Ista obvestila so vedno na '
              'voljo tudi pod zvončkom na zaslonu Danes.',
              style: TextStyle(fontSize: 12, color: AppColors.textMuted),
            ),
          ),
        ],
      ),
    );
  }
}
