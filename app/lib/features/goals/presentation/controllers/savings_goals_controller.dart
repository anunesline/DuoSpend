import 'package:flutter/foundation.dart';
import 'package:cloud_functions/cloud_functions.dart';

import '../../../home/data/models/wallet_model.dart';
import '../../data/repositories/savings_goal_repository.dart';
import '../../data/repositories/savings_goal_movement_command_store.dart';
import '../../domain/models/savings_goal.dart';
import '../../domain/models/savings_goal_movement.dart';
import '../../domain/services/savings_goal_service.dart';

class SavingsGoalsController extends ChangeNotifier {
  final SavingsGoalRepository _repository;
  final SavingsGoalService _service;
  final SavingsGoalMovementCommandStore _commandStore;
  final WalletModel contextWallet;
  final List<WalletModel> scopeWallets;
  final String currentUserId;

  List<SavingsGoal> goals = const [];
  List<WalletModel> financialWallets;
  Map<String, List<SavingsGoalMovement>> movementsByGoal = const {};
  final Set<String> _loadingHistoryGoalIds = {};

  bool isLoading = false;
  bool isProcessing = false;
  String? processingGoalId;
  String? errorMessage;
  PendingSavingsGoalMovement? pendingMovement;
  String? pendingMovementNotice;
  bool _disposed = false;

  SavingsGoalsController({
    required this.contextWallet,
    this.scopeWallets = const [],
    required List<WalletModel> financialWallets,
    required this.currentUserId,
    SavingsGoalRepository? repository,
    SavingsGoalService? service,
    SavingsGoalMovementCommandStore? commandStore,
  }) : financialWallets = List.from(financialWallets),
       _repository = repository ?? SavingsGoalRepository(),
       _service = service ?? const SavingsGoalService(),
       _commandStore = commandStore ?? SharedPreferencesSavingsGoalMovementCommandStore();

  bool get canRecoverPendingHere {
    final command = pendingMovement;
    return command != null &&
        goals.any((goal) => goal.id == command.goalId &&
            goal.walletId == command.goalWalletId) &&
        financialWallets.any((wallet) => wallet.id == command.walletId);
  }

  Future<void> loadPendingMovement() async {
    if (_repository.authenticatedUid != currentUserId) return;
    try {
      pendingMovement = await _commandStore.read(currentUserId);
      pendingMovementNotice = pendingMovement == null ? null
          : 'Há uma movimentação ainda sem resultado confirmado. Verifique antes de iniciar outra.';
    } catch (error) {
      pendingMovementNotice = error.toString();
    }
    _notifyListeners();
  }

  double get totalSaved {
    return goals
        .where((goal) => !goal.isArchived)
        .fold<double>(0, (total, goal) => total + goal.savedAmount);
  }

  double get totalTarget {
    return goals
        .where((goal) => !goal.isArchived)
        .fold<double>(0, (total, goal) => total + goal.targetAmount);
  }

  int get activeGoalCount {
    return goals.where((goal) => goal.isActive).length;
  }

  Future<void> loadGoals() async {
    isLoading = true;
    errorMessage = null;
    _notifyListeners();

    try {
      goals = await _repository.getGoalsForWallets(_visibleWalletIds);
    } catch (error, stackTrace) {
      debugPrint('Erro ao carregar metas: $error');
      debugPrintStack(stackTrace: stackTrace);
      errorMessage = 'Não foi possível carregar suas metas.';
      goals = const [];
    } finally {
      isLoading = false;
      _notifyListeners();
    }
  }

  Iterable<String> get _visibleWalletIds => contextWallet.isShared
      ? [contextWallet.id]
      : [contextWallet.id, ...scopeWallets.where((wallet) => wallet.isShared).map((wallet) => wallet.id)];

  bool isLoadingHistoryFor(String goalId) {
    return _loadingHistoryGoalIds.contains(goalId);
  }

  Future<List<SavingsGoalMovement>?> loadMovements(SavingsGoal goal) async {
    if (_loadingHistoryGoalIds.contains(goal.id)) {
      return movementsByGoal[goal.id];
    }

    _loadingHistoryGoalIds.add(goal.id);
    errorMessage = null;
    _notifyListeners();

    try {
      final movements = await _repository.getMovements(goalId: goal.id);
      movementsByGoal = Map.unmodifiable({
        ...movementsByGoal,
        goal.id: movements,
      });

      return movements;
    } catch (error, stackTrace) {
      debugPrint('Erro ao carregar histórico da meta: $error');
      debugPrintStack(stackTrace: stackTrace);
      errorMessage = _friendlyError(
        error,
        fallback: 'Não foi possível carregar o histórico da meta.',
      );

      return null;
    } finally {
      _loadingHistoryGoalIds.remove(goal.id);
      _notifyListeners();
    }
  }

