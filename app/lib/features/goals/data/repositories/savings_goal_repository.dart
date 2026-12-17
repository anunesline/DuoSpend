import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../../../home/data/models/wallet_model.dart';
import '../../domain/models/savings_goal.dart';
import '../../domain/models/savings_goal_movement.dart';
import '../models/savings_goal_model.dart';
import '../models/savings_goal_movement_model.dart';

class SavingsGoalRepository {
  static const _goalsCollection = 'savingsGoals';
  static const _movementsCollection = 'movements';
  static const _principalWalletId = 'principal';

  final FirebaseFirestore _firestore;
  final FirebaseAuth _auth;
  final Future<Map<String, dynamic>> Function(String, Map<String, dynamic>)? _callable;

  SavingsGoalRepository({
    FirebaseFirestore? firestore,
    FirebaseAuth? auth,
    this._callable,
  }) : _firestore = firestore ?? FirebaseFirestore.instance,
       _auth = auth ?? FirebaseAuth.instance;

  String? get authenticatedUid => _auth.currentUser?.uid.trim();

  Future<Map<String, dynamic>> _callFunction(
    String name,
    Map<String, dynamic> payload,
  ) async {
    final callable = _callable;
    if (callable != null) return callable(name, payload);
    final result = await FirebaseFunctions.instance.httpsCallable(name).call(payload);
    return Map<String, dynamic>.from(result.data as Map);
  }

  String createGoalId() {
    return _firestore.collection(_goalsCollection).doc().id;
  }

  String createMovementId(String goalId) {
    final normalizedGoalId = goalId.trim();

    if (normalizedGoalId.isEmpty) {
      throw ArgumentError.value(goalId, 'goalId', 'Informe a meta.');
    }

    return _goalReference(normalizedGoalId)
        .collection(_movementsCollection)
        .doc()
        .id;
  }

  Future<SavingsGoal> createGoal({
    required SavingsGoal goal,
    required WalletModel contextWallet,
  }) async {
    final userId = _requireUserId();

    if (goal.id.trim().isEmpty) {
      throw ArgumentError.value(goal.id, 'goal.id', 'A meta precisa de ID.');
    }

    if (goal.walletId.trim() != contextWallet.id.trim()) {
      throw StateError('A meta não pertence à carteira informada.');
    }

    if (!contextWallet.hasMember(userId)) {
      throw StateError('Usuário sem acesso à carteira da meta.');
    }

    if (goal.createdByUserId != userId) {
      throw StateError('O responsável da meta deve ser o usuário atual.');
    }

    if (goal.savedAmount != 0) {
      throw StateError(
        'A meta deve ser criada vazia e receber o valor por aporte.',
      );
    }

    final normalizedGoal = goal.copyWith(
      memberIds: contextWallet.memberIds,
      updatedAt: DateTime.now(),
    );

    final response = await _callFunction('createSavingsGoal', {
      'goalId': normalizedGoal.id,
      'walletId': normalizedGoal.walletId,
      'name': normalizedGoal.name,
      'targetAmount': normalizedGoal.targetAmount,
      'category': normalizedGoal.category.name,
      'deadline': normalizedGoal.deadline?.toIso8601String(),
    });
    if (_requireUserId() != userId) throw StateError('A sessão foi alterada.');
    return SavingsGoalModel.fromMap(Map<String, dynamic>.from(response['goal'] as Map));
  }

  Future<List<SavingsGoal>> getGoalsByWallet(String walletId) async {
    return getGoalsForWallets([walletId]);
  }

  Future<List<SavingsGoal>> getGoalsForWallets(
    Iterable<String> walletIds,
  ) async {
    final userId = _requireUserId();
    final normalizedWalletIds = walletIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet();

    if (normalizedWalletIds.isEmpty) {
      return const [];
    }

    final pages = await Future.wait(
      normalizedWalletIds.map((id) => _listWalletGoals(id, userId)),
    );
    final goals = pages.expand((page) => page).toList()
      ..sort((first, second) {
        if (first.isArchived != second.isArchived) {
          return first.isArchived ? 1 : -1;
        }
        return second.updatedAt.compareTo(first.updatedAt);
      });

    return List.unmodifiable(goals);
  }

