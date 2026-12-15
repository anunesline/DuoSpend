import 'package:flutter/foundation.dart';

import '../../../home/data/models/wallet_model.dart';
import '../../../transactions/data/models/transaction_model.dart';
import '../../../transactions/data/repositories/transaction_repository.dart';
import '../../data/repositories/budget_repository.dart';
import '../../domain/models/budget.dart';
import '../../domain/models/budget_consumption.dart';
import '../../domain/services/budget_consumption_service.dart';
import '../../domain/services/budget_service.dart';

class BudgetsController extends ChangeNotifier {
  final WalletModel wallet;
  final List<WalletModel> availableWallets;
  final String currentUserId;
  final BudgetRepository _repository;
  final BudgetService _service;
  final BudgetConsumptionService _consumptionService;
  final TransactionRepository _transactionRepository;
  List<TransactionModel> transactions;
  final Map<String, List<TransactionModel>> _transactionsByWallet = {};
  List<Budget> budgets = const [];
  bool isLoading = false;
  bool isProcessing = false;
  String? errorMessage;

  BudgetsController({
    required this.wallet,
    required this.currentUserId,
    required this.transactions,
    this.availableWallets = const [],
    BudgetRepository? repository,
    BudgetService? service,
    BudgetConsumptionService? consumptionService,
    TransactionRepository? transactionRepository,
  }) : _repository = repository ?? BudgetRepository(),
       _service = service ?? const BudgetService(),
       _consumptionService =
           consumptionService ?? const BudgetConsumptionService(),
       _transactionRepository =
           transactionRepository ?? TransactionRepository();

  bool get canManage => wallet.hasMember(currentUserId);
  bool canManageBudget(Budget budget) =>
      budget.createdByUserId == currentUserId &&
      scopeWallets.any((item) => item.id == budget.walletId &&
          item.hasMember(currentUserId));
  List<WalletModel> get scopeWallets =>
      availableWallets.isEmpty ? [wallet] : availableWallets;
  WalletModel? walletForScope(bool shared) {
    for (final candidate in scopeWallets) {
      if (candidate.isShared == shared) return candidate;
    }
    return null;
  }

  WalletModel _walletForBudget(Budget budget) {
    for (final candidate in scopeWallets) {
      if (candidate.id == budget.walletId) return candidate;
    }
    throw StateError('A carteira do orçamento não está disponível.');
  }

  List<TransactionModel> transactionsFor(Budget budget) =>
      _transactionsByWallet[budget.walletId] ?? transactions;
  bool _isSharedBudget(Budget budget) {
    for (final item in scopeWallets) {
      if (item.id == budget.walletId) return item.isShared;
    }
    return wallet.isShared;
  }

  List<BudgetConsumption> forMonth(DateTime month) {
    final selected = DateTime(month.year, month.month);
    final occurrences = <Budget>[];
    for (final budget in budgets) {
      if (budget.isArchived) continue;
      final start = DateTime(budget.month.year, budget.month.month);
      final end = budget.recurrenceEndMonth == null ? null : DateTime(
        budget.recurrenceEndMonth!.year, budget.recurrenceEndMonth!.month,
      );
      final applies = budget.isRecurring
          ? !selected.isBefore(start) && (end == null || !selected.isAfter(end))
          : selected == start;
      if (applies) occurrences.add(budget.copyWith(month: selected));
    }
    return List.unmodifiable(occurrences.map((budget) =>
      _consumptionService.calculate(
        budget: budget,
        transactions: transactionsFor(budget),
        walletIsShared: _isSharedBudget(budget),
      ),
    ));
  }

  Future<void> load() async {
    isLoading = true;
    errorMessage = null;
    notifyListeners();
    try {
      final loaded = await Future.wait(
        scopeWallets.map((scopeWallet) async {
          final walletBudgets = await _repository.getByWallet(
            wallet: scopeWallet,
          );
          final walletTransactions = await _transactionRepository
              .getTransactionsByWallet(scopeWallet.id, wallet: scopeWallet);
          return (scopeWallet, walletBudgets, walletTransactions);
        }),
      );
      budgets = List.unmodifiable(loaded.expand((item) => item.$2));
      _transactionsByWallet
        ..clear()
        ..addEntries(loaded.map((item) => MapEntry(item.$1.id, item.$3)));
      transactions = List.unmodifiable(loaded.expand((item) => item.$3));
    } catch (_) {
      errorMessage = 'Não foi possível carregar os orçamentos.';
      budgets = const [];
    } finally {
      isLoading = false;
      notifyListeners();
    }
  }

