import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'models/chat.dart';
import 'models/profile.dart';
import 'models/spot.dart';
import 'models/video.dart';
import 'repositories/account_repository.dart';
import 'repositories/chat_repository.dart';
import 'repositories/moderation_repository.dart';
import 'repositories/safety_repository.dart';
import 'repositories/spot_repository.dart';
import 'repositories/video_repository.dart';
import 'services/backend.dart';
import 'services/location_service.dart';
import 'services/spot_filter.dart';
import 'services/safety_notice.dart';

/// Il server, sullo stesso dominio da cui è stata aperta l'app.
final backendProvider = Provider<Backend>((ref) => Backend(Uri.base.origin));

// ---------------------------------------------------------------------------
// Account
// ---------------------------------------------------------------------------

final accountRepositoryProvider = Provider<AccountRepository>(
  (ref) => AccountRepository(ref.watch(backendProvider)),
);

/// Chi è collegato, ogni volta che cambia.
///
/// Tutto ciò che dipende dall'identità lo osserva, così un logout non lascia
/// in giro dati dell'utente precedente.
final authStateProvider = StreamProvider<PkUser?>(
  (ref) => ref.watch(accountRepositoryProvider).authChanges,
);

/// C'è un account collegato?
///
/// I widget guardano questo, non il repository: così lo stato si aggiorna da
/// solo, e nei test si sostituisce senza un server.
final isSignedInProvider = Provider<bool>((ref) {
  ref.watch(authStateProvider);
  return ref.watch(accountRepositoryProvider).isSignedIn;
});

/// L'id dell'utente corrente, o null.
final currentUserIdProvider = Provider<String?>((ref) {
  ref.watch(authStateProvider);
  return ref.watch(accountRepositoryProvider).currentUser?.id;
});

final currentProfileProvider = FutureProvider<Profile?>((ref) async {
  ref.watch(authStateProvider);
  return ref.watch(accountRepositoryProvider).currentProfile();
});

// ---------------------------------------------------------------------------
// Gate di sicurezza
// ---------------------------------------------------------------------------

final safetyRepositoryProvider = Provider<SafetyRepository>(
  (ref) => SafetyRepository(ref.watch(backendProvider)),
);

/// Il testo dell'avviso e il suo hash, caricati dagli asset.
final safetyNoticeProvider = FutureProvider<SafetyNotice>(
  (ref) => SafetyNotice.load(),
);

/// L'utente ha accettato la versione corrente dell'avviso?
final safetyAcceptedProvider = FutureProvider<bool>((ref) async {
  ref.watch(authStateProvider);
  return ref.watch(safetyRepositoryProvider).hasAccepted();
});

/// L'utente ha rifiutato in questa sessione.
///
/// Volutamente non persistito: chi rifiuta non lascia una traccia in più, e al
/// prossimo avvio l'avviso ricompare. Un rifiuto non è una preferenza da
/// ricordare, è l'assenza di un'accettazione.
final safetyDeclinedProvider = StateProvider<bool>((ref) => false);

// ---------------------------------------------------------------------------
// Spot
// ---------------------------------------------------------------------------

final spotRepositoryProvider = Provider<SpotRepository>(
  (ref) => SpotRepository(ref.watch(backendProvider)),
);

final spotWriteRepositoryProvider = Provider<SpotWriteRepository>(
  (ref) => SpotWriteRepository(ref.watch(backendProvider)),
);

final locationServiceProvider = Provider<LocationService>(
  (ref) => const LocationService(),
);

/// La posizione del dispositivo, **su richiesta esplicita**.
///
/// `autoDispose` di proposito: la posizione non resta in memoria dopo l'uso.
/// Chiederla di nuovo significa una nuova lettura, non un valore riesumato da
/// una cache — coerente con l'informativa, che dichiara conservazione «nessuna».
///
/// Nessun provider la osserva all'avvio: si legge solo quando l'utente tocca
/// «dove sono» o «percorso».
final locationRequestProvider = FutureProvider.autoDispose<LocationResult>(
  (ref) => ref.watch(locationServiceProvider).request(),
);

/// Filtri attivi sulla mappa e sulla lista.
final spotFilterProvider = NotifierProvider<SpotFilterNotifier, SpotFilter>(
  SpotFilterNotifier.new,
);

