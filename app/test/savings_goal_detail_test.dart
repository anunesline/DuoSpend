import 'package:app/features/goals/data/models/savings_goal_model.dart';
import 'package:app/features/goals/data/repositories/savings_goal_repository.dart';
import 'package:app/features/goals/domain/models/savings_goal.dart';
import 'package:app/features/goals/presentation/pages/savings_goals_page.dart';
import 'package:app/features/home/data/models/wallet_model.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime(2026, 10, 3);

  WalletModel wallet({
    required String id,
    required WalletType type,
    required List<String> members,
  }) => WalletModel(
    id: id,
    name: id,
    balance: 0,
    type: type,
    ownerId: 'aline',
    memberIds: members,
    createdAt: now,
    updatedAt: now,
  );

  SavingsGoal goal({
    required String id,
    required String walletId,
    required List<String> members,
    String createdBy = 'aline',
  }) => SavingsGoal(
    id: id,
    name: 'Reserva',
    targetAmount: 1000,
    savedAmount: 250,
    category: SavingsGoalCategory.emergency,
    deadline: DateTime(2026, 12, 20),
    walletId: walletId,
    createdByUserId: createdBy,
    memberIds: members,
    createdAt: now,
    updatedAt: now,
  );

  testWidgets('ações do card abrem edição e preservam identidade e escopo', (
    tester,
  ) async {
    final firestore = FakeFirebaseFirestore();
    final repository = SavingsGoalRepository(
      firestore: firestore,
      auth: MockFirebaseAuth(mockUser: MockUser(uid: 'aline'), signedIn: true),
    );
    final solo = wallet(
      id: 'solo-wallet',
      type: WalletType.individual,
      members: const ['aline'],
    );
    final original = goal(
      id: 'goal-1',
      walletId: solo.id,
      members: solo.memberIds,
    );
    await firestore
        .collection('savingsGoals')
        .doc(original.id)
        .set(SavingsGoalModel.toMap(original));

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: SavingsGoalsPage(
          contextWallet: solo,
          individualWallets: [solo],
          scopeWallets: [solo],
          currentUserId: 'aline',
          repository: repository,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byTooltip('Ações da meta'), findsOneWidget);
    await tester.tap(find.byTooltip('Ações da meta'));
    await tester.pumpAndSettle();
    expect(find.text('Editar'), findsOneWidget);
    expect(find.text('Arquivar'), findsOneWidget);
    expect(find.text('Histórico'), findsOneWidget);

    await tester.tap(find.text('Editar'));
    await tester.pumpAndSettle();
    expect(find.text('Editar sonho'), findsOneWidget);
    expect(find.byType(TextField), findsNWidgets(2));
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Salvar alterações'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final persisted = await firestore
        .collection('savingsGoals')
        .doc(original.id)
        .get();
    final restored = SavingsGoalModel.fromMap(
      persisted.data()!,
      documentId: persisted.id,
    );
    expect(restored.id, original.id);
    expect(restored.savedAmount, original.savedAmount);
    expect(restored.walletId, original.walletId);
    expect(restored.memberIds, original.memberIds);
  });

  testWidgets(
    'ações do card não dão edição/arquivamento a membro sem autoria',
    (tester) async {
      final firestore = FakeFirebaseFirestore();
      final repository = SavingsGoalRepository(
        firestore: firestore,
        auth: MockFirebaseAuth(
          mockUser: MockUser(uid: 'matheus'),
          signedIn: true,
        ),
      );
      final shared = wallet(
        id: 'shared-wallet',
        type: WalletType.shared,
        members: const ['aline', 'matheus'],
      );
      final sharedGoal = goal(
        id: 'shared-goal',
        walletId: shared.id,
        members: shared.memberIds,
        createdBy: 'aline',
      );
      await firestore
          .collection('savingsGoals')
          .doc(sharedGoal.id)
          .set(SavingsGoalModel.toMap(sharedGoal));

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(useMaterial3: true),
          home: SavingsGoalsPage(
            contextWallet: shared,
            individualWallets: [shared],
            scopeWallets: [shared],
            currentUserId: 'matheus',
            repository: repository,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Ações da meta'));
      await tester.pumpAndSettle();

      expect(find.text('Histórico'), findsOneWidget);
      expect(find.text('Editar'), findsNothing);
      expect(find.text('Arquivar'), findsNothing);
      expect(find.text('Compartilhar com Nós'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('meta Nós vista a partir do contexto Solo mantém o badge Nós', (
    tester,
  ) async {
    final firestore = FakeFirebaseFirestore();
    final repository = SavingsGoalRepository(
      firestore: firestore,
      auth: MockFirebaseAuth(mockUser: MockUser(uid: 'aline'), signedIn: true),
    );
    final solo = wallet(
      id: 'solo-wallet',
      type: WalletType.individual,
      members: const ['aline'],
    );
    final shared = wallet(
      id: 'shared-wallet',
      type: WalletType.shared,
      members: const ['aline', 'matheus'],
    );
    final sharedGoal = goal(
      id: 'shared-goal',
      walletId: shared.id,
      members: shared.memberIds,
    );
    await firestore
        .collection('savingsGoals')
        .doc(sharedGoal.id)
        .set(SavingsGoalModel.toMap(sharedGoal));

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: SavingsGoalsPage(
          contextWallet: solo,
          individualWallets: [solo],
          scopeWallets: [solo, shared],
          currentUserId: 'aline',
          repository: repository,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Nós'), findsOneWidget);
    expect(find.text('Reserva'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