  Future<Budget?> create({
    required String category,
    required DateTime month,
    required double limitAmount,
    bool isRecurring = false,
    WalletModel? targetWallet,
  }) async {
    if (!canManage || isProcessing) {
      errorMessage = 'Você não tem permissão para alterar estes orçamentos.';
      notifyListeners();
      return null;
    }
    isProcessing = true;
    errorMessage = null;
    notifyListeners();
    try {
      final destination = targetWallet ?? wallet;
      if (!destination.hasMember(currentUserId))
        throw StateError('Você não tem acesso à carteira escolhida.');
      final budget = _service.create(
        id: _repository.createId(),
        walletId: destination.id,
        category: category,
        month: month,
        limitAmount: limitAmount,
        createdByUserId: currentUserId,
        isRecurring: isRecurring,
      );
      await _repository.create(budget: budget, wallet: destination);
      budgets = List.unmodifiable([budget, ...budgets]);
      return budget;
    } catch (error) {
      errorMessage = error.toString();
      return null;
    } finally {
      isProcessing = false;
      notifyListeners();
    }
  }

  Future<Budget?> update(
    Budget budget, {
    required String category,
    required DateTime month,
    required double limitAmount,
    bool isRecurring = false,
  }) async {
    if (!canManageBudget(budget) || isProcessing) return null;
    isProcessing = true;
    errorMessage = null;
    notifyListeners();
    try {
      final persisted = budgets.firstWhere((item) => item.id == budget.id);
      final destination = _walletForBudget(persisted);
      final effectiveMonth = DateTime(month.year, month.month);
      final seriesStart = DateTime(persisted.month.year, persisted.month.month);
      if (persisted.isRecurring && effectiveMonth.isAfter(seriesStart)) {
        final replacement = _service.create(
          id: _repository.createId(),
          walletId: persisted.walletId,
          category: category,
          month: effectiveMonth,
          limitAmount: limitAmount,
          createdByUserId: persisted.createdByUserId,
          isRecurring: isRecurring,
        );
        await _repository.splitRecurring(
          original: persisted,
          replacement: replacement,
          wallet: destination,
        );
        final truncated = persisted.copyWith(
          recurrenceEndMonth: DateTime(effectiveMonth.year, effectiveMonth.month - 1),
          updatedAt: DateTime.now(),
        );
        budgets = List.unmodifiable([
          ...budgets.where((item) => item.id != persisted.id),
          truncated,
          replacement,
        ]);
        return replacement;
      }
      final updated = _service.update(
        budget: persisted,
        category: category,
        month: month,
        limitAmount: limitAmount,
        isRecurring: isRecurring,
      );
      await _repository.update(budget: updated, wallet: destination);
      budgets = List.unmodifiable(
        budgets.map((item) => item.id == updated.id ? updated : item),
      );
      return updated;
    } catch (error) {
      errorMessage = error.toString();
      return null;
    } finally {
      isProcessing = false;
      notifyListeners();
    }
  }


  Future<bool> removeFromMonth(Budget budget, DateTime month) async {
    if (!canManageBudget(budget) || isProcessing) return false;
    isProcessing = true;
    errorMessage = null;
    notifyListeners();
    try {
      final persisted = budgets.firstWhere((item) => item.id == budget.id);
      await _repository.deleteFromMonth(budget: persisted, month: month, wallet: _walletForBudget(persisted));
      final selected = DateTime(month.year, month.month);
      final start = DateTime(persisted.month.year, persisted.month.month);
      if (persisted.isRecurring && selected.isAfter(start)) {
        final previous = DateTime(selected.year, selected.month - 1);
        budgets = List.unmodifiable(budgets.map((item) => item.id == persisted.id ? item.copyWith(recurrenceEndMonth: previous, updatedAt: DateTime.now()) : item));
      } else {
        budgets = List.unmodifiable(budgets.where((item) => item.id != persisted.id));
      }
      return true;
    } catch (error) {
      errorMessage = error.toString();
      return false;
    } finally {
      isProcessing = false;
      notifyListeners();
    }
  }

  Future<Budget?> changeStatus(Budget budget, BudgetStatus status) async {
    if (!canManageBudget(budget) || isProcessing) return null;
    isProcessing = true;
    errorMessage = null;
    notifyListeners();
    try {
      final persisted = budgets.firstWhere((item) => item.id == budget.id);
      final updated = await _repository.changeStatus(
        budget: persisted,
        status: status,
        wallet: _walletForBudget(persisted),
      );
      budgets = List.unmodifiable(
        budgets.map((item) => item.id == updated.id ? updated : item),
      );
      return updated;
    } catch (error) {
      errorMessage = error.toString();
      return null;
    } finally {
      isProcessing = false;
      notifyListeners();
    }
  }
}
