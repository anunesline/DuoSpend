import 'dart:async';
import 'dart:io';

import 'package:app/features/goals/data/models/savings_goal_model.dart';
import 'package:app/features/goals/data/repositories/savings_goal_movement_command_store.dart';
import 'package:app/features/goals/data/repositories/savings_goal_repository.dart';
import 'package:app/features/goals/domain/models/savings_goal.dart';
import 'package:app/features/goals/presentation/controllers/savings_goals_controller.dart';
import 'package:app/features/home/data/models/wallet_model.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Harness {
  final db = FakeFirebaseFirestore();
  final auth = MockFirebaseAuth(mockUser: MockUser(uid: 'alice'), signedIn: true);
  final store = SharedPreferencesSavingsGoalMovementCommandStore();
  late final WalletModel wallet;
  late final SavingsGoal goal;
  late final SavingsGoalRepository repository;
  int writes = 0;
  int submissions = 0;
  final List<Map<String, dynamic>> submittedPayloads = [];
  bool failBeforeCommit = false;
  bool failAfterCommit = false;
  bool reject = false;
  bool conflict = false;
  bool failReads = false;
  Completer<void>? hold;
  Completer<void>? entered;

  Future<void> setUp() async {
    wallet = WalletModel(id: 'wallet-alice', name: 'Carteira', balance: 100,
      type: WalletType.individual, ownerId: 'alice', memberIds: const ['alice'],
      createdAt: DateTime(2026, 12, 1), updatedAt: DateTime(2026, 12, 1));
    goal = SavingsGoal(id: 'goal-alice', name: 'Reserva', targetAmount: 100,
      walletId: wallet.id, createdByUserId: 'alice', memberIds: const ['alice'],
      createdAt: DateTime(2026, 12, 1), updatedAt: DateTime(2026, 12, 1));
    await db.collection('wallets').doc(wallet.id).set(wallet.toMap());
    await db.collection('savingsGoals').doc(goal.id).set(SavingsGoalModel.toMap(goal));
    repository = SavingsGoalRepository(firestore: db, auth: auth, callable: _call);
  }

  SavingsGoalsController controller({SavingsGoalMovementCommandStore? commandStore,
      WalletModel? contextWallet, List<SavingsGoal>? goals}) {
    final result = SavingsGoalsController(contextWallet: contextWallet ?? wallet,
      financialWallets: [wallet], currentUserId: 'alice', repository: repository,
      commandStore: commandStore ?? store);
    result.goals = goals ?? [goal];
    return result;
  }

  Future<Map<String, dynamic>> _call(String name, Map<String, dynamic> payload) async {
    final goalRef = db.collection('savingsGoals').doc(goal.id);
    if (name == 'getSavingsGoalMovements') {
      if (failReads) {
        throw const SocketException('offline');
      }
      final rows = await goalRef.collection('movements').get();
      return {'movements': rows.docs.map((doc) => {...doc.data(), 'id': doc.id}).toList()};
    }
    if (name == 'getSavingsGoal') {
      final snapshot = await goalRef.get();
      return {'goal': snapshot.data()!};
    }
    if (name != 'moveSavingsGoalMoney') throw StateError('Unexpected $name');
    submissions++;
    submittedPayloads.add(Map<String, dynamic>.from(payload));
    entered?.complete();
    if (hold != null) await hold!.future;
    if (reject) {
      throw FirebaseFunctionsException(code: 'permission-denied',
        message: 'goal_wallet_insufficient_balance');
    }
    if (conflict) {
      throw FirebaseFunctionsException(code: 'permission-denied',
        message: 'goal_movement_operation_conflict');
    }
    final movementRef = goalRef.collection('movements').doc(payload['operationId'] as String);
    final previous = await movementRef.get();
    if (previous.exists) {
      return {'goal': (await goalRef.get()).data()!, 'idempotent': true};
    }
    if (failBeforeCommit) throw const SocketException('offline before commit');
    final amount = (payload['amount'] as num).toDouble();
    final current = (await goalRef.get()).data()!;
    final next = {...current, 'savedAmount': (current['savedAmount'] as num).toDouble() + amount};
    await goalRef.set(next);
    await movementRef.set({
      'id': payload['operationId'], 'goalId': goal.id, 'walletId': wallet.id,
      'type': payload['movementType'], 'amount': amount,
      'createdByUserId': 'alice', 'occurredAt': payload['occurredAt'],
    });
    final walletRef = db.collection('wallets').doc(wallet.id);
    await walletRef.update({'balance': (await walletRef.get()).data()!['balance'] - amount});
    writes++;
    if (failAfterCommit) throw const SocketException('response lost after commit');
    return {'goal': next, 'idempotent': false};
  }

  Future<int> movementCount() async =>
      (await db.collection('savingsGoals').doc(goal.id).collection('movements').get()).size;
}

