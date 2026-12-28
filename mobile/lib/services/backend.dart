import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:postgrest/postgrest.dart';
import 'package:url_launcher/url_launcher.dart';

/// Chi ha fatto accesso, secondo il server.
class PkUser {
  const PkUser({
    required this.id,
    required this.name,
    required this.role,
    this.email,
  });

  factory PkUser.fromJson(Map<String, dynamic> json) => PkUser(
    id: json['id'] as String,
    name: (json['name'] as String?) ?? '',
    role: (json['role'] as String?) ?? 'user',
    email: json['email'] as String?,
  );

  final String id;
  final String name;
  final String role;
  final String? email;
}

/// L'unico punto da cui l'app parla con il server.
///
/// L'app non conosce Supabase, né le sue chiavi, né un token: chiama `/api` sul
/// proprio dominio e il browser allega da solo un cookie `HttpOnly`, che questo
/// codice non può leggere. Uno script malevolo dentro la pagina non troverebbe
/// quindi niente da rubare. Vedi `gateway/README.md`.
class Backend {
  Backend(
    String origin, {
    http.Client? client,
    this.onSignedOut = openSignIn,
  }) : _origin = origin {
    _http = _GatewayClient(client ?? http.Client(), this);
    _rest = PostgrestClient('$origin/api/db', httpClient: _http);
  }

  final String _origin;

  /// Chiamata quando il server risponde che la sessione non vale più: scaduta,
  /// chiusa da un altro dispositivo, o account cancellato.
  final void Function() onSignedOut;

  late final http.Client _http;
  late final PostgrestClient _rest;
  final _changes = StreamController<PkUser?>.broadcast();
  String _csrf = '';

  PkUser? _user;
  PkUser? get user => _user;
  Stream<PkUser?> get changes => _changes.stream;

  PostgrestQueryBuilder<void> from(String table) => _rest.from(table);

  /// Chiede al server chi è collegato. Da chiamare all'avvio.
  Future<PkUser?> loadSession() async {
    final data = await getJson('/api/session') as Map<String, dynamic>;
    _csrf = (data['csrf'] as String?) ?? '';
    final user = data['user'];
    _user = user is Map<String, dynamic> ? PkUser.fromJson(user) : null;
    _changes.add(_user);
    return _user;
  }

  Future<dynamic> getJson(String path) async {
    final res = await _http.get(Uri.parse('$_origin$path'));
    if (res.statusCode != 200) {
      throw BackendException('Il server non risponde (${res.statusCode}).');
    }
    return jsonDecode(utf8.decode(res.bodyBytes));
  }

  Future<void> signOut() async {
    await _http.post(Uri.parse('$_origin/esci'), body: {'csrf': _csrf});
    _user = null;
    _changes.add(null);
    onSignedOut();
  }

  /// Accesso e registrazione sono pagine del server, non dell'app: la password
  /// non passa mai da questo codice.
  static void openSignIn() => _open('/accedi');

  static void openAccount() => _open('/account');

  static void _open(String path) =>
      unawaited(launchUrl(Uri.base.resolve(path), webOnlyWindowName: '_self'));
}

class _GatewayClient extends http.BaseClient {
  _GatewayClient(this._inner, this._backend);

  final http.Client _inner;
  final Backend _backend;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    // Dimostra che la richiesta nasce da questa pagina e non da un altro sito.
    if (request.method != 'GET' && request.method != 'HEAD') {
      request.headers['X-CSRF-Token'] = _backend._csrf;
    }
    final response = await _inner.send(request);
    if (response.statusCode == 401) _backend.onSignedOut();
    return response;
  }
}

class BackendException implements Exception {
  const BackendException(this.message);
  final String message;

  @override
  String toString() => message;
}
