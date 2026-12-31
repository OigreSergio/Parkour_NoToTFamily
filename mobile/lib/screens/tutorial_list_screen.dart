import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/video.dart';
import '../providers.dart';
import '../widgets/difficulty_gauge.dart';
import '../widgets/error_view.dart';
import 'tutorial_detail_screen.dart';

/// I movimenti di una categoria, dal più facile al più difficile.
///
/// In cima si sceglie il livello, con quanti video ha: così si vede subito che
/// oltre alle basi c'è dell'altro, e dove.
class TutorialListScreen extends ConsumerStatefulWidget {
  const TutorialListScreen({
    super.key,
    required this.title,
    this.trickCategory,
  });

  final String title;

  /// Backend `trick_category` filter; `null` shows every tutorial.
  final String? trickCategory;

  @override
  ConsumerState<TutorialListScreen> createState() => _TutorialListScreenState();
}

class _TutorialListScreenState extends ConsumerState<TutorialListScreen> {
  String _search = '';
  bool _searching = false;
  String? _level;

  bool _inCategory(TutorialVideo v) =>
      widget.trickCategory == null || v.trickCategory == widget.trickCategory;

  List<TutorialVideo> _filter(List<TutorialVideo> all) {
    final query = _search.trim().toLowerCase();
    final items =
        all
            .where(_inCategory)
            .where((v) => _level == null || v.level == _level)
            .where(
              (v) => query.isEmpty || v.title.toLowerCase().contains(query),
            )
            .toList();
    return items..sort(TutorialVideo.byDifficulty);
  }

  @override
  Widget build(BuildContext context) {
    final tutorialsAsync = ref.watch(tutorialsProvider);
    final landed = ref.watch(landedTricksProvider);

    return Scaffold(
      appBar: AppBar(
        title:
            _searching
                ? TextField(
                  autofocus: true,
                  decoration: const InputDecoration(
                    hintText: 'Cerca un movimento…',
                    border: InputBorder.none,
                  ),
                  onChanged: (value) => setState(() => _search = value),
                )
                : Text(widget.title),
        actions: [
          IconButton(
            icon: Icon(_searching ? Icons.close : Icons.search),
            onPressed:
                () => setState(() {
                  _searching = !_searching;
                  if (!_searching) _search = '';
                }),
          ),
        ],
      ),
      body: tutorialsAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error:
            (error, _) => ErrorView(
              message: 'Non riesco a caricare i video.\n$error',
              onRetry: () => ref.invalidate(tutorialsProvider),
            ),
        data: (all) {
          final tutorials = _filter(all);
          final list = RefreshIndicator(
            onRefresh: () => ref.refresh(tutorialsProvider.future),
            child: ListView.separated(
              physics: const AlwaysScrollableScrollPhysics(),
              itemCount: tutorials.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (context, i) {
                final video = tutorials[i];
                return _TutorialRow(
                  video: video.copyWith(landed: landed.contains(video.id)),
                );
              },
            ),
          );
          return Column(
            children: [
              _levelChips(all.where(_inCategory)),
              Expanded(
                child:
                    tutorials.isEmpty
                        ? const Center(
                          child: Text('Qui non c\'è ancora niente.'),
                        )
                        : list,
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _levelChips(Iterable<TutorialVideo> videos) {
    int count(String level) => videos.where((v) => v.level == level).length;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        spacing: 8,
        children: [
          ChoiceChip(
            label: Text('Tutti (${videos.length})'),
            selected: _level == null,
            onSelected: (_) => setState(() => _level = null),
          ),
          for (final level in TutorialVideo.levels)
            ChoiceChip(
              label: Text('${TutorialVideo.levelName(level)} (${count(level)})'),
              selected: _level == level,
              onSelected: (_) => setState(() => _level = level),
            ),
        ],
      ),
    );
  }
}

class _TutorialRow extends ConsumerWidget {
  const _TutorialRow({required this.video});

  final TutorialVideo video;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ListTile(
      leading: _Thumbnail(url: video.thumbnailUrl),
      title: Text(video.title),
      subtitle: Text(
        [
          video.livelloLeggibile,
          if (video.author != null) 'di ${video.author}',
        ].join(' · '),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          DifficultyGauge(difficulty: video.difficulty),
          IconButton(
            tooltip:
                video.landed
                    ? 'Fatto — tocca per togliere'
                    : 'Segna come fatto',
            icon: Icon(
              Icons.directions_run,
              color: video.landed ? Colors.red : Colors.grey.shade400,
            ),
            onPressed:
                () => ref.read(landedTricksProvider.notifier).toggle(video.id),
          ),
        ],
      ),
      onTap:
          () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => TutorialDetailScreen(video: video),
            ),
          ),
    );
  }
}

class _Thumbnail extends StatelessWidget {
  const _Thumbnail({required this.url});

  final String? url;

  @override
  Widget build(BuildContext context) {
    // Il segnaposto è quello che si vede **sempre**: le anteprime di YouTube
    // stanno su i.ytimg.com e non le carichiamo (nessuna richiesta a Google
    // prima che l'utente tocchi). Quindi deve stare nel tema, non essere un
    // grigio chiaro fisso che su fondo scuro sembra un errore di caricamento.
    final schema = Theme.of(context).colorScheme;
    final placeholder = SizedBox(
      width: 56,
      height: 42,
      child: ColoredBox(
        color: schema.surfaceContainerHighest,
        child: Icon(Icons.ondemand_video, color: schema.onSurfaceVariant),
      ),
    );
    if (url == null || url!.isEmpty) return placeholder;
    return ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: CachedNetworkImage(
        imageUrl: url!,
        width: 56,
        height: 42,
        fit: BoxFit.cover,
        placeholder: (_, __) => placeholder,
        errorWidget: (_, __, ___) => placeholder,
      ),
    );
  }
}
