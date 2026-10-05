import 'package:app/features/goals/domain/models/savings_goal.dart';
import 'package:app/features/goals/presentation/widgets/orbit_goals_overview.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final createdAt = DateTime(2026, 10, 3);

  SavingsGoal goal({
    required String id,
    required String name,
    required List<String> memberIds,
    required double savedAmount,
    required double targetAmount,
  }) => SavingsGoal(
    id: id,
    name: name,
    targetAmount: targetAmount,
    savedAmount: savedAmount,
    walletId: memberIds.length > 1 ? 'shared-wallet' : 'solo-wallet',
    createdByUserId: 'aline',
    memberIds: memberIds,
    createdAt: createdAt,
    updatedAt: createdAt,
  );

  testWidgets(
    'cards exibem Eu ou Nós pela própria meta e preservam progresso e valores',
    (tester) async {
      final solo = goal(
        id: 'solo',
        name: 'Reserva pessoal',
        memberIds: const ['aline'],
        savedAmount: 25,
        targetAmount: 100,
      );
      final shared = goal(
        id: 'shared',
        name: 'Viagem do casal',
        memberIds: const ['aline', 'matheus'],
        savedAmount: 50,
        targetAmount: 200,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(useMaterial3: true),
          home: Scaffold(
            body: SingleChildScrollView(
              child: OrbitGoalsPortfolioOverview(
                goals: [solo, shared],
                listGoals: [solo, shared],
                selectedGoalId: solo.id,
                formatMoney: (value) => 'R\$ ${value.toStringAsFixed(2)}',
                onGoalSelected: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Eu'), findsOneWidget);
      expect(find.text('Nós'), findsOneWidget);
      expect(find.text('R\$ 25.00 de R\$ 100.00'), findsOneWidget);
      expect(find.text('R\$ 50.00 de R\$ 200.00'), findsOneWidget);
      expect(find.text('25%'), findsWidgets);
      expect(find.text('Viagem do casal'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('card principal exibe o mesmo escopo abaixo do ícone', (
    tester,
  ) async {
    final shared = goal(
      id: 'shared-detail',
      name: 'Casa',
      memberIds: const ['aline', 'matheus'],
      savedAmount: 100,
      targetAmount: 400,
    );
    var actionsOpened = false;

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: OrbitGoalHeroCard(
              goal: shared,
              formatMoney: (value) => 'R\$ ${value.toStringAsFixed(2)}',
              formatDate: (value) => '03/10/2026',
              movements: const [],
              onActions: () => actionsOpened = true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Nós'), findsOneWidget);
    await tester.tap(find.byTooltip('Ações da meta'));
    expect(actionsOpened, isTrue);
    expect(tester.takeException(), isNull);
  });
}
