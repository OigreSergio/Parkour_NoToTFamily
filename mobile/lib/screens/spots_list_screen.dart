import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers.dart';
import '../widgets/error_view.dart';
import 'spot_detail_screen.dart';

/// Scrollable list of verified spots. Tapping a row opens its detail screen.
class SpotsListScreen extends ConsumerWidget {
  const SpotsListScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final spotsAsync = ref.watch(spotsProvider);

    return spotsAsync.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error:
          (error, _) => ErrorView(
            message: 'Non riesco a caricare gli spot.\n$error',
            onRetry: () => ref.invalidate(spotsProvider),
          ),
      data: (spots) {
        if (spots.isEmpty) {
          return const Center(child: Text('Ancora nessuno spot.'));
        }
        return RefreshIndicator(
          onRefresh: () => ref.refresh(spotsProvider.future),
          child: ListView.separated(
            physics: const AlwaysScrollableScrollPhysics(),
            itemCount: spots.length,
            separatorBuilder: (_, __) => const Divider(height: 1),
            itemBuilder: (context, i) {
              final spot = spots[i];
              return ListTile(
                leading: _SpotThumbnail(url: spot.previewUrl),
                title: Text(spot.name),
                subtitle: Text(
                  [
                    [spot.where, spot.completeness.label].nonNulls.join(' · '),
                    if (spot.description.isNotEmpty) spot.description,
                  ].join('\n'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: _SkillBadge(label: spot.skillLabel),
                onTap:
                    () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => SpotDetailScreen(spot: spot),
                      ),
                    ),
              );
            },
          ),
        );
      },
    );
  }
}

class _SpotThumbnail extends StatelessWidget {
  const _SpotThumbnail({required this.url});

  final String? url;

  @override
  Widget build(BuildContext context) {
    if (url == null) {
      return const SizedBox(
        width: 56,
        height: 56,
        child: Icon(Icons.place_outlined),
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Image.network(
        url!,
        width: 56,
        height: 56,
        fit: BoxFit.cover,
        errorBuilder:
            (_, __, ___) => const SizedBox(
              width: 56,
              height: 56,
              child: Icon(Icons.place_outlined),
            ),
      ),
    );
  }
}

class _SkillBadge extends StatelessWidget {
  const _SkillBadge({required this.label});

  /// null quando lo spot non è ancora stato valutato da nessuno.
  final String? label;

  @override
  Widget build(BuildContext context) {
    if (label == null) {
      return Icon(
        Icons.help_outline,
        size: 18,
        color: Theme.of(context).colorScheme.outline,
        semanticLabel: 'Livello non ancora valutato',
      );
    }
    return Chip(
      visualDensity: VisualDensity.compact,
      label: Text(label!),
      avatar: const Icon(Icons.trending_up, size: 16),
    );
  }
}