  Future<SavingsGoal?> createGoal({
    required String name,
    required double targetAmount,
    SavingsGoalCategory category = SavingsGoalCategory.others,
    DateTime? deadline,
    WalletModel? targetWallet,
  }) async {
    if (isProcessing) {
      return null;
    }

    isProcessing = true;
    errorMessage = null;
    _notifyListeners();

    try {
      final goal = _service.create(
        id: _repository.createGoalId(),
        name: name,
        targetAmount: targetAmount,
        category: category,
        walletId: (targetWallet ?? contextWallet).id,
        createdByUserId: currentUserId,
        memberIds: (targetWallet ?? contextWallet).memberIds,
        deadline: deadline,
      );

      final created = await _repository.createGoal(
        goal: goal, contextWallet: targetWallet ?? contextWallet);

      goals = List.unmodifiable([created, ...goals]);

      return created;
    } catch (error, stackTrace) {
      debugPrint('Erro ao criar meta: $error');
      debugPrintStack(stackTrace: stackTrace);
      errorMessage = _friendlyError(
        error,
        fallback: 'Não foi possível criar a meta.',
      );

      return null;
    } finally {
      isProcessing = false;
      _notifyListeners();
    }
  }

  Future<SavingsGoal?> shareGoal(SavingsGoal goal, WalletModel sharedWallet) async {
    if (isProcessing) return null;
    isProcessing = true;
    processingGoalId = goal.id;
    _notifyListeners();
    try {
      final shared = await _repository.shareWithWallet(goalId: goal.id, sharedWallet: sharedWallet);
      goals = List.unmodifiable(goals.map((item) => item.id == shared.id ? shared : item));
      return shared;
    } catch (error) {
      errorMessage = _friendlyError(error, fallback: 'Não foi possível compartilhar a meta.');
      return null;
    } finally {
      isProcessing = false;
      processingGoalId = null;
      _notifyListeners();
    }
  }

  Future<SavingsGoal?> contribute({
    required SavingsGoal goal,
    required WalletModel sourceWallet,
    required double amount,
  }) {
    return _move(
      goal: goal,
      financialWallet: sourceWallet,
      amount: amount,
      isContribution: true,
    );
  }

  Future<SavingsGoal?> withdraw({
    required SavingsGoal goal,
    required WalletModel destinationWallet,
    required double amount,
  }) {
    return _move(
      goal: goal,
      financialWallet: destinationWallet,
      amount: amount,
      isContribution: false,
    );
  }

  Future<SavingsGoal?> updateGoal({
    required SavingsGoal goal,
    required String name,
    required double targetAmount,
    SavingsGoalCategory? category,
    DateTime? deadline,
  }) async {
    if (isProcessing) {
      return null;
    }

    isProcessing = true;
    processingGoalId = goal.id;
    errorMessage = null;
    _notifyListeners();

    try {
      _service.update(
        goal: goal,
        name: name,
        targetAmount: targetAmount,
        category: category,
        deadline: deadline,
      );

      final updatedGoal = await _repository.update(
        goalId: goal.id,
        name: name,
        targetAmount: targetAmount,
        category: category,
        deadline: deadline,
      );
      final updatedGoals =
          goals
              .map(
                (currentGoal) => currentGoal.id == updatedGoal.id
                    ? updatedGoal
                    : currentGoal,
              )
              .toList()
            ..sort((first, second) {
              if (first.isArchived != second.isArchived) {
                return first.isArchived ? 1 : -1;
              }

              return second.updatedAt.compareTo(first.updatedAt);
            });

      goals = List.unmodifiable(updatedGoals);

      return updatedGoal;
    } catch (error, stackTrace) {
      debugPrint('Erro ao editar meta: $error');
      debugPrintStack(stackTrace: stackTrace);
      errorMessage = _friendlyError(
        error,
        fallback: 'Não foi possível editar a meta.',
      );

      return null;
    } finally {
      isProcessing = false;
      processingGoalId = null;
      _notifyListeners();
    }
  }

  Future<SavingsGoal?> archiveGoal(SavingsGoal goal) async {
    if (isProcessing) {
      return null;
    }

    isProcessing = true;
    processingGoalId = goal.id;
    errorMessage = null;
    _notifyListeners();

    try {
      final archivedGoal = await _repository.archive(goalId: goal.id);
      final updatedGoals =
          goals
              .map(
                (currentGoal) => currentGoal.id == archivedGoal.id
                    ? archivedGoal
                    : currentGoal,
              )
              .toList()
            ..sort((first, second) {
              if (first.isArchived != second.isArchived) {
                return first.isArchived ? 1 : -1;
              }

              return second.updatedAt.compareTo(first.updatedAt);
            });

      goals = List.unmodifiable(updatedGoals);

      return archivedGoal;
    } catch (error, stackTrace) {
      debugPrint('Erro ao arquivar meta: $error');
      debugPrintStack(stackTrace: stackTrace);
      errorMessage = _friendlyError(
        error,
        fallback: 'Não foi possível arquivar a meta.',
      );

      return null;
    } finally {
      isProcessing = false;
      processingGoalId = null;
      _notifyListeners();
    }
  }

