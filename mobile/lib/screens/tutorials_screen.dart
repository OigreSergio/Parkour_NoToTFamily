import 'package:flutter/material.dart';

import 'starter_path_screen.dart';
import 'suggestion_screen.dart';
import 'tutorial_list_screen.dart';
import '../widgets/video_opener.dart';

/// A tile of the Tutorials grid.
class _Category {
  const _Category(this.label, this.trickCategory, this.color, this.icon);

  final String label;

  /// Il valore `trick_category` nel database. `null` = nessun filtro.
  ///
  /// Resta in inglese perché è un dato, non un'etichetta: tradurlo qui
  /// romperebbe i filtri sulle righe già caricate.
  final String? trickCategory;

  final Color color;
  final IconData icon;
}

const _categories = <_Category>[
  _Category('Flip', 'flips', Color(0xFF34A853), Icons.flip_camera_android),
  _Category('Basi', 'basics', Color(0xFFA6408F), Icons.directions_walk),
  _Category('Vault', 'vaults', Color(0xFF2A6AA8), Icons.call_made),
  _Category('Sui muri', 'wall_tricks', Color(0xFFF5C231), Icons.stairs),
  _Category(
    'Alle sbarre',
    'bar_tricks',
    Color(0xFFF0913A),
    Icons.fitness_center,
  ),
  _Category('Altro', 'other', Color(0xFF7B2FBE), Icons.auto_awesome),
  _Category(
    'A terra',
    'ground_tricks',
    Color(0xFFE23B3B),
    Icons.sports_gymnastics,
  ),
  _Category('Tutti', null, Color(0xFF1FA88C), Icons.grid_view),
];

/// La sezione video.
///
/// In cima il percorso «Inizia da qui»: chi apre questa schermata senza aver
/// mai fatto parkour non sa da quale categoria cominciare, e una griglia di
/// otto riquadri non glielo dice. Sotto, le categorie per chi sa già cosa
/// cerca.
///
/// Tutto è aperto a chi ha un account: nessun video è bloccato.
class TutorialsScreen extends StatelessWidget {
  const TutorialsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
          child: SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              icon: const Icon(Icons.school_outlined),
              label: const Text('Inizia da qui: le basi, con un allenatore'),
              onPressed:
                  () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const StarterPathScreen(),
                    ),
                  ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.lightbulb_outline),
                  label: const Text('Un video a caso'),
                  onPressed:
                      () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const SuggestionScreen(),
                        ),
                      ),
                ),
              ),
            ],
          ),
        ),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 12),
          child: VideoSafetyNote(note: null),
        ),
        Expanded(
          child: GridView.count(
            padding: const EdgeInsets.all(12),
            crossAxisCount: 2,
            mainAxisSpacing: 12,
            crossAxisSpacing: 12,
            childAspectRatio: 1.6,
            children: [for (final c in _categories) _CategoryTile(category: c)],
          ),
        ),
      ],
    );
  }
}

class _CategoryTile extends StatelessWidget {
  const _CategoryTile({required this.category});

  final _Category category;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: category.color,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap:
            () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder:
                    (_) => TutorialListScreen(
                      title: category.label,
                      trickCategory: category.trickCategory,
                    ),
              ),
            ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(category.icon, size: 40, color: Colors.white),
            const SizedBox(height: 8),
            Text(
              category.label,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 18,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