  Future<List<SavingsGoal>> _listWalletGoals(String walletId, String uid) async {
    final goals = <SavingsGoal>[];
    final seenCursors = <String>{};
    String? cursor;
    do {
      if (_requireUserId() != uid) throw StateError('A sessão foi alterada.');
      final response = await _callFunction('listV1SavingsGoals', {
        'walletId': walletId,
        'after': ?cursor,
      });
      if (_requireUserId() != uid) throw StateError('A sessão foi alterada.');
      for (final row in response['goals'] as List) {
        final goal = SavingsGoalModel.fromMap(
          Map<String, dynamic>.from(row as Map),
        );
        if (goal.walletId != walletId || goal.id.isEmpty) {
          throw StateError('Resposta de metas incompatível com a carteira.');
        }
        goals.add(goal);
      }
      cursor = response['nextCursor'] as String?;
      if (cursor != null && (cursor.isEmpty || !seenCursors.add(cursor))) {
        throw StateError('Cursor inválido na leitura de metas.');
      }
    } while (cursor != null);
    return goals;
  }

  Future<SavingsGoal> shareWithWallet({
    required String goalId,
    required WalletModel sharedWallet,
  }) async {
    final userId = _requireUserId();
    if (!sharedWallet.isShared || !sharedWallet.hasMember(userId)) {
      throw StateError('Usuário sem acesso à carteira compartilhada.');
    }
    final response = await _callFunction('shareSavingsGoal', {
      'goalId': goalId.trim(), 'walletId': sharedWallet.id,
    });
    return SavingsGoalModel.fromMap(Map<String, dynamic>.from(response['goal'] as Map));
  }

  Future<SavingsGoal?> getGoalById(String goalId) async {
    final userId = _requireUserId();
    final normalizedGoalId = goalId.trim();

    if (normalizedGoalId.isEmpty) {
      return null;
    }

    final response = await _callFunction('getSavingsGoal', {'goalId': normalizedGoalId});
    if (_requireUserId() != userId) throw StateError('A sessão foi alterada.');
    return SavingsGoalModel.fromMap(Map<String, dynamic>.from(response['goal'] as Map));
  }

  Future<List<SavingsGoalMovement>> getMovements({
    required String goalId,
  }) async {
    final userId = _requireUserId();
    final normalizedGoalId = goalId.trim();

    if (normalizedGoalId.isEmpty) {
      return const [];
    }

    final response = await _callFunction('getSavingsGoalMovements', {'goalId': normalizedGoalId});
    if (_requireUserId() != userId) throw StateError('A sessão foi alterada.');
    final movements = (response['movements'] as List)
        .map((row) => SavingsGoalMovementModel.fromMap(Map<String, dynamic>.from(row as Map)))
        .toList()
          ..sort(
            (first, second) => second.occurredAt.compareTo(first.occurredAt),
          );

    return List.unmodifiable(movements);
  }

  Future<SavingsGoal> contribute({
    required String goalId,
    required WalletModel sourceWallet,
    required double amount,
    required String operationId,
    DateTime? occurredAt,
  }) {
    return _moveMoney(
      goalId: goalId,
      financialWallet: sourceWallet,
      amount: amount,
      operationId: operationId,
      movementType: 'contribution',
      occurredAt: occurredAt,
    );
  }

  Future<SavingsGoal> withdraw({
    required String goalId,
    required WalletModel destinationWallet,
    required double amount,
    required String operationId,
    DateTime? occurredAt,
  }) {
    return _moveMoney(
      goalId: goalId,
      financialWallet: destinationWallet,
      amount: amount,
      operationId: operationId,
      movementType: 'withdrawal',
      occurredAt: occurredAt,
    );
  }

  Future<WalletModel> getFinancialWallet({required String walletId}) async {
    final userId = _requireUserId();
    final normalizedWalletId = walletId.trim();

    if (normalizedWalletId.isEmpty) {
      throw ArgumentError.value(walletId, 'walletId', 'Informe a carteira.');
    }

    final walletReference = _financialWalletReference(
      userId: userId,
      walletId: normalizedWalletId,
    );
    final walletDocument = await walletReference.get();

    if (!walletDocument.exists || walletDocument.data() == null) {
      throw StateError('Carteira financeira não encontrada.');
    }

    final data = walletDocument.data()!;
    _validateFinancialWalletDocument(
      data: data,
      userId: userId,
      walletId: normalizedWalletId,
    );

    return WalletModel.fromMap({
      ...data,
      'id': data['id']?.toString().trim().isNotEmpty == true
          ? data['id']
          : walletDocument.id,
    });
  }

