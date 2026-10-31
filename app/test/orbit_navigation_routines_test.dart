import 'package:app/features/home/presentation/widgets/orbit_home_chrome.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<void> pumpNavigation(
    WidgetTester tester, {
    bool financeActive = false,
    bool routinesActive = false,
    bool aiActive = false,
    ValueChanged<String>? onAction,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          bottomNavigationBar: OrbitHomeNavigation(
            financeActive: financeActive,
            routinesActive: routinesActive,
            aiActive: aiActive,
            onHome: () => onAction?.call('home'),
            onFinance: () => onAction?.call('finance'),
            onRoutines: () => onAction?.call('routines'),
            onAi: () => onAction?.call('ai'),
            onCreate: () => onAction?.call('create'),
          ),
        ),
      ),
    );
  }

  void expectSelection(WidgetTester tester, String activeLabel) {
    for (final label in ['Início', 'Finanças', 'Rotinas', 'IA']) {
      expect(
        tester
            .getSemantics(find.text(label))
            .getSemanticsData()
            .flagsCollection
            .isSelected
            .toBoolOrNull(),
        label == activeLabel,
        reason: 'Only $activeLabel should be selected; checked $label.',
      );
    }
  }

  testWidgets(
    'routines has its own selected state without changing Home or Finance',
    (tester) async {
      final semantics = tester.ensureSemantics();

      await pumpNavigation(tester);
      expectSelection(tester, 'Início');
      final homeNavigationSize = tester.getSize(
        find.byType(OrbitHomeNavigation),
      );
      final homeCreateRect = tester.getRect(find.byType(OrbitHomeCreateButton));

      await pumpNavigation(tester, financeActive: true);
      expectSelection(tester, 'Finanças');

      await pumpNavigation(tester, routinesActive: true);
      expectSelection(tester, 'Rotinas');
      await pumpNavigation(tester, aiActive: true);
      expectSelection(tester, 'IA');
      expect(
        tester.getSize(find.byType(OrbitHomeNavigation)),
        homeNavigationSize,
      );
      expect(
        tester.getRect(find.byType(OrbitHomeCreateButton)),
        homeCreateRect,
      );
      expect(homeCreateRect.size, const Size(58, 58));
      expect(find.byType(OrbitHomeCreateButton), findsOneWidget);
      expect(tester.takeException(), isNull);
      semantics.dispose();
    },
  );

  testWidgets('IA selecionada mantém Home inativa e o FAB canônico', (
    tester,
  ) async {
    final actions = <String>[];
    await pumpNavigation(tester, aiActive: true, onAction: actions.add);

    expectSelection(tester, 'IA');
    expect(find.byType(OrbitHomeCreateButton), findsOneWidget);
    expect(
      tester.getSize(find.byType(OrbitHomeCreateButton)),
      const Size(58, 58),
    );
    await tester.tap(find.byType(OrbitHomeCreateButton));
    await tester.pump();
    expect(actions, ['create']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('routines keeps canonical create hit area and all destinations', (
    tester,
  ) async {
    final actions = <String>[];
    await pumpNavigation(tester, routinesActive: true, onAction: actions.add);
    final createRect = tester.getRect(find.byType(OrbitHomeCreateButton));
    for (final point in [
      createRect.topCenter + const Offset(0, 2),
      createRect.center,
      createRect.centerLeft + const Offset(2, 0),
      createRect.centerRight - const Offset(2, 0),
    ]) {
      await tester.tapAt(point);
      await tester.pump();
    }
    expect(actions, ['create', 'create', 'create', 'create']);

    for (final label in ['Início', 'Finanças', 'Rotinas', 'IA']) {
      await tester.tap(find.text(label));
      await tester.pump();
    }
    expect(actions.skip(4), ['home', 'finance', 'routines', 'ai']);
    expect(tester.takeException(), isNull);
  });
}
