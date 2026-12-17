import 'package:app/features/settings/presentation/pages/orbit_settings_page.dart';
import 'package:firebase_core/firebase_core.dart';
// FlutterFire test fixture; no real Firebase project is initialized.
// ignore: depend_on_referenced_packages
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    setupFirebaseCoreMocks();
    await Firebase.initializeApp();
  });

  testWidgets('reset compartilhado informa indisponibilidade sem confirmação', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: OrbitSettingsPage(
          sharedWalletId: 'shared',
          sharedMemberIds: ['aline', 'matheus'],
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Reiniciar nosso Orbit'), 250);
    await tester.ensureVisible(find.text('Reiniciar nosso Orbit'));
    await tester.pumpAndSettle();
    expect(
      find.text(
        'Temporariamente indisponível para preservar os dados financeiros.',
      ),
      findsOneWidget,
    );

    await tester.tap(find.text('Reiniciar nosso Orbit'));
    await tester.pump();
    expect(
      find.textContaining(
        'reset compartilhado está temporariamente indisponível',
      ),
      findsOneWidget,
    );
    expect(find.byType(AlertDialog), findsNothing);
  });
}