/// Gli spot da mostrare.
///
/// Torna una lista vuota finché l'avviso di sicurezza non è accettato. Non è
/// solo cortesia dell'interfaccia: la policy RESTRICTIVE sulla tabella `spots`
/// li nega comunque lato server, e questo evita una chiamata che tornerebbe
/// vuota per forza.
final spotsProvider = FutureProvider<List<Spot>>((ref) async {
  final accepted = await ref.watch(safetyAcceptedProvider.future);
  if (!accepted) return const [];

  return ref.watch(spotRepositoryProvider).fetchAll();
});

// ---------------------------------------------------------------------------
// Moderazione
// ---------------------------------------------------------------------------

final moderationRepositoryProvider = Provider<ModerationRepository>(
  (ref) => ModerationRepository(ref.watch(backendProvider)),
);

/// Le motivazioni di moderazione che mi riguardano.
///
/// L'art. 17 DSA non chiede solo di motivare una decisione: chiede che la
/// motivazione arrivi a chi la subisce. Sta nel profilo perché è lì che uno
/// guarda quando si chiede perché la sua proposta è sparita.
final myModerationNoticesProvider = FutureProvider<List<ModerationNotice>>((
  ref,
) async {
  ref.watch(authStateProvider);
  return ref.watch(moderationRepositoryProvider).myNotices();
});

// ---------------------------------------------------------------------------
// Chat
// ---------------------------------------------------------------------------

final chatRepositoryProvider = Provider<ChatRepository>(
  (ref) => ChatRepository(ref.watch(backendProvider)),
);

/// Le mie conversazioni, con l'ultimo messaggio di ciascuna.
final myChatsProvider = FutureProvider<List<Chat>>((ref) async {
  ref.watch(authStateProvider);
  return ref.watch(chatRepositoryProvider).myChats();
});

/// I messaggi di una conversazione, aggiornati finché la stanza è aperta.
///
/// `autoDispose`: chiusa la stanza, le riletture si fermano.
final chatMessagesProvider = StreamProvider.autoDispose
    .family<List<ChatMessage>, String>(
      (ref, chatId) => ref.watch(chatRepositoryProvider).watch(chatId),
    );

/// Chi ho bloccato.
final blockedIdsProvider = FutureProvider<Set<String>>((ref) async {
  ref.watch(authStateProvider);
  return ref.watch(chatRepositoryProvider).blockedIds();
});

/// Ricerca di persone per nome, per aprire una conversazione.
///
/// Sotto i tre caratteri non cerca, e il server restituisce solo chi ha un nome
/// che **inizia** così, al massimo dieci: serve a trovare qualcuno che si
/// conosce, non a sfogliare l'elenco degli iscritti.
final userSearchProvider = FutureProvider.autoDispose
    .family<List<Profile>, String>((ref, query) async {
      final q = query.trim();
      if (q.length < 3) return const [];

      final rows =
          await ref
                  .watch(backendProvider)
                  .getJson('/api/people?q=${Uri.encodeQueryComponent(q)}')
              as List<dynamic>;
      final blocked = await ref.watch(blockedIdsProvider.future);

      return rows
          .whereType<Map<String, dynamic>>()
          .map(
            (r) => Profile(
              id: r['user_id'] as String,
              username: r['name'] as String,
            ),
          )
          .where((p) => !blocked.contains(p.id))
          .toList(growable: false);
    });

// ---------------------------------------------------------------------------
// Video
// ---------------------------------------------------------------------------

final videoRepositoryProvider = Provider<VideoRepository>(
  (ref) => VideoRepository(ref.watch(backendProvider)),
);

/// Tutti i video. Il servizio è gratuito: nessun video è bloccato, nemmeno per
/// chi non ha accettato il gate — guardarne uno non comporta rischi da segnalare.
final tutorialsProvider = FutureProvider<List<TutorialVideo>>(
  (ref) => ref.watch(videoRepositoryProvider).fetchTutorials(),
);

/// Il percorso «Inizia da qui».
final starterPathProvider = FutureProvider<List<TutorialVideo>>(
  (ref) => ref.watch(videoRepositoryProvider).starterPath(),
);

/// Trick segnati come "riusciti". Stub lato client finché il backend non
/// persiste il progresso per utente.
class LandedTricksNotifier extends StateNotifier<Set<String>> {
  LandedTricksNotifier() : super(const {});

  void toggle(String videoId) {
    final next = Set<String>.of(state);
    if (!next.add(videoId)) next.remove(videoId);
    state = next;
  }
}

final landedTricksProvider =
    StateNotifierProvider<LandedTricksNotifier, Set<String>>(
      (ref) => LandedTricksNotifier(),
    );
