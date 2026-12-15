import 'package:flutter_test/flutter_test.dart';
import 'package:app/features/budgets/domain/models/budget.dart';
import 'package:app/features/budgets/domain/models/budget_consumption.dart';
import 'package:app/features/budgets/domain/services/budget_consumption_service.dart';
import 'package:app/features/transactions/data/models/transaction_model.dart';

void main() {
  const service = BudgetConsumptionService();
  final budget = Budget(id: 'budget', walletId: 'wallet', category: 'Mercado', month: DateTime(2026, 8), limitAmount: 100, createdByUserId: 'user', createdAt: DateTime(2026, 8, 1), updatedAt: DateTime(2026, 8, 1));
  TransactionModel expense({double value = 50, String category = 'Mercado', DateTime? date, bool settlement = false, String? paymentMethod, DateTime? financialSettledAt}) => TransactionModel(id: '${value}_${category}_${date}_$paymentMethod', description: 'Compra', value: value, type: 'expense', date: date ?? DateTime(2026, 8, 10), walletId: 'wallet', category: category, subcategory: 'Geral', isSettlement: settlement, paymentMethod: paymentMethod, financialSettledAt: financialSettledAt);

  test('calcula gasto abaixo do limite e categoria sem gasto', () {
    final result = service.calculate(budget: budget, transactions: [expense(value: 50)]);
    expect(result.spentAmount, 50); expect(result.remainingAmount, 50); expect(result.health, BudgetHealth.healthy);
    expect(service.calculate(budget: budget, transactions: [expense(category: 'Lazer')]).spentAmount, 0);
  });

  test('identifica atenção, limite exato e estouro', () {
    expect(service.calculate(budget: budget, transactions: [expense(value: 80)]).health, BudgetHealth.attention);
    final exact = service.calculate(budget: budget, transactions: [expense(value: 100)]);
    expect(exact.percentageDisplay, 100); expect(exact.remainingAmount, 0); expect(exact.health, BudgetHealth.attention);
    expect(service.calculate(budget: budget, transactions: [expense(value: 101)]).health, BudgetHealth.exceeded);
  });

  test('ignora outro mês, outra carteira, receitas e settlements', () {
    final income = TransactionModel(id: 'income', description: 'Salário', value: 500, type: 'income', date: DateTime(2026, 8, 1), walletId: 'wallet', category: 'Mercado', subcategory: 'Geral');
    final otherWallet = TransactionModel(id: 'other', description: 'Compra', value: 90, type: 'expense', date: DateTime(2026, 8, 1), walletId: 'other', category: 'Mercado', subcategory: 'Geral');
    final result = service.calculate(budget: budget, transactions: [expense(value: 20, date: DateTime(2026, 9, 1)), expense(value: 30, settlement: true), income, otherWallet]);
    expect(result.spentAmount, 0);
  });

  test('recalcula após alteração de categoria, mês ou exclusão', () {
    final original = expense(value: 70);
    expect(service.calculate(budget: budget, transactions: [original]).spentAmount, 70);

    final movedCategory = expense(value: 70, category: 'Lazer');
    expect(service.calculate(budget: budget, transactions: [movedCategory]).spentAmount, 0);

    final movedMonth = expense(value: 70, date: DateTime(2026, 9, 1));
    expect(service.calculate(budget: budget, transactions: [movedMonth]).spentAmount, 0);
    expect(service.calculate(budget: budget, transactions: const []).spentAmount, 0);
  });
  test('associa Moradia a Casa histórica sem considerar a subcategoria', () {
    final housingBudget = budget.copyWith(category: 'Moradia');
    expect(service.calculate(budget: housingBudget, transactions: [expense(value: 40, category: 'Moradia'), expense(value: 25, category: 'Casa')]).spentAmount, 65);
  });

  test('normaliza caixa, acentos e espaços de aliases e categorias canônicas', () {
    final housingBudget = budget.copyWith(category: 'Moradia');
    final foodBudget = budget.copyWith(category: 'Alimentação');

    for (final category in ['CASA', 'moradia', '  Casa  ']) {
      expect(service.calculate(budget: housingBudget, transactions: [expense(category: category)]).spentAmount, 50);
    }
    for (final category in ['MERCADO', 'alimentacao', '  Alimentação  ']) {
      expect(service.calculate(budget: foodBudget, transactions: [expense(category: category)]).spentAmount, 50);
    }
  });

  test('mantém filtros de categoria, período, tipo e carteira', () {
    final housingBudget = budget.copyWith(category: 'Moradia');
    final income = TransactionModel(id: 'housing-income', description: 'Reembolso', value: 50, type: 'income', date: DateTime(2026, 8, 10), walletId: 'wallet', category: 'Moradia', subcategory: 'Aluguel/Financiamento');
    expect(service.calculate(budget: housingBudget, transactions: [expense(value: 20, category: 'Transporte'), expense(value: 30, category: 'Casa', date: DateTime(2026, 9, 1)), income]).spentAmount, 0);
  });

  test('separa escopos compartilhados e deduplica por transaction id', () {
    final sharedExpense = TransactionModel(
      id: 'shared',
      description: 'Aluguel',
      value: 40,
      type: 'expense',
      date: DateTime(2026, 8, 10),
      walletId: 'wallet',
      category: 'Moradia',
      subcategory: 'Aluguel/Financiamento',
      splitType: 'equal',
      memberShares: const {'user': 20, 'partner': 20},
      purchaseFor: 'both',
    );
    final housingBudget = budget.copyWith(category: 'Moradia');
    expect(
      service
          .calculate(budget: housingBudget, transactions: [sharedExpense])
          .spentAmount,
      0,
    );
    expect(
      service
          .calculate(
            budget: housingBudget,
            transactions: [sharedExpense],
            walletIsShared: true,
          )
          .spentAmount,
      40,
    );
    expect(
      service
          .calculate(
            budget: housingBudget,
            transactions: [sharedExpense, sharedExpense],
            walletIsShared: true,
          )
          .spentAmount,
      40,
    );
  });

  test('orçamento compartilhado considera compra Nós sem divisão formal', () {
    final foodBudget = budget.copyWith(category: 'Alimentação');
    final purchase = expense(
      value: 253.26,
      category: 'Alimentação',
      paymentMethod: 'creditCard',
      financialSettledAt: DateTime(2026, 9, 6),
    );
    expect(
      service.calculate(
        budget: foodBudget,
        transactions: [purchase],
        walletIsShared: true,
      ).spentAmount,
      253.26,
    );
  });

  test('modalidade de pagamento e data de liquidação não mudam a competência', () {
    final foodBudget = budget.copyWith(category: 'Alimentação');
    for (final method in ['pix', 'debitCard', 'creditCard']) {
      expect(
        service.calculate(
          budget: foodBudget,
          transactions: [
            expense(
              value: 20,
              category: 'Alimentação',
              paymentMethod: method,
              financialSettledAt: DateTime(2026, 9, 1),
            ),
          ],
          walletIsShared: true,
        ).spentAmount,
        20,
      );
    }
    expect(
      service.calculate(
        budget: foodBudget,
        transactions: [
          expense(
            value: 30,
            category: 'Alimentação',
            date: DateTime(2026, 8, 31),
            financialSettledAt: DateTime(2026, 9, 6),
          ),
        ],
        walletIsShared: true,
      ).spentAmount,
      30,
    );
  });
}
