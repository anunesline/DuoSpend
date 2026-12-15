import 'package:app/features/goals/data/repositories/savings_goal_repository.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:app/features/goals/data/models/savings_goal_model.dart';
import 'package:app/features/goals/domain/models/savings_goal.dart';

// In-process transport for UI fixtures; authorization is exercised separately
// against the real callable in v1-private-reads.e2e.test.js.
SavingsGoalRepository fakeGoalListingRepository({
  required FirebaseFirestore firestore,
  required FirebaseAuth auth,
  Future<Map<String, dynamic>> Function(String, Map<String, dynamic>)? callable,
}) => SavingsGoalRepository(
  firestore: firestore,
  auth: auth,
  callable: (name, data) async {
    if (name != 'listV1SavingsGoals') {
      if (callable != null) return callable(name, data);
      final uid = auth.currentUser!.uid;
      final goals = firestore.collection('savingsGoals');
      final id = (data['goalId'] as String?) ?? '';
      final ref = goals.doc(id);
      final snapshot = await ref.get();
      final goal = snapshot.exists && snapshot.data() != null
          ? SavingsGoalModel.fromMap(snapshot.data()!, documentId: id) : null;
      if (name == 'createSavingsGoal') {
        if (snapshot.exists) throw StateError('Meta existente.');
        final now = DateTime.now();
        final wallet = await firestore.collection('wallets').doc(data['walletId'] as String).get();
        final members = wallet.exists && wallet.data()?['memberIds'] is List
            ? List<String>.from(wallet.data()!['memberIds'] as List) : [uid];
        final created = SavingsGoal(id: id, name: data['name'] as String,
          targetAmount: (data['targetAmount'] as num).toDouble(),
          category: SavingsGoalCategory.fromValue(data['category'] as String?),
          deadline: DateTime.tryParse(data['deadline']?.toString() ?? ''),
          walletId: data['walletId'] as String, createdByUserId: uid,
          memberIds: members, createdAt: now, updatedAt: now);
        await ref.set(SavingsGoalModel.toMap(created));
        return {'goal': SavingsGoalModel.toMap(created)};
      }
      if (goal == null || !goal.hasMember(uid)) throw StateError('Sem acesso à meta.');
      if (name == 'getSavingsGoal') return {'goal': SavingsGoalModel.toMap(goal)};
      if (name == 'getSavingsGoalMovements') {
        final rows = await ref.collection('movements').get();
        return {'movements': rows.docs.map((row) => {...row.data(), 'id': row.id}).toList()};
      }
      if (goal.createdByUserId != uid) throw StateError('Somente o responsável pode alterar.');
      if (name == 'shareSavingsGoal') {
        final wallet = await firestore.collection('wallets').doc(data['walletId'] as String).get();
        if (!wallet.exists) throw StateError('Carteira não encontrada.');
        final next = goal.copyWith(walletId: data['walletId'] as String,
          memberIds: List<String>.from(wallet.data()!['memberIds'] as List), updatedAt: DateTime.now());
        await ref.set(SavingsGoalModel.toMap(next));
        return {'goal': SavingsGoalModel.toMap(next)};
      }
      if (name == 'updateSavingsGoalMetadata') {
        final target = (data['targetAmount'] as num).toDouble();
        if (target < goal.savedAmount) throw StateError('Alvo abaixo do saldo.');
        final next = goal.copyWith(name: data['name'] as String,
          targetAmount: target, category: SavingsGoalCategory.fromValue(data['category'] as String?),
          deadline: DateTime.tryParse(data['deadline']?.toString() ?? ''),
          clearDeadline: data['deadline'] == null, updatedAt: DateTime.now());
        await ref.set(SavingsGoalModel.toMap(next));
        return {'goal': SavingsGoalModel.toMap(next)};
      }
      if (name == 'archiveSavingsGoal') {
        if (goal.savedAmount > 0) throw StateError('Meta com saldo.');
        final next = goal.copyWith(status: SavingsGoalStatus.archived, updatedAt: DateTime.now());
        await ref.set(SavingsGoalModel.toMap(next));
        return {'goal': SavingsGoalModel.toMap(next)};
      }
      throw StateError('Chamada inesperada: $name');
    }
    final rows = await firestore.collection('savingsGoals')
        .where('walletId', isEqualTo: data['walletId'])
        .where('memberIds', arrayContains: auth.currentUser!.uid)
        .get();
    return {
      'goals': rows.docs.map((doc) => {...doc.data(), 'id': doc.id}).toList(),
      'nextCursor': null,
    };
  },
);