class _FailOnceRemove implements SavingsGoalMovementCommandStore {
  _FailOnceRemove(this.delegate);
  final SavingsGoalMovementCommandStore delegate;
  bool fail = true;
  @override
  Future<PendingSavingsGoalMovement?> read(String uid) => delegate.read(uid);
  @override
  Future<PendingSavingsGoalMovement> saveIfVacant(PendingSavingsGoalMovement command) =>
      delegate.saveIfVacant(command);
  @override
  Future<void> removeIfMatches(PendingSavingsGoalMovement command) async {
    if (fail) {
      fail = false;
      throw const FileSystemException('local cleanup failed');
    }
    await delegate.removeIfMatches(command);
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('normal command is persisted before dispatch and cleared after confirmation', () async {
    final h = _Harness();
    await h.setUp();
    final c = h.controller();
    final result = await c.contribute(goal: h.goal, sourceWallet: h.wallet, amount: 12.34);
    expect(result?.savedAmount, 12.34);
    expect(h.writes, 1);
    expect(await h.store.read('alice'), isNull);
    expect(await h.movementCount(), 1);
    c.dispose();
  });

  test('lost response survives a new controller and read recovery makes no second write', () async {
    final h = _Harness();
    await h.setUp();
    h.failAfterCommit = true;
    final first = h.controller();
    expect(await first.contribute(goal: h.goal, sourceWallet: h.wallet, amount: 12.34), isNull);
    final pending = await h.store.read('alice');
    expect(pending, isNotNull);
    expect(first.pendingMovementNotice, contains('Resultado ainda não confirmado'));
    first.dispose();
    h.failAfterCommit = false;
    final reopened = h.controller();
    await reopened.loadPendingMovement();
    expect(reopened.pendingMovement?.operationId, pending!.operationId);
    final result = await reopened.recoverPendingMovement();
    expect(result?.savedAmount, 12.34);
    expect(h.writes, 1);
    expect(h.submissions, 1);
    expect(await h.store.read('alice'), isNull);
    expect(await h.movementCount(), 1);
    reopened.dispose();
  });

  test('before-commit network failure retries the exact persisted command', () async {
    final h = _Harness();
    await h.setUp();
    h.failBeforeCommit = true;
    final first = h.controller();
    expect(await first.contribute(goal: h.goal, sourceWallet: h.wallet, amount: 7), isNull);
    final pending = (await h.store.read('alice'))!;
    expect(h.writes, 0);
    first.dispose();
    h.failBeforeCommit = false;
    final reopened = h.controller();
    await reopened.loadPendingMovement();
    expect((await reopened.recoverPendingMovement())?.savedAmount, 7);
    expect(h.submissions, 2);
    expect(h.submittedPayloads[1], h.submittedPayloads[0]);
    expect(h.writes, 1);
    expect((await h.db.collection('savingsGoals').doc(h.goal.id)
        .collection('movements').get()).docs.single.id, pending.operationId);
    expect(await h.store.read('alice'), isNull);
    reopened.dispose();
  });

  test('different payload and wallet context cannot replace a pending command', () async {
    final h = _Harness();
    await h.setUp();
    h.failBeforeCommit = true;
    final first = h.controller();
    expect(await first.contribute(goal: h.goal, sourceWallet: h.wallet, amount: 7), isNull);
    final pending = (await h.store.read('alice'))!;
    expect(await first.contribute(goal: h.goal, sourceWallet: h.wallet, amount: 8), isNull);
    expect((await h.store.read('alice'))!.operationId, pending.operationId);
    expect(h.submissions, 1);
    first.dispose();
    final otherContext = WalletModel(id: 'other-wallet', name: 'Outra', balance: 0,
      type: WalletType.individual, ownerId: 'alice', memberIds: const ['alice'],
      createdAt: DateTime(2026), updatedAt: DateTime(2026));
    final switched = h.controller(contextWallet: otherContext, goals: const []);
    await switched.loadPendingMovement();
    expect(switched.canRecoverPendingHere, false);
    expect(await switched.recoverPendingMovement(), isNull);
    expect(h.submissions, 1);
    switched.dispose();
  });

  test('double tap never allocates a second command', () async {
    final h = _Harness();
    await h.setUp();
    h.hold = Completer<void>();
    h.entered = Completer<void>();
    final c = h.controller();
    final running = c.contribute(goal: h.goal, sourceWallet: h.wallet, amount: 5);
    await h.entered!.future;
    expect(await c.contribute(goal: h.goal, sourceWallet: h.wallet, amount: 5), isNull);
    h.hold!.complete();
    expect((await running)?.savedAmount, 5);
    expect(h.submissions, 1);
    expect(h.writes, 1);
    c.dispose();
  });

  test('failed local cleanup leaves a recoverable marker after backend success', () async {
    final h = _Harness();
    await h.setUp();
    final first = h.controller(commandStore: _FailOnceRemove(h.store));
    expect((await first.contribute(goal: h.goal, sourceWallet: h.wallet, amount: 4))?.savedAmount, 4);
    expect(await h.store.read('alice'), isNotNull);
    first.dispose();
    final reopened = h.controller();
    await reopened.loadPendingMovement();
    expect((await reopened.recoverPendingMovement())?.savedAmount, 4);
    expect(h.writes, 1);
    expect(await h.store.read('alice'), isNull);
    reopened.dispose();
  });

  test('confirmed backend rejection clears the command without a financial effect', () async {
    final h = _Harness();
    await h.setUp();
    h.reject = true;
    final c = h.controller();
    expect(await c.contribute(goal: h.goal, sourceWallet: h.wallet, amount: 101), isNull);
    expect(await h.store.read('alice'), isNull);
    expect(h.writes, 0);
    expect(await h.movementCount(), 0);
    c.dispose();
  });

  test('operation conflict is indeterminate and retains the original command', () async {
    final h = _Harness();
    await h.setUp();
    h.conflict = true;
    final c = h.controller();
    expect(await c.contribute(goal: h.goal, sourceWallet: h.wallet, amount: 3), isNull);
    final original = await h.store.read('alice');
    expect(original, isNotNull);
    expect(c.pendingMovementNotice, contains('Resultado ainda não confirmado'));
    expect(await c.contribute(goal: h.goal, sourceWallet: h.wallet, amount: 4), isNull);
    expect((await h.store.read('alice'))!.operationId, original!.operationId);
    expect(h.submissions, 1);
    c.dispose();
  });

  test('offline recovery retains the pending command and does not write', () async {
    final h = _Harness();
    await h.setUp();
    h.failAfterCommit = true;
    final first = h.controller();
    await first.contribute(goal: h.goal, sourceWallet: h.wallet, amount: 2);
    first.dispose();
    final pending = (await h.store.read('alice'))!;
    h.failReads = true;
    final reopened = h.controller();
    await reopened.loadPendingMovement();
    expect(await reopened.recoverPendingMovement(), isNull);
    expect((await h.store.read('alice'))!.operationId, pending.operationId);
    expect(reopened.pendingMovementNotice, contains('Resultado ainda não confirmado'));
    expect(h.writes, 1);
    expect(h.submissions, 1);
    reopened.dispose();
  });

  test('storage is UID-isolated and malformed commands fail closed', () async {
    final h = _Harness();
    await h.setUp();
    h.failBeforeCommit = true;
    final c = h.controller();
    await c.contribute(goal: h.goal, sourceWallet: h.wallet, amount: 5);
    expect(await h.store.read('alice'), isNotNull);
    expect(await h.store.read('bob'), isNull);
    c.dispose();
    final prefs = await SharedPreferences.getInstance();
    expect(await prefs.setString('orbit.goal.pending.v1.alice', '{broken'), true);
    await expectLater(h.store.read('alice'), throwsStateError);
    final again = h.controller();
    expect(await again.contribute(goal: h.goal, sourceWallet: h.wallet, amount: 6), isNull);
    expect(h.submissions, 1);
    again.dispose();
  });
}
