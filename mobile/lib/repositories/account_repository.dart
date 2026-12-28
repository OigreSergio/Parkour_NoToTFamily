
import '../models/profile.dart';
import '../services/backend.dart';

/// Profilo e diritti dell'interessato.
///
/// Registrazione, accesso e password sono pagine del server (`gateway/`): qui
/// si legge soltanto chi è collegato. Quello che un utente può fare lo decidono
/// le policy RLS del database, non questo codice.
class AccountRepository {
  const AccountRepository(this._db);

  final Backend _db;

  PkUser? get currentUser => _db.user;

  bool get isSignedIn => currentUser != null;

  Stream<PkUser?> get authChanges => _db.changes;

  Future<void> signOut() => _db.signOut();

  Future<Profile?> currentProfile() async {
    final id = currentUser?.id;
    if (id == null) return null;

    final row =
        await _db
            .from('profiles')
            .select(
              'id, username, avatar_url, role, banned, age_confirmed_at, '
              'supervised, supervisor_confirmed_at, chat_enabled, '
              'deletion_requested_at, created_at',
            )
            .eq('id', id)
            .maybeSingle();

    return row == null ? null : Profile.fromJson(row);
  }

  Future<void> updateUsername(String username) async {
    final id = currentUser?.id;
    if (id == null) throw const AccountException('Nessun account connesso.');
    await _db.from('profiles').update({'username': username}).eq('id', id);
  }

  /// Attiva o disattiva la chat sul proprio account.
  ///
  /// È l'interruttore che un genitore usa su un account supervisionato. Il
  /// vincolo vero è nelle policy RLS (`can_use_chat()`): questo aggiorna il
  /// flag, non concede niente da solo.
  Future<void> setChatEnabled(bool enabled) async {
    final id = currentUser?.id;
    if (id == null) throw const AccountException('Nessun account connesso.');
    await _db.from('profiles').update({'chat_enabled': enabled}).eq('id', id);
  }

  /// Tutti i dati dell'utente, per l'esercizio degli artt. 15 e 20 GDPR.
  ///
  /// Le RLS fanno già il filtro: quello che torna è per definizione ciò a cui
  /// l'utente ha diritto di accedere. Le tabelle che non esistono ancora
  /// vengono saltate invece di far fallire l'export — un diritto che si
  /// esercita solo a schema completo non è un diritto.
  Future<Map<String, dynamic>> exportMyData() async {
    final id = currentUser?.id;
    if (id == null) throw const AccountException('Nessun account connesso.');

    final export = <String, dynamic>{
      'esportato_il': DateTime.now().toIso8601String(),
      'account': {'id': id, 'email': currentUser?.email},
    };

    Future<void> add(String table, String column) async {
      try {
        export[table] = await _db.from(table).select().eq(column, id);
      } catch (_) {
        // Tabella assente o non leggibile: si annota e si va avanti.
        export[table] = {'non_disponibile': true};
      }
    }

    await add('profiles', 'id');
    await add('spots', 'author_id');
    await add('comments', 'author_id');
    await add('messages', 'sender_id');
    await add('ratings', 'user_id');
    await add('safety_acknowledgements', 'user_id');

    return export;
  }

  /// Richiede la cancellazione dell'account (art. 17 GDPR).
  ///
  /// Segna l'inizio dei 30 giorni di grazia. La cancellazione vera la esegue un
  /// processo server-side: deve rimuovere il profilo e i contenuti personali e
  /// **pseudonimizzare** i messaggi già inviati — non rimuoverli dalle
  /// conversazioni altrui, dove gli altri partecipanti hanno un interesse
  /// legittimo alla propria conversazione.
  ///
  /// Il client non può cancellare un utente da `auth.users`: serve la secret
  /// key, che qui non c'è e non deve esserci.
  Future<void> requestDeletion() async {
    final id = currentUser?.id;
    if (id == null) throw const AccountException('Nessun account connesso.');
    await _db
        .from('profiles')
        .update({'deletion_requested_at': DateTime.now().toIso8601String()})
        .eq('id', id);
  }

  /// Annulla la richiesta, se si è ancora nei 30 giorni.
  Future<void> cancelDeletion() async {
    final id = currentUser?.id;
    if (id == null) throw const AccountException('Nessun account connesso.');
    await _db
        .from('profiles')
        .update({'deletion_requested_at': null})
        .eq('id', id);
  }
}

class AccountException implements Exception {
  const AccountException(this.message);
  final String message;

  @override
  String toString() => message;
}