  Future<SavingsGoal?> _move({
    required SavingsGoal goal,
    required WalletModel financialWallet,
    required double amount,
    required bool isContribution,
  }) async {
    if (isProcessing) {
      return null;
    }

    isProcessing = true;
    processingGoalId = goal.id;
    errorMessage = null;
    _notifyListeners();

    try {
      _assertSession();
      final movementType = isContribution ? 'contribution' : 'withdrawal';
      final existing = await _commandStore.read(currentUserId);
      _assertSession();
      if (existing != null) {
        pendingMovement = existing;
        if (!existing.matches(userId: currentUserId, goalId: goal.id,
            goalWalletId: goal.walletId, walletId: financialWallet.id,
            movementType: movementType, amount: amount)) {
          pendingMovementNotice = 'Há outra movimentação pendente. Verifique-a antes de iniciar uma nova.';
          errorMessage = pendingMovementNotice;
          return null;
        }
        return await _resolvePending(existing, financialWallet);
      }

      final candidate = PendingSavingsGoalMovement(
        userId: currentUserId,
        goalId: goal.id,
        goalWalletId: goal.walletId,
        walletId: financialWallet.id,
        operationId: _repository.createMovementId(goal.id),
        movementType: movementType,
        amount: amount,
        occurredAt: DateTime.now().toUtc(),
      );
      final command = await _commandStore.saveIfVacant(candidate);
      _assertSession();
      pendingMovement = command;
      if (!command.matches(userId: currentUserId, goalId: goal.id,
          goalWalletId: goal.walletId, walletId: financialWallet.id,
          movementType: movementType, amount: amount)) {
        pendingMovementNotice = 'Há outra movimentação pendente. Verifique-a antes de iniciar uma nova.';
        errorMessage = pendingMovementNotice;
        return null;
      }
      return command.operationId == candidate.operationId
          ? await _submitPending(command, financialWallet)
          : await _resolvePending(command, financialWallet);
    } catch (error, stackTrace) {
      debugPrint('Erro ao movimentar meta: $error');
      debugPrintStack(stackTrace: stackTrace);
      if (error is _GoalMovementRejected) {
        errorMessage = _friendlyError(error.cause,
            fallback: 'A movimentação foi rejeitada pelo servidor.');
        pendingMovementNotice = null;
      } else if (pendingMovement != null) {
        pendingMovementNotice = 'Resultado ainda não confirmado. Verifique ou retome esta movimentação; não inicie outra.';
        errorMessage = pendingMovementNotice;
      } else {
        errorMessage = _friendlyError(error,
            fallback: 'Não foi possível guardar a movimentação. Nenhuma chamada foi enviada.');
      }

      return null;
    } finally {
      isProcessing = false;
      processingGoalId = null;
      _notifyListeners();
    }
  }

  Future<SavingsGoal?> recoverPendingMovement() async {
    if (isProcessing) return null;
    isProcessing = true;
    errorMessage = null;
    _notifyListeners();
    try {
      _assertSession();
      final command = await _commandStore.read(currentUserId);
      _assertSession();
      pendingMovement = command;
      if (command == null) {
        pendingMovementNotice = null;
        return null;
      }
      if (!canRecoverPendingHere) {
        pendingMovementNotice = 'A movimentação pertence a outra meta ou carteira. Volte ao contexto original para verificá-la.';
        return null;
      }
      final wallet = financialWallets.firstWhere((item) => item.id == command.walletId);
      return await _resolvePending(command, wallet);
    } catch (error, stackTrace) {
      debugPrint('Recuperação da movimentação ainda indisponível: $error');
      debugPrintStack(stackTrace: stackTrace);
      pendingMovementNotice = error is _GoalMovementRejected
          ? null
          : 'Resultado ainda não confirmado. Tente verificar novamente quando a conexão voltar.';
      errorMessage = error is _GoalMovementRejected
          ? _friendlyError(error.cause, fallback: 'Movimentação rejeitada pelo servidor.')
          : pendingMovementNotice;
      return null;
    } finally {
      isProcessing = false;
      _notifyListeners();
    }
  }

