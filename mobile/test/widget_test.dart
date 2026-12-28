import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:parkour_notot/main.dart';
import 'package:parkour_notot/providers.dart';

/// La shell tocca il server attraverso profilo, gate e chat. Nei test non c'è
/// nessun backend: si sostituiscono i provider di ingresso, e nessuno arriva
/// mai al client.
List<Override> _shellOverrides({bool safetyAccepted = true}) => [
  isSignedInProvider.overrideWithValue(false),
  currentUserIdProvider.overrideWithValue(null),
  safetyAcceptedProvider.overrideWith((ref) async => safetyAccepted),
  currentProfileProvider.overrideWith((ref) async => null),
];

void main() {
  testWidgets('la shell espone le cinque sezioni', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: _shellOverrides(),
        child: const MaterialApp(home: HomeScreen()),
      ),
    );
    await tester.pump();

    expect(find.text('Mappa'), findsWidgets);
    expect(find.text('Lista'), findsWidgets);
    expect(find.text('Chat'), findsWidgets);
    expect(find.text('Video'), findsWidgets);
    expect(find.text('Profilo'), findsWidgets);
  });

  testWidgets('chi non ha accettato il gate vede la striscia "senza spot"', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: _shellOverrides(safetyAccepted: false),
        child: const MaterialApp(home: HomeScreen()),
      ),
    );
    await tester.pump();

    // Rifiutare non è un vicolo cieco: si resta dentro, e il modo per tornare
    // indietro è sempre visibile.
    expect(find.textContaining('Mappa senza spot'), findsOneWidget);
    expect(find.text('Rivedi l\'avviso'), findsOneWidget);
  });

  testWidgets('chi ha accettato non vede nessuna striscia', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: _shellOverrides(),
        child: const MaterialApp(home: HomeScreen()),
      ),
    );
    await tester.pump();

    expect(find.textContaining('Mappa senza spot'), findsNothing);
  });
}
