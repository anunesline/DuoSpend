import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:app/features/home/presentation/widgets/balance_card.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Widget buildBalanceCard() {
    return const MaterialApp(
      home: Scaffold(
        body: BalanceCard(
          balance: 1250,
          income: 2000,
          expense: 750,
        ),
      ),
    );
  }

  testWidgets('keeps hidden values after the card is recreated', (tester) async {
    await tester.pumpWidget(buildBalanceCard());
    await tester.pumpAndSettle();

    expect(find.byTooltip('Ocultar valores'), findsOneWidget);

    await tester.tap(find.byTooltip('Ocultar valores'));
    await tester.pumpAndSettle();

    expect(find.byTooltip('Mostrar valores'), findsOneWidget);
    expect(find.text('R\$ ••••••'), findsNWidgets(3));

    // Simulate leaving the screen and creating it again in a new app session.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(buildBalanceCard());
    await tester.pumpAndSettle();

    expect(find.byTooltip('Mostrar valores'), findsOneWidget);
    expect(find.text('R\$ ••••••'), findsNWidgets(3));
  });

  testWidgets('persists showing values when the user turns visibility back on', (tester) async {
    SharedPreferences.setMockInitialValues({
      'orbit_balance_values_visible': false,
    });

    await tester.pumpWidget(buildBalanceCard());
    await tester.pumpAndSettle();

    expect(find.byTooltip('Mostrar valores'), findsOneWidget);

    await tester.tap(find.byTooltip('Mostrar valores'));
    await tester.pumpAndSettle();

    expect(find.byTooltip('Ocultar valores'), findsOneWidget);

    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getBool('orbit_balance_values_visible'), isTrue);
  });
}