  Future<SavingsGoal> _resolvePending(
    PendingSavingsGoalMovement command,
    WalletModel wallet,
  ) async {
    final movements = await _repository.getMovements(goalId: command.goalId);
    _assertSession();
    for (final movement in movements.where((row) => row.id == command.operationId)) {
      if (movement.goalId != command.goalId ||
          movement.walletId != command.walletId ||
          movement.createdByUserId != command.userId ||
          movement.type.name != command.movementType ||
          movement.amount != command.amount ||
          !movement.occurredAt.isAtSameMomentAs(command.occurredAt)) {
        throw StateError('Histórico divergente para a movimentação pendente.');
      }
      final goal = await _repository.getGoalById(command.goalId);
      _assertSession();
      if (goal == null || goal.walletId != command.goalWalletId) {
        throw StateError('Não foi possível confirmar a meta da movimentação.');
      }
      await _applyConfirmed(command, goal);
      return goal;
    }
    return _submitPending(command, wallet);
  }

  Future<SavingsGoal> _submitPending(
    PendingSavingsGoalMovement command,
    WalletModel wallet,
  ) async {
    SavingsGoal updatedGoal;
    try {
      updatedGoal = command.movementType == 'contribution'
          ? await _repository.contribute(goalId: command.goalId,
              sourceWallet: wallet, amount: command.amount,
              operationId: command.operationId, occurredAt: command.occurredAt)
          : await _repository.withdraw(goalId: command.goalId,
              destinationWallet: wallet, amount: command.amount,
              operationId: command.operationId, occurredAt: command.occurredAt);
    } catch (error) {
      if (_isDefinitiveRejection(error)) {
        await _commandStore.removeIfMatches(command);
        pendingMovement = null;
        throw _GoalMovementRejected(error);
      }
      rethrow;
    }
    _assertSession();
    if (updatedGoal.id != command.goalId ||
        updatedGoal.walletId != command.goalWalletId) {
      throw const FormatException('Resposta da movimentação inconclusiva.');
    }
    await _applyConfirmed(command, updatedGoal);
    return updatedGoal;
  }

  Future<void> _applyConfirmed(
    PendingSavingsGoalMovement command,
    SavingsGoal goal,
  ) async {
    _assertSession();
    goals = List.unmodifiable(goals.map((item) => item.id == goal.id ? goal : item));
    pendingMovementNotice = null;
    try {
      await _commandStore.removeIfMatches(command);
      pendingMovement = null;
    } catch (error) {
      pendingMovement = command;
      pendingMovementNotice = 'Movimentação confirmada. A pendência local será verificada novamente.';
      debugPrint('Falha ao limpar comando confirmado da meta: $error');
    }
    try {
      final persistedWallet = await _repository.getFinancialWallet(walletId: command.walletId);
      _assertSession();
      financialWallets = financialWallets.map((wallet) =>
          wallet.id == persistedWallet.id ? persistedWallet : wallet).toList();
    } catch (error) {
      pendingMovementNotice = 'Movimentação confirmada. Atualize a carteira para ver o saldo novo.';
      debugPrint('Saldo confirmado, mas atualização visual indisponível: $error');
    }
  }

  void _assertSession() {
    if (_repository.authenticatedUid != currentUserId) {
      throw StateError('A sessão mudou; a pendência não será usada por outro usuário.');
    }
  }

  bool _isDefinitiveRejection(Object error) {
    if (error is! FirebaseFunctionsException || error.code != 'permission-denied') {
      return false;
    }
    return const {
      'goal_movement_input_invalid', 'goal_financial_data_invalid',
      'goal_not_active', 'goal_target_exceeded',
      'goal_wallet_insufficient_balance', 'goal_withdrawal_invalid',
      'goal_movement_date_invalid', 'personal_financial_reset_in_progress',
      'goal_movement_amount_must_have_at_most_two_decimal_places',
    }.contains(error.message);
  }

  String _friendlyError(Object error, {required String fallback}) {
    final message = error.toString();

    if (message.contains('Saldo insuficiente')) {
      return 'Saldo insuficiente na carteira escolhida.';
    }

    if (message.contains('ultrapassa o valor restante')) {
      return 'O valor ultrapassa o que falta para concluir a meta.';
    }

    if (message.contains('ultrapassa o valor reservado')) {
      return 'O valor ultrapassa o total reservado na meta.';
    }

    if (message.contains('Retire o valor reservado')) {
      return 'Retire todo o valor reservado antes de arquivar.';
    }

    if (message.contains('menor que o valor reservado')) {
      return 'O valor-alvo não pode ser menor que o total reservado.';
    }

    if (error is ArgumentError || error is StateError) {
      return message
          .replaceFirst('Invalid argument(s): ', '')
          .replaceFirst('Bad state: ', '');
    }

    return fallback;
  }

  void _notifyListeners() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

class _GoalMovementRejected implements Exception {
  const _GoalMovementRejected(this.cause);
  final Object cause;
}
