import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/video.dart';
import '../widgets/video_opener.dart';
import '../providers.dart';
import '../widgets/difficulty_gauge.dart';

/// La scheda di un movimento: video, difficoltà, livello, descrizione e
/// l'avvertenza di sicurezza, che qui c'è sempre.
class TutorialDetailScreen extends ConsumerWidget {
  const TutorialDetailScreen({super.key, required this.video});

  final TutorialVideo video;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final landed = ref.watch(landedTricksProvider).contains(video.id);

    return Scaffold(
      appBar: AppBar(title: Text(video.title)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          AspectRatio(aspectRatio: 16 / 9, child: VideoOpener(video: video)),
          const SizedBox(height: 16),
          Row(
            children: [
              DifficultyGauge(difficulty: video.difficulty, size: 40),
              if (video.difficulty != null) const SizedBox(width: 12),
              Chip(
                visualDensity: VisualDensity.compact,
                label: Text(video.livelloLeggibile),
              ),
              const Spacer(),
              IconButton(
                tooltip: landed ? 'Fatto — tocca per togliere' : 'Segna come fatto',
                icon: Icon(
                  Icons.directions_run,
                  size: 28,
                  color: landed ? Colors.red : Colors.grey.shade400,
                ),
                onPressed:
                    () => ref
                        .read(landedTricksProvider.notifier)
                        .toggle(video.id),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Text(
            video.description.isEmpty
                ? 'Nessuna descrizione.'
                : video.description,
            style: Theme.of(context).textTheme.bodyLarge,
          ),
          const SizedBox(height: 16),
          VideoSafetyNote(note: video.safetyNote),
        ],
      ),
    );
  }
}
