import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:parkour_notot/repositories/spot_repository.dart';
import 'package:parkour_notot/services/backend.dart';

http.Response _json(http.Request request, Object data, [int status = 200]) => http.Response(
  jsonEncode(data),
  status,
  request: request,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

void main() {
  final session = {
    'user': {'id': 'u1', 'name': 'Anna', 'role': 'user'},
    'csrf': 'prova-csrf',
  };

  test('le modifiche portano il token CSRF e nessuna chiave', () async {
    final seen = <http.Request>[];
    final backend = Backend(
      'https://pk.test',
      onSignedOut: () {},
      client: MockClient((request) async {
        seen.add(request);
        return request.url.path == '/api/session'
            ? _json(request, session)
            : _json(request, const <Object>[], 201);
      }),
    );
    await backend.loadSession();
    expect(backend.user?.name, 'Anna');

    await backend.from('ratings').insert({'stars': 4});
    expect(seen.last.url.path, '/api/db/ratings');
    expect(seen.last.headers['X-CSRF-Token'], 'prova-csrf');
    for (final request in seen) {
      final names = request.headers.keys.map((k) => k.toLowerCase());
      expect(names, isNot(contains('apikey')));
      expect(names, isNot(contains('authorization')));
    }
  });

  test('una sessione non più valida riporta all\'accesso', () async {
    var signedOut = 0;
    final backend = Backend(
      'https://pk.test',
      onSignedOut: () => signedOut++,
      client: MockClient((request) async => _json(request, {'message': 'x'}, 401)),
    );
    await expectLater(backend.from('spots').select('id'), throwsException);
    expect(signedOut, 1);
  });

  test('gli spot oltre i primi mille non si perdono', () async {
    final backend = Backend(
      'https://pk.test',
      onSignedOut: () {},
      client: MockClient((request) async {
        final from = int.parse(request.url.queryParameters['offset'] ?? '0');
        return _json(request, [
          for (var i = from; i < from + 1000 && i < 1706; i++)
            {'id': '$i', 'name': 'Spot $i', 'lat': 1.0, 'lng': 2.0},
        ]);
      }),
    );
    final spots = await SpotRepository(backend).fetchAll();
    expect(spots, hasLength(1706));
    expect(spots.map((s) => s.id).toSet(), hasLength(1706));
  });
}
