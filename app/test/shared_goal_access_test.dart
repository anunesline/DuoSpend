import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:app/features/goals/data/models/savings_goal_model.dart';
import 'package:app/features/goals/domain/models/savings_goal.dart';
import 'package:app/features/goals/domain/models/savings_goal_movement.dart';
import 'package:app/features/goals/presentation/controllers/savings_goals_controller.dart';
import 'package:app/features/home/data/models/wallet_model.dart';

import 'support/fake_goal_listing.dart';

void main() {
  MockFirebaseAuth auth(String userId) =>
      MockFirebaseAuth(mockUser: MockUser(uid: userId), signedIn: true);

  SavingsGoal sharedGoal() => SavingsGoal(
    id: 'shared-goal',
    name: 'Viagem',
    targetAmount: 3000,
    walletId: 'shared-wallet',
    createdByUserId: 'aline',
    memberIds: const ['aline', 'matheus'],
    createdAt: DateTime(2026, 8, 1),
    updatedAt: DateTime(2026, 8, 1),
  );

  WalletModel wallet({
    required String id,
    required String ownerId,
    required WalletType type,
    required List<String> memberIds,
    double balance = 0,
  }) => WalletModel(
    id: id,
    name: id,
    balance: balance,
    type: type,
    ownerId: ownerId,
    memberIds: memberIds,
    createdAt: DateTime(2026, 9, 1),
    updatedAt: DateTime(2026, 9, 1),
  );

  test('membro consulta meta compartilhada, não membro é bloqueado', () async {
    final firestore = FakeFirebaseFirestore();
    final goal = sharedGoal();
    await firestore
        .collection('savingsGoals')
        .doc(goal.id)
        .set(SavingsGoalModel.toMap(goal));

    final memberRepository = fakeGoalListingRepository(
      firestore: firestore,
      auth: auth('matheus'),
    );
    final outsiderRepository = fakeGoalListingRepository(
      firestore: firestore,
      auth: auth('outsider'),
    );

    expect((await memberRepository.getGoalById(goal.id))?.id, goal.id);
    await expectLater(
      outsiderRepository.getGoalById(goal.id),
      throwsStateError,
    );
  });

  test('compartilhar preserva a mesma meta, progresso e histórico', () async {
    final firestore = FakeFirebaseFirestore();
    final soloGoal = SavingsGoal(
      id: 'solo-goal',
      name: 'Reserva',
      targetAmount: 1000,
      savedAmount: 250,
      category: SavingsGoalCategory.emergency,
      deadline: DateTime(2026, 12, 20),
      walletId: 'aline-solo',
      createdByUserId: 'aline',
      memberIds: const ['aline'],
      createdAt: DateTime(2026, 9, 1),
      updatedAt: DateTime(2026, 9, 2),
    );
    await firestore
        .collection('savingsGoals')
        .doc(soloGoal.id)
        .set(SavingsGoalModel.toMap(soloGoal));
    await firestore
        .collection('savingsGoals')
        .doc(soloGoal.id)
        .collection('movements')
        .doc('movement-1')
        .set({
          'id': 'movement-1',
          'goalId': soloGoal.id,
          'walletId': 'aline-solo',
          'type': SavingsGoalMovementType.contribution.name,
          'amount': 250,
          'createdByUserId': 'aline',
          'occurredAt': DateTime(2026, 9, 2).toIso8601String(),
        });
    final sharedWallet = WalletModel(
      id: 'ours',
      name: 'Nós',
      balance: 0,
      type: WalletType.shared,
      ownerId: 'aline',
      memberIds: const ['aline', 'matheus'],
      createdAt: DateTime(2026, 9, 1),
      updatedAt: DateTime(2026, 9, 1),
    );
    await firestore.collection('wallets').doc(sharedWallet.id).set({
      'type': 'shared', 'ownerId': sharedWallet.ownerId,
      'memberIds': sharedWallet.memberIds,
    });
    final aline = fakeGoalListingRepository(
      firestore: firestore,
      auth: auth('aline'),
    );
    final shared = await aline.shareWithWallet(
      goalId: soloGoal.id,
      sharedWallet: sharedWallet,
    );
    final matheus = fakeGoalListingRepository(
      firestore: firestore,
      auth: auth('matheus'),
    );

    expect(shared.id, soloGoal.id);
    expect(shared.walletId, sharedWallet.id);
    expect(shared.savedAmount, 250);
    expect(shared.name, soloGoal.name);
    expect(shared.category, soloGoal.category);
    expect(shared.deadline, soloGoal.deadline);
    expect(shared.createdAt, soloGoal.createdAt);
    expect(
      await aline.getGoalsForWallets(['aline-solo', 'ours']),
      hasLength(1),
    );
    expect(await matheus.getGoalsByWallet('ours'), hasLength(1));
    final reloadedAline = fakeGoalListingRepository(
      firestore: firestore,
      auth: auth('aline'),
    );
    expect(
      (await reloadedAline.getGoalsForWallets([
        'aline-solo',
        'ours',
      ])).single.walletId,
      'ours',
    );
    expect((await matheus.getMovements(goalId: soloGoal.id)), hasLength(1));
    expect(
      (await firestore.collection('savingsGoals').get()).docs,
      hasLength(1),
    );
    await expectLater(
      matheus.update(goalId: soloGoal.id, name: 'Outra', targetAmount: 1000),
      throwsStateError,
    );
    await expectLater(matheus.archive(goalId: soloGoal.id), throwsStateError);
  });

  test('criação Eu e Nós usa as carteiras reais e isola a meta Solo', () async {
    final firestore = FakeFirebaseFirestore();
    final solo = wallet(
      id: 'aline-solo',
      ownerId: 'aline',
      type: WalletType.individual,
      memberIds: const ['aline'],
    );
    final ours = wallet(
      id: 'ours',
      ownerId: 'aline',
      type: WalletType.shared,
      memberIds: const ['aline', 'matheus'],
    );
    await firestore.collection('wallets').doc(solo.id).set({
      'type': 'individual', 'ownerId': solo.ownerId, 'memberIds': solo.memberIds,
    });
    await firestore.collection('wallets').doc(ours.id).set({
      'type': 'shared', 'ownerId': ours.ownerId, 'memberIds': ours.memberIds,
    });
    final aline = fakeGoalListingRepository(
      firestore: firestore,
      auth: auth('aline'),
    );
    final matheus = fakeGoalListingRepository(
      firestore: firestore,
      auth: auth('matheus'),
    );
    final now = DateTime(2026, 9, 3);

    await aline.createGoal(
      contextWallet: solo,
      goal: SavingsGoal(
        id: 'eu',
        name: 'Eu',
        targetAmount: 100,
        walletId: solo.id,
        createdByUserId: 'aline',
        memberIds: solo.memberIds,
        createdAt: now,
        updatedAt: now,
      ),
    );
    await aline.createGoal(
      contextWallet: ours,
      goal: SavingsGoal(
        id: 'nos',
        name: 'Nós',
        targetAmount: 200,
        walletId: ours.id,
        createdByUserId: 'aline',
        memberIds: ours.memberIds,
        createdAt: now,
        updatedAt: now,
      ),
    );

    expect((await aline.getGoalsByWallet(solo.id)).map((goal) => goal.id), [
      'eu',
    ]);
    expect((await aline.getGoalsByWallet(ours.id)).map((goal) => goal.id), [
      'nos',
    ]);
    expect(
      (await matheus.getGoalsForWallets([
        solo.id,
        ours.id,
      ])).map((goal) => goal.id),
      ['nos'],
    );
    final controller = SavingsGoalsController(
      contextWallet: solo,
      scopeWallets: [solo, ours],
      financialWallets: const [],
      currentUserId: 'aline',
      repository: aline,
    );
    await controller.loadGoals();

    expect(controller.goals, hasLength(2));
    expect(controller.goals.map((goal) => goal.id).toSet(), {'eu', 'nos'});
    expect(
      controller.goals.singleWhere((goal) => goal.id == 'nos').walletId,
      ours.id,
    );
    controller.dispose();
  });

  test('membro aporta em Meta Nós, mas não pode retirar', () async {
    final firestore = FakeFirebaseFirestore();
    final goal = sharedGoal().copyWith(savedAmount: 100);
    final matheusWallet = wallet(
      id: 'matheus-solo',
      ownerId: 'matheus',
      type: WalletType.individual,
      memberIds: const ['matheus'],
      balance: 50,
    );
    await firestore
        .collection('savingsGoals')
        .doc(goal.id)
        .set(SavingsGoalModel.toMap(goal));
    await firestore
        .collection('wallets')
        .doc(matheusWallet.id)
        .set(matheusWallet.toMap());
    final matheus = fakeGoalListingRepository(
      firestore: firestore,
      auth: auth('matheus'),
      callable: (name, payload) async {
        expect(name, 'moveSavingsGoalMoney');
        if (payload['movementType'] ==
            SavingsGoalMovementType.withdrawal.name) {
          throw StateError('Somente o titular pode retirar da meta.');
        }
        expect(
          payload['movementType'],
          SavingsGoalMovementType.contribution.name,
        );
        expect(payload['operationId'], 'matheus-contribution');
        final updated = goal.copyWith(
          savedAmount: goal.savedAmount + (payload['amount'] as num).toDouble(),
          updatedAt: DateTime.parse(payload['occurredAt'] as String),
        );
        await firestore
            .collection('savingsGoals')
            .doc(goal.id)
            .set(SavingsGoalModel.toMap(updated));
        return {'goal': SavingsGoalModel.toMap(updated)};
      },
    );

    final afterContribution = await matheus.contribute(
      goalId: goal.id,
      sourceWallet: matheusWallet,
      amount: 25,
      operationId: 'matheus-contribution',
      occurredAt: DateTime(2026, 9, 3),
    );

    expect(afterContribution.savedAmount, 125);
    await expectLater(
      matheus.withdraw(
        goalId: goal.id,
        destinationWallet: matheusWallet,
        amount: 10,
        operationId: 'matheus-withdrawal',
        occurredAt: DateTime(2026, 9, 3),
      ),
      throwsStateError,
    );
  });

  test(
    'loadGoals após dispose não notifica um controller descartado',
    () async {
      final firestore = FakeFirebaseFirestore();
      final solo = wallet(
        id: 'aline-solo',
        ownerId: 'aline',
        type: WalletType.individual,
        memberIds: const ['aline'],
      );
      final controller = SavingsGoalsController(
        contextWallet: solo,
        scopeWallets: const [],
        financialWallets: const [],
        currentUserId: 'aline',
        repository: fakeGoalListingRepository(
          firestore: firestore,
          auth: auth('aline'),
        ),
      );

      final pendingLoad = controller.loadGoals();
      controller.dispose();

      await pendingLoad;
    },
  );
}