  Future<SavingsGoal> update({
    required String goalId,
    required String name,
    required double targetAmount,
    SavingsGoalCategory? category,
    DateTime? deadline,
    DateTime? updatedAt,
  }) async {
    final userId = _requireUserId();
    final normalizedGoalId = goalId.trim();
    final normalizedName = name.trim();

    if (normalizedGoalId.isEmpty) {
      throw ArgumentError.value(goalId, 'goalId', 'Informe a meta.');
    }

    if (normalizedName.isEmpty) {
      throw ArgumentError.value(name, 'name', 'Informe o nome da meta.');
    }

    if (!targetAmount.isFinite || targetAmount <= 0) {
      throw ArgumentError.value(
        targetAmount,
        'targetAmount',
        'O valor-alvo deve ser maior que zero.',
      );
    }

    final response = await _callFunction('updateSavingsGoalMetadata', {
      'goalId': normalizedGoalId, 'name': normalizedName,
      'targetAmount': targetAmount, 'category': category?.name,
      'deadline': deadline?.toIso8601String(),
    });
    if (_requireUserId() != userId) throw StateError('A sessão foi alterada.');
    return SavingsGoalModel.fromMap(Map<String, dynamic>.from(response['goal'] as Map));
  }

  Future<SavingsGoal> archive({
    required String goalId,
    DateTime? archivedAt,
  }) async {
    final userId = _requireUserId();
    final normalizedGoalId = goalId.trim();

    if (normalizedGoalId.isEmpty) {
      throw ArgumentError.value(goalId, 'goalId', 'Informe a meta.');
    }

    final response = await _callFunction('archiveSavingsGoal', {'goalId': normalizedGoalId});
    if (_requireUserId() != userId) throw StateError('A sessão foi alterada.');
    return SavingsGoalModel.fromMap(Map<String, dynamic>.from(response['goal'] as Map));
  }

  Future<SavingsGoal> _moveMoney({
    required String goalId,
    required WalletModel financialWallet,
    required double amount,
    required String operationId,
    required String movementType,
    DateTime? occurredAt,
  }) async {
    final userId = _requireUserId();
    final normalizedGoalId = goalId.trim();
    final normalizedOperationId = operationId.trim();

    if (normalizedGoalId.isEmpty) {
      throw ArgumentError.value(goalId, 'goalId', 'Informe a meta.');
    }

    if (normalizedOperationId.isEmpty) {
      throw ArgumentError.value(
        operationId,
        'operationId',
        'A movimentação precisa de uma chave idempotente.',
      );
    }

    if (!amount.isFinite || amount <= 0) {
      throw ArgumentError.value(
        amount,
        'amount',
        'O valor deve ser maior que zero.',
      );
    }

    if (!financialWallet.isIndividual || !financialWallet.isOwner(userId)) {
      throw StateError(
        'A movimentação deve usar uma carteira individual do usuário.',
      );
    }

    final movementDate = occurredAt ?? DateTime.now();
    final result = await _callFunction('moveSavingsGoalMoney', {
      'goalId': normalizedGoalId,
      'walletId': financialWallet.id,
      'amount': amount,
      'operationId': normalizedOperationId,
      'movementType': movementType,
      'occurredAt': movementDate.toIso8601String(),
    });
    return SavingsGoalModel.fromMap(
      Map<String, dynamic>.from(result['goal'] as Map),
    );
  }

  DocumentReference<Map<String, dynamic>> _goalReference(String goalId) {
    return _firestore.collection(_goalsCollection).doc(goalId);
  }

  DocumentReference<Map<String, dynamic>> _financialWalletReference({
    required String userId,
    required String walletId,
  }) {
    if (walletId == _principalWalletId) {
      return _firestore
          .collection('users')
          .doc(userId)
          .collection('wallets')
          .doc(_principalWalletId);
    }

    return _firestore.collection('wallets').doc(walletId);
  }

  void _validateFinancialWalletDocument({
    required Map<String, dynamic> data,
    required String userId,
    required String walletId,
  }) {
    if (walletId == _principalWalletId) {
      return;
    }

    final ownerId = data['ownerId']?.toString().trim();
    final walletType = data['type']?.toString();

    if (ownerId != userId || walletType != WalletType.individual.value) {
      throw StateError('A carteira financeira não pertence ao usuário.');
    }
  }

  String _requireUserId() {
    final userId = _auth.currentUser?.uid.trim();

    if (userId == null || userId.isEmpty) {
      throw StateError('Usuário não autenticado.');
    }

    return userId;
  }

}
