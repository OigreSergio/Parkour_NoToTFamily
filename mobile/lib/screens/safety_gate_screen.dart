import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers.dart';
import '../widgets/markdown_text.dart';
import 'legal_screen.dart';
import '../services/safety_notice.dart';

/// L'avviso di sicurezza, prima che la mappa mostri un solo spot.
///
/// Non è un banner cookie e non va costruito come tale: non è consenso al
/// trattamento di dati, è una presa d'atto contrattuale. Il flag in
/// `localStorage` che ne deriva è quindi storage tecnico.
///
/// Rifiutare non butta fuori nessuno: si resta nell'app senza spot (§ "modalità
/// informativa"), e si può cambiare idea in entrambe le direzioni.
class SafetyGateScreen extends ConsumerStatefulWidget {
  const SafetyGateScreen({super.key});

  @override
  ConsumerState<SafetyGateScreen> createState() => _SafetyGateScreenState();
}

class _SafetyGateScreenState extends ConsumerState<SafetyGateScreen> {
  bool _busy = false;
  Experience? _experience;
  bool _declared = false;
  bool _terms = false;

  bool get _complete => _experience != null && _declared && _terms;
  String? _error;

  Future<void> _accept(SafetyNotice notice) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(safetyRepositoryProvider).accept(notice, _experience!);
      ref.invalidate(safetyAcceptedProvider);
    } catch (err) {
      setState(
        () => _error = 'Non è stato possibile registrare la scelta: $err',
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _decline() {
    // Nessuna scrittura: chi non accetta non lascia una traccia in più.
    ref.read(safetyDeclinedProvider.notifier).state = true;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final notice = ref.watch(safetyNoticeProvider);

    return Scaffold(
      body: SafeArea(
        child: notice.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (err, _) => _LoadError(error: err),
          data:
              (notice) => Column(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(24, 32, 24, 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          MarkdownText(source: notice.text),
                          const SizedBox(height: 24),
                          _declarations(theme),
                        ],
                      ),
                    ),
                  ),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 24),
                      child: Text(
                        _error!,
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
                    child: Column(
                      children: [
                        SizedBox(
                          width: double.infinity,
                          child: FilledButton(
                            // Niente caselle già spuntate e niente scorciatoie:
                            // prima si scorre il testo, poi si dichiara.
                            onPressed:
                                _busy || !_complete
                                    ? null
                                    : () => _accept(notice),
                            child: Text(
                              _busy
                                  ? 'Un momento…'
                                  : _complete
                                  ? 'Confermo e apro la mappa'
                                  : 'Leggi fino in fondo e completa',
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        SizedBox(
                          width: double.infinity,
                          // Stesso peso visivo dell'altro: il rifiuto è una scelta
                          // vera, non un ripiego nascosto in fondo.
                          child: OutlinedButton(
                            onPressed: _busy ? null : _decline,
                            child: const Text('Continua senza spot'),
                          ),
                        ),
                        const SizedBox(height: 4),
                        // Prima di decidere qualsiasi cosa si deve poter
                        // leggere cosa facciamo con i dati.
                        const Center(child: LegalLinks(dense: true)),
                      ],
                    ),
                  ),
                ],
              ),
        ),
      ),
    );
  }

  Widget _declarations(ThemeData theme) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text('Qual è la tua esperienza?', style: theme.textTheme.titleMedium),
      const SizedBox(height: 12),
      SegmentedButton<Experience>(
        emptySelectionAllowed: true,
        showSelectedIcon: false,
        segments: [
          for (final e in Experience.values)
            ButtonSegment(value: e, label: Text(e.label)),
        ],
        selected: {if (_experience case final e?) e},
        onSelectionChanged:
            (selected) => setState(() {
              _experience = selected.firstOrNull;
              // Dichiarazione diversa, conferma nuova.
              _declared = false;
            }),
      ),
      if (_experience case final e?)
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          value: _declared,
          onChanged: (v) => setState(() => _declared = v ?? false),
          title: Text(e.declaration, style: theme.textTheme.bodyMedium),
        ),
      CheckboxListTile(
        contentPadding: EdgeInsets.zero,
        controlAffinity: ListTileControlAffinity.leading,
        value: _terms,
        onChanged: (v) => setState(() => _terms = v ?? false),
        title: Text(
          'Ho letto e accetto i Termini di servizio (versione $termsVersion), '
          'che trovi qui sotto.',
          style: theme.textTheme.bodyMedium,
        ),
      ),
    ],
  );
}

class _LoadError extends StatelessWidget {
  const _LoadError({required this.error});

  final Object error;

  @override
  Widget build(BuildContext context) {
    // Se l'avviso non si carica non si tira dritto: senza il testo non c'è
    // niente da accettare, e mostrare la mappa sarebbe la scelta sbagliata.
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.error_outline, size: 48),
            const SizedBox(height: 16),
            Text(
              'Non è stato possibile caricare le informazioni di sicurezza.\n'
              'Riprova più tardi: senza, la mappa resta senza spot.',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text('$error', style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
      ),
    );
  }
}

/// La versione breve, da mostrare nella scheda di ogni spot.
///
/// È lì che si decide davvero se andarci: un avviso visto una volta all'avvio
/// non accompagna quella decisione.
class SpotSafetyReminder extends StatelessWidget {
  const SpotSafetyReminder({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline, size: 18, color: theme.colorScheme.outline),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Informazione, non un invito ad allenarsi qui. Spot non ispezionato '
              'né dichiarato sicuro: rischio di infortuni anche gravi. Se hai '
              'poca esperienza o meno di 18 anni, solo con un allenatore '
              'qualificato presente. Controlla sul posto condizioni e divieti.',
              style: theme.textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }
}
