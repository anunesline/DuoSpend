import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:app/features/goals/data/models/savings_goal_model.dart';
import 'package:app/features/goals/data/repositories/savings_goal_repository.dart';
import 'package:app/features/goals/domain/models/savings_goal.dart';
import 'package:app/features/goals/presentation/controllers/savings_goals_controller.dart';
import 'package:app/features/home/data/models/credit_card_model.dart';
import 'package:app/features/home/data/models/wallet_model.dart';
import 'package:app/features/home/data/repositories/credit_card_repository.dart';
import 'package:app/features/transactions/data/models/transaction_model.dart';
import 'package:app/features/transactions/data/repositories/transaction_repository.dart';
import 'package:app/features/transactions/domain/calendar/financial_calendar_entry.dart';
import 'package:app/features/transactions/domain/calendar/financial_calendar_service.dart';

void main() {
  const userId = 'user-1';

  WalletModel wallet({
    required String id,
    double balance = 1000,
    String ownerId = userId,
  }) {
    return WalletModel(
      id: id,
      name: id,
      balance: balance,
      ownerId: ownerId,
      memberIds: [ownerId],
      createdAt: DateTime(2026, 8, 1),
      updatedAt: DateTime(2026, 8, 1),
    );
  }

  TransactionModel transaction({
    required String id,
    required String walletId,
    double value = 100,
    String type = 'expense',
    String? paidByMemberId = userId,
    String? paymentMethod = 'pix',
    String? paymentSourceId = 'financial-wallet',
    String financialStatus = 'pending',
  }) {
    return TransactionModel(
      id: id,
      description: id,
      value: value,
      type: type,
      date: DateTime(2026, 8, 10),
      walletId: walletId,
      paidByMemberId: paidByMemberId,
      paymentMethod: paymentMethod,
      paymentSourceId: paymentSourceId,
      financialStatus: financialStatus,
      category: 'Outros',
      subcategory: 'Geral',
    );
  }

  TransactionModel recurringTransaction({
    required String id,
    required String walletId,
    required String type,
  }) => TransactionModel(
    id: id,
    description: id,
    value: 100,
    type: type,
    date: DateTime(2026, 8, 10),
    walletId: walletId,
    paidByMemberId: userId,
    paymentMethod: 'pix',
    paymentSourceId: 'financial-wallet',
    financialStatus: 'settled',
    category: 'Outros',
    subcategory: 'Geral',
    isRecurring: true,
    recurringId: 'series-$id',
    recurringFrequency: 'monthly',
    recurringStartDate: DateTime(2026, 8, 10),
  );

  MockFirebaseAuth signedInAuth() {
    return MockFirebaseAuth(mockUser: MockUser(uid: userId), signedIn: true);
  }

  group('operações financeiras idempotentes', () {
    test('settlement executado duas vezes movimenta o saldo uma vez', () async {
      final firestore = FakeFirebaseFirestore();
      final financialWallet = wallet(id: 'financial-wallet');
      final transactionWallet = wallet(id: 'transaction-wallet');
      final obligation = transaction(
        id: 'obligation-1',
        walletId: transactionWallet.id,
      );

      await firestore
          .collection('wallets')
          .doc(financialWallet.id)
          .set(financialWallet.toMap());
      await firestore
          .collection('users')
          .doc(userId)
          .collection('transactions')
          .doc(obligation.id)
          .set(obligation.toMap());

      final repository = TransactionRepository(
        firestore: firestore,
        auth: signedInAuth(),
      );

      await repository.settleFinancialObligation(
        obligation: obligation,
        transactionWallet: transactionWallet,
        financialWallet: financialWallet,
      );
      final secondResult = await repository.settleFinancialObligation(
        obligation: obligation,
        transactionWallet: transactionWallet,
        financialWallet: financialWallet,
      );

      final savedWallet = await firestore
          .collection('wallets')
          .doc(financialWallet.id)
          .get();

      expect(savedWallet.data()!['balance'], 900);
      expect(secondResult.isFinanciallySettled, isTrue);
      final visibleTransactions = await repository.getTransactionsByWallet(
        transactionWallet.id,
        wallet: transactionWallet,
      );
      expect(visibleTransactions, hasLength(1));
      expect(visibleTransactions.single.isFinanciallySettled, isTrue);
      final operation = await firestore
          .collection('financialOperations')
          .doc('${obligation.id}:wallet-impact:v1')
          .get();
      expect(operation.exists, isTrue);
      expect(operation.data()!['sourceId'], financialWallet.id);
      expect(operation.data()!['direction'], 'debit');
      expect(operation.data()!['state'], 'applied');
    });

    test('createFinancialTransactions recebe o contrato esperado e retorna transações', () async {
      final financialWallet = wallet(id: 'financial-wallet');
      final transactionWallet = wallet(id: 'transaction-wallet');
      final item = transaction(
        id: 'immediate-1',
        walletId: transactionWallet.id,
        financialStatus: 'settled',
      ).copyWith(financialSettledAt: DateTime(2026, 8, 10, 12));
      String? calledFunction;
      Map<String, dynamic>? calledPayload;

      final repository = TransactionRepository(
        auth: signedInAuth(),
        financialCallable: (name, payload) async {
          calledFunction = name;
          calledPayload = payload;
          return {'transactions': [item.toMap()]};
        },
      );

      final result = await repository.createTransactionsWithFinancialImpact(
        [item],
        transactionWallet: transactionWallet,
        financialWallet: financialWallet,
      );

      expect(calledFunction, 'createFinancialTransactions');
      expect(calledPayload!['transactionWalletId'], transactionWallet.id);
      expect(calledPayload!['financialWalletId'], financialWallet.id);
      final sentTransactions = calledPayload!['transactions'] as List;
      expect(sentTransactions, hasLength(1));
      final sentTransaction = Map<String, dynamic>.from(sentTransactions.single as Map);
      expect(sentTransaction['id'], item.id);
      expect(sentTransaction['walletId'], transactionWallet.id);
      expect(sentTransaction['createdByUserId'], userId);
      expect(result, hasLength(1));
      expect(result.single.id, item.id);
      expect(result.single.isFinanciallySettled, isTrue);
    });

    test('createFinancialTransactions não chama a Cloud Function com lista vazia', () async {
      var callCount = 0;
      final repository = TransactionRepository(
        auth: signedInAuth(),
        financialCallable: (name, payload) async {
          callCount++;
          return {'transactions': <Map<String, dynamic>>[]};
        },
      );

      final result = await repository.createTransactionsWithFinancialImpact(
        const [],
        transactionWallet: wallet(id: 'transaction-wallet'),
        financialWallet: wallet(id: 'financial-wallet'),
      );

      expect(result, isEmpty);
      expect(callCount, 0);
    });

    test('createFinancialTransactions preserva createdByUserId informado', () async {
      final item = transaction(
        id: 'created-by-partner',
        walletId: 'transaction-wallet',
      ).copyWith(createdByUserId: 'partner-2');
      Map<String, dynamic>? calledPayload;
      final repository = TransactionRepository(
        auth: signedInAuth(),
        financialCallable: (name, payload) async {
          calledPayload = payload;
          return {'transactions': [item.toMap()]};
        },
      );

      await repository.createTransactionsWithFinancialImpact(
        [item],
        transactionWallet: wallet(id: 'transaction-wallet'),
        financialWallet: wallet(id: 'financial-wallet'),
      );

      final sentTransactions = calledPayload!['transactions'] as List;
      final sentTransaction = Map<String, dynamic>.from(sentTransactions.single as Map);
      expect(sentTransaction['createdByUserId'], 'partner-2');
    });

    test('receita recebida aumenta saldo e permanece em Transações', () async {
      final firestore = FakeFirebaseFirestore();
      final financialWallet = wallet(id: 'financial-wallet');
      final transactionWallet = wallet(id: 'transaction-wallet');
      final obligation = transaction(
        id: 'income-1',
        walletId: transactionWallet.id,
        type: 'income',
      );
      await firestore
          .collection('wallets')
          .doc(financialWallet.id)
          .set(financialWallet.toMap());
      await firestore
          .collection('users')
          .doc(userId)
          .collection('transactions')
          .doc(obligation.id)
          .set(obligation.toMap());
      final repository = TransactionRepository(
        firestore: firestore,
        auth: signedInAuth(),
      );
      await repository.settleFinancialObligation(
        obligation: obligation,
        transactionWallet: transactionWallet,
        financialWallet: financialWallet,
      );
      final savedWallet = await firestore
          .collection('wallets')
          .doc(financialWallet.id)
          .get();
      final visibleTransactions = await repository.getTransactionsByWallet(
        transactionWallet.id,
        wallet: transactionWallet,
      );
      expect(savedWallet.data()!['balance'], 1100);
      expect(visibleTransactions.single.isFinanciallySettled, isTrue);
    });

    test(
      'ocorrência recorrente de despesa é materializada uma única vez',
      () async {
        final firestore = FakeFirebaseFirestore();
        final financialWallet = wallet(id: 'financial-wallet');
        final transactionWallet = wallet(id: 'transaction-wallet');
        final template = recurringTransaction(
          id: 'tokita',
          walletId: transactionWallet.id,
          type: 'expense',
        );
        final occurrenceDate = DateTime(2026, 9, 10);
        final occurrenceId = FinancialCalendarEntry.recurringOccurrenceId(
          templateId: template.id,
          occurrenceDate: occurrenceDate,
        );
        await firestore
            .collection('wallets')
            .doc(financialWallet.id)
            .set(financialWallet.toMap());
        await firestore
            .collection('users')
            .doc(userId)
            .collection('transactions')
            .doc(template.id)
            .set(template.toMap());
        final repository = TransactionRepository(
          firestore: firestore,
          auth: signedInAuth(),
        );

        final settled = await repository.settleRecurringOccurrence(
          recurringTemplate: template,
          occurrenceId: occurrenceId,
          occurrenceDate: occurrenceDate,
          transactionWallet: transactionWallet,
          financialWallet: financialWallet,
        );
        await repository.settleRecurringOccurrence(
          recurringTemplate: template,
          occurrenceId: occurrenceId,
          occurrenceDate: occurrenceDate,
          transactionWallet: transactionWallet,
          financialWallet: financialWallet,
        );

        final persisted = await repository.getTransactionsByWallet(
          transactionWallet.id,
          wallet: transactionWallet,
        );
        final savedWallet = await firestore
            .collection('wallets')
            .doc(financialWallet.id)
            .get();
        expect(settled.id, occurrenceId);
        expect(settled.isRecurring, isFalse);
        expect(settled.isFinanciallySettled, isTrue);
        expect(savedWallet.data()!['balance'], 900);
        expect(
          persisted.where((item) => item.id == occurrenceId),
          hasLength(1),
        );
        const calendar = FinancialCalendarService();
        final september = calendar.buildProjection(
          currentBalance: 900,
          transactions: persisted,
          invoices: const [],
          rangeStart: DateTime(2026, 9, 1),
          rangeEnd: DateTime(2026, 9, 30),
          now: DateTime(2026, 9, 10, 15),
        );
        final october = calendar.buildProjection(
          currentBalance: 900,
          transactions: persisted,
          invoices: const [],
          rangeStart: DateTime(2026, 10, 1),
          rangeEnd: DateTime(2026, 10, 31),
          now: DateTime(2026, 10, 1),
        );
        expect(september.entries.where((entry) => entry.isProjected), isEmpty);
        expect(
          october.entries.where((entry) => entry.isProjected),
          hasLength(1),
        );
      },
    );

    test(
      'ocorrência recorrente de receita materializa e credita uma vez',
      () async {
        final firestore = FakeFirebaseFirestore();
        final financialWallet = wallet(id: 'financial-wallet');
        final transactionWallet = wallet(id: 'transaction-wallet');
        final template = recurringTransaction(
          id: 'vale',
          walletId: transactionWallet.id,
          type: 'income',
        );
        final occurrenceDate = DateTime(2026, 9, 10);
        final occurrenceId = FinancialCalendarEntry.recurringOccurrenceId(
          templateId: template.id,
          occurrenceDate: occurrenceDate,
        );
        await firestore
            .collection('wallets')
            .doc(financialWallet.id)
            .set(financialWallet.toMap());
        await firestore
            .collection('users')
            .doc(userId)
            .collection('transactions')
            .doc(template.id)
            .set(template.toMap());
        final repository = TransactionRepository(
          firestore: firestore,
          auth: signedInAuth(),
        );

        await repository.settleRecurringOccurrence(
          recurringTemplate: template,
          occurrenceId: occurrenceId,
          occurrenceDate: occurrenceDate,
          transactionWallet: transactionWallet,
          financialWallet: financialWallet,
        );
        final savedWallet = await firestore
            .collection('wallets')
            .doc(financialWallet.id)
            .get();
        expect(savedWallet.data()!['balance'], 1100);
      },
    );

    test(
      'settlement rejeita carteira persistida que não pertence ao pagador',
      () async {
        final firestore = FakeFirebaseFirestore();
        final selectedWallet = wallet(id: 'other-wallet');
        final transactionWallet = wallet(id: 'transaction-wallet');
        final obligation = transaction(
          id: 'obligation-2',
          walletId: transactionWallet.id,
          paymentSourceId: selectedWallet.id,
        );

        await firestore
            .collection('wallets')
            .doc(selectedWallet.id)
            .set(
              selectedWallet
                  .copyWith(ownerId: 'user-2', memberIds: const ['user-2'])
                  .toMap(),
            );
        await firestore
            .collection('users')
            .doc(userId)
            .collection('transactions')
            .doc(obligation.id)
            .set(obligation.toMap());

        final repository = TransactionRepository(
          firestore: firestore,
          auth: signedInAuth(),
        );

        expect(
          repository.settleFinancialObligation(
            obligation: obligation,
            transactionWallet: transactionWallet,
            financialWallet: selectedWallet,
          ),
          throwsStateError,
        );
      },
    );

    test(
      'compra duplicada mantém uma cobrança e não debita a carteira',
      () async {
        final firestore = FakeFirebaseFirestore();
        final cardWallet = wallet(id: 'card-wallet');
        final card = CreditCardModel(
          id: 'card-1',
          ownerMemberId: userId,
          walletId: cardWallet.id,
          name: 'Cartão',
          creditLimit: 2000,
          closingDay: 20,
          dueDay: 10,
        );
        final purchase = transaction(
          id: 'purchase-1',
          walletId: cardWallet.id,
          value: 120,
          paymentMethod: 'creditCard',
          paymentSourceId: card.id,
          financialStatus: 'invoice',
        );

        await firestore
            .collection('wallets')
            .doc(cardWallet.id)
            .set(cardWallet.toMap());
        await firestore
            .collection('creditCards')
            .doc(card.id)
            .set(card.toMap());

        final repository = CreditCardRepository(
          firestore: firestore,
          auth: signedInAuth(),
        );

        final firstInvoice = await repository.registerPurchase(
          cardId: card.id,
          transactionModel: purchase,
          transactionWallet: cardWallet,
        );
        final secondInvoice = await repository.registerPurchase(
          cardId: card.id,
          transactionModel: purchase,
          transactionWallet: cardWallet,
        );

        final savedWallet = await firestore
            .collection('wallets')
            .doc(cardWallet.id)
            .get();
        final savedCard = await firestore
            .collection('creditCards')
            .doc(card.id)
            .get();
        final charges = await firestore
            .collection('creditCards')
            .doc(card.id)
            .collection('charges')
            .get();

        expect(firstInvoice.total, 120);
        expect(secondInvoice.total, 120);
        expect(savedWallet.data()!['balance'], 1000);
        expect(savedCard.data()!['usedLimit'], 120);
        expect(charges.docs, hasLength(1));
      },
    );

    test('parcelas criam somente as faturas com cobrança vinculada', () async {
      final firestore = FakeFirebaseFirestore();
      final cardWallet = wallet(id: 'card-wallet');
      final card = CreditCardModel(
        id: 'card-1',
        ownerMemberId: userId,
        walletId: cardWallet.id,
        name: 'Cartão',
        creditLimit: 2000,
        closingDay: 20,
        dueDay: 25,
      );
      await firestore
          .collection('wallets')
          .doc(cardWallet.id)
          .set(cardWallet.toMap());
      await firestore.collection('creditCards').doc(card.id).set(card.toMap());

      final repository = CreditCardRepository(
        firestore: firestore,
        auth: signedInAuth(),
      );
      final installments = [
        for (final month in [9, 10, 11])
          transaction(
            id: 'purchase-$month',
            walletId: cardWallet.id,
            value: 10,
            paymentMethod: 'creditCard',
            paymentSourceId: card.id,
            financialStatus: 'invoice',
          ).copyWith(
            date: DateTime(2026, month, 10),
            isInstallment: true,
            installmentCount: 3,
            installmentNumber: month - 8,
            installmentGroupId: 'purchase-30',
          ),
      ];

      for (final installment in installments) {
        await repository.registerPurchase(
          cardId: card.id,
          transactionModel: installment,
          transactionWallet: cardWallet,
        );
      }
      await repository.registerPurchase(
        cardId: card.id,
        transactionModel: transaction(
          id: 'purchase-extra',
          walletId: cardWallet.id,
          value: 20,
          paymentMethod: 'creditCard',
          paymentSourceId: card.id,
          financialStatus: 'invoice',
        ).copyWith(date: DateTime(2026, 9, 10)),
        transactionWallet: cardWallet,
      );

      final invoices = await repository.getInvoices(cardId: card.id);
      final byReference = {
        for (final invoice in invoices) invoice.referenceMonth: invoice.total,
      };

      expect(installments, hasLength(3));
      expect(installments.map((item) => item.value), everyElement(10));
      expect(byReference, {9: 30, 10: 10, 11: 10});
      expect(byReference.containsKey(12), isFalse);
    });

    test('pagamento duplicado de fatura debita a carteira uma vez', () async {
      final firestore = FakeFirebaseFirestore();
      final cardWallet = wallet(id: 'card-wallet');
      final card = CreditCardModel(
        id: 'card-1',
        ownerMemberId: userId,
        walletId: cardWallet.id,
        name: 'Cartão',
        creditLimit: 2000,
        closingDay: 20,
        dueDay: 10,
      );
      final purchase = transaction(
        id: 'purchase-1',
        walletId: cardWallet.id,
        value: 120,
        paymentMethod: 'creditCard',
        paymentSourceId: card.id,
        financialStatus: 'invoice',
      );

      await firestore
          .collection('wallets')
          .doc(cardWallet.id)
          .set(cardWallet.toMap());
      await firestore.collection('creditCards').doc(card.id).set(card.toMap());

      final repository = CreditCardRepository(
        firestore: firestore,
        auth: signedInAuth(),
      );
      final invoice = await repository.registerPurchase(
        cardId: card.id,
        transactionModel: purchase,
        transactionWallet: cardWallet,
      );

      await repository.payInvoice(
        cardId: card.id,
        invoiceId: invoice.id,
        paidAt: DateTime(2026, 8, 15),
      );
      final secondResult = await repository.payInvoice(
        cardId: card.id,
        invoiceId: invoice.id,
        paidAt: DateTime(2026, 8, 16),
      );

      final savedWallet = await firestore
          .collection('wallets')
          .doc(cardWallet.id)
          .get();
      final savedCard = await firestore
          .collection('creditCards')
          .doc(card.id)
          .get();
      final transactions = await firestore
          .collection('users')
          .doc(userId)
          .collection('transactions')
          .get();

      expect(savedWallet.data()!['balance'], 880);
      expect(savedCard.data()!['usedLimit'], 0);
      expect(secondResult.isPaid, isTrue);
      expect(transactions.docs, hasLength(1));
    });

    test('aporte duplicado usa operationId e debita uma vez', () async {
      final firestore = FakeFirebaseFirestore();
      final sourceWallet = wallet(id: 'goal-wallet');
      final goal = SavingsGoal(
        id: 'goal-1',
        name: 'Reserva',
        targetAmount: 1000,
        walletId: 'context-wallet',
        createdByUserId: userId,
        memberIds: const [userId],
        createdAt: DateTime(2026, 8, 1),
        updatedAt: DateTime(2026, 8, 1),
      );

      await firestore
          .collection('wallets')
          .doc(sourceWallet.id)
          .set(sourceWallet.toMap());
      await firestore
          .collection('savingsGoals')
          .doc(goal.id)
          .set(SavingsGoalModel.toMap(goal));

      final repository = SavingsGoalRepository(
        firestore: firestore,
        auth: signedInAuth(),
      );

      await repository.contribute(
        goalId: goal.id,
        sourceWallet: sourceWallet,
        amount: 200,
        operationId: 'contribution-1',
      );
      final secondResult = await repository.contribute(
        goalId: goal.id,
        sourceWallet: sourceWallet,
        amount: 200,
        operationId: 'contribution-1',
      );

      final savedWallet = await firestore
          .collection('wallets')
          .doc(sourceWallet.id)
          .get();
      final movements = await firestore
          .collection('savingsGoals')
          .doc(goal.id)
          .collection('movements')
          .get();

      expect(savedWallet.data()!['balance'], 800);
      expect(secondResult.savedAmount, 200);
      expect(movements.docs, hasLength(1));
    });

    test('retirada duplicada usa operationId e credita uma vez', () async {
      final firestore = FakeFirebaseFirestore();
      final destinationWallet = wallet(id: 'goal-wallet', balance: 800);
      final goal = SavingsGoal(
        id: 'goal-1',
        name: 'Reserva',
        targetAmount: 1000,
        savedAmount: 500,
        walletId: 'context-wallet',
        createdByUserId: userId,
        memberIds: const [userId],
        createdAt: DateTime(2026, 8, 1),
        updatedAt: DateTime(2026, 8, 1),
      );

      await firestore
          .collection('wallets')
          .doc(destinationWallet.id)
          .set(destinationWallet.toMap());
      await firestore
          .collection('savingsGoals')
          .doc(goal.id)
          .set(SavingsGoalModel.toMap(goal));

      final repository = SavingsGoalRepository(
        firestore: firestore,
        auth: signedInAuth(),
      );

      await repository.withdraw(
        goalId: goal.id,
        destinationWallet: destinationWallet,
        amount: 100,
        operationId: 'withdrawal-1',
      );
      final secondResult = await repository.withdraw(
        goalId: goal.id,
        destinationWallet: destinationWallet,
        amount: 100,
        operationId: 'withdrawal-1',
      );

      final savedWallet = await firestore
          .collection('wallets')
          .doc(destinationWallet.id)
          .get();

      expect(savedWallet.data()!['balance'], 900);
      expect(secondResult.savedAmount, 400);
    });

    test('aporte com saldo insuficiente não movimenta valores', () async {
      final firestore = FakeFirebaseFirestore();
      final sourceWallet = wallet(id: 'goal-wallet', balance: 50);
      final goal = SavingsGoal(
        id: 'goal-1',
        name: 'Reserva',
        targetAmount: 1000,
        walletId: 'context-wallet',
        createdByUserId: userId,
        memberIds: const [userId],
        createdAt: DateTime(2026, 8, 1),
        updatedAt: DateTime(2026, 8, 1),
      );

      await firestore
          .collection('wallets')
          .doc(sourceWallet.id)
          .set(sourceWallet.toMap());
      await firestore
          .collection('savingsGoals')
          .doc(goal.id)
          .set(SavingsGoalModel.toMap(goal));

      final repository = SavingsGoalRepository(
        firestore: firestore,
        auth: signedInAuth(),
      );

      expect(
        repository.contribute(
          goalId: goal.id,
          sourceWallet: sourceWallet,
          amount: 100,
          operationId: 'contribution-1',
        ),
        throwsStateError,
      );

      final savedWallet = await firestore
          .collection('wallets')
          .doc(sourceWallet.id)
          .get();
      final savedGoal = await firestore
          .collection('savingsGoals')
          .doc(goal.id)
          .get();

      expect(savedWallet.data()!['balance'], 50);
      expect(savedGoal.data()!['savedAmount'], 0);
    });

    test('membro não responsável não retira de meta compartilhada', () async {
      final firestore = FakeFirebaseFirestore();
      final destinationWallet = wallet(id: 'goal-wallet');
      final goal = SavingsGoal(
        id: 'shared-goal',
        name: 'Viagem',
        targetAmount: 1000,
        savedAmount: 300,
        walletId: 'context-wallet',
        createdByUserId: 'user-2',
        memberIds: const [userId, 'user-2'],
        createdAt: DateTime(2026, 8, 1),
        updatedAt: DateTime(2026, 8, 1),
      );

      await firestore
          .collection('wallets')
          .doc(destinationWallet.id)
          .set(destinationWallet.toMap());
      await firestore
          .collection('savingsGoals')
          .doc(goal.id)
          .set(SavingsGoalModel.toMap(goal));

      final repository = SavingsGoalRepository(
        firestore: firestore,
        auth: signedInAuth(),
      );

      expect(
        repository.withdraw(
          goalId: goal.id,
          destinationWallet: destinationWallet,
          amount: 100,
          operationId: 'unauthorized-withdrawal',
        ),
        throwsStateError,
      );

      final savedWallet = await firestore
          .collection('wallets')
          .doc(destinationWallet.id)
          .get();
      final savedGoal = await firestore
          .collection('savingsGoals')
          .doc(goal.id)
          .get();

      expect(savedWallet.data()!['balance'], 1000);
      expect(savedGoal.data()!['savedAmount'], 300);
    });

    test(
      'controller sincroniza carteira com saldo persistido após aporte',
      () async {
        final firestore = FakeFirebaseFirestore();
        final staleWallet = wallet(id: 'goal-wallet', balance: 1000);
        final persistedWallet = staleWallet.copyWith(balance: 700);
        final goal = SavingsGoal(
          id: 'goal-to-sync',
          name: 'Reserva',
          targetAmount: 1000,
          walletId: 'context-wallet',
          createdByUserId: userId,
          memberIds: const [userId],
          createdAt: DateTime(2026, 8, 1),
          updatedAt: DateTime(2026, 8, 1),
        );

        await firestore
            .collection('wallets')
            .doc(persistedWallet.id)
            .set(persistedWallet.toMap());
        await firestore
            .collection('savingsGoals')
            .doc(goal.id)
            .set(SavingsGoalModel.toMap(goal));

        final controller = SavingsGoalsController(
          contextWallet: wallet(id: 'context-wallet'),
          financialWallets: [staleWallet],
          currentUserId: userId,
          repository: SavingsGoalRepository(
            firestore: firestore,
            auth: signedInAuth(),
          ),
        );
        controller.goals = [goal];

        final updatedGoal = await controller.contribute(
          goal: goal,
          sourceWallet: staleWallet,
          amount: 100,
        );

        expect(updatedGoal?.savedAmount, 100);
        expect(controller.financialWallets.single.balance, 600);
        controller.dispose();
      },
    );

    test('edição usa saldo persistido e não reduz alvo abaixo dele', () async {
      final firestore = FakeFirebaseFirestore();
      final goal = SavingsGoal(
        id: 'funded-goal',
        name: 'Reserva',
        targetAmount: 1000,
        savedAmount: 600,
        walletId: 'context-wallet',
        createdByUserId: userId,
        memberIds: const [userId],
        createdAt: DateTime(2026, 8, 1),
        updatedAt: DateTime(2026, 8, 1),
      );

      await firestore
          .collection('savingsGoals')
          .doc(goal.id)
          .set(SavingsGoalModel.toMap(goal));

      final repository = SavingsGoalRepository(
        firestore: firestore,
        auth: signedInAuth(),
      );

      expect(
        repository.update(
          goalId: goal.id,
          name: 'Reserva atualizada',
          targetAmount: 500,
        ),
        throwsStateError,
      );

      final persisted = await firestore
          .collection('savingsGoals')
          .doc(goal.id)
          .get();
      expect(persisted.data()!['targetAmount'], 1000);
      expect(persisted.data()!['savedAmount'], 600);
    });

    test('somente responsável pode editar meta compartilhada', () async {
      final firestore = FakeFirebaseFirestore();
      final goal = SavingsGoal(
        id: 'shared-goal',
        name: 'Viagem',
        targetAmount: 1000,
        walletId: 'context-wallet',
        createdByUserId: 'user-2',
        memberIds: const [userId, 'user-2'],
        createdAt: DateTime(2026, 8, 1),
        updatedAt: DateTime(2026, 8, 1),
      );

      await firestore
          .collection('savingsGoals')
          .doc(goal.id)
          .set(SavingsGoalModel.toMap(goal));

      final repository = SavingsGoalRepository(
        firestore: firestore,
        auth: signedInAuth(),
      );

      expect(
        repository.update(
          goalId: goal.id,
          name: 'Novo nome',
          targetAmount: 1200,
        ),
        throwsStateError,
      );
    });

    test('arquivamento vazio é idempotente', () async {
      final firestore = FakeFirebaseFirestore();
      final goal = SavingsGoal(
        id: 'goal-to-archive',
        name: 'Meta vazia',
        targetAmount: 500,
        walletId: 'context-wallet',
        createdByUserId: userId,
        memberIds: const [userId],
        createdAt: DateTime(2026, 8, 1),
        updatedAt: DateTime(2026, 8, 1),
      );

      await firestore
          .collection('savingsGoals')
          .doc(goal.id)
          .set(SavingsGoalModel.toMap(goal));

      final repository = SavingsGoalRepository(
        firestore: firestore,
        auth: signedInAuth(),
      );

      await repository.archive(goalId: goal.id);
      final secondResult = await repository.archive(goalId: goal.id);

      expect(secondResult.isArchived, isTrue);
    });

    test('meta com dinheiro reservado não pode ser arquivada', () async {
      final firestore = FakeFirebaseFirestore();
      final goal = SavingsGoal(
        id: 'funded-goal',
        name: 'Meta com saldo',
        targetAmount: 500,
        savedAmount: 100,
        walletId: 'context-wallet',
        createdByUserId: userId,
        memberIds: const [userId],
        createdAt: DateTime(2026, 8, 1),
        updatedAt: DateTime(2026, 8, 1),
      );

      await firestore
          .collection('savingsGoals')
          .doc(goal.id)
          .set(SavingsGoalModel.toMap(goal));

      final repository = SavingsGoalRepository(
        firestore: firestore,
        auth: signedInAuth(),
      );

      expect(repository.archive(goalId: goal.id), throwsStateError);

      final persisted = await firestore
          .collection('savingsGoals')
          .doc(goal.id)
          .get();

      expect(persisted.data()!['status'], 'active');
      expect(persisted.data()!['savedAmount'], 100);
    });

    test('histórico de meta é ordenado do mais recente', () async {
      final firestore = FakeFirebaseFirestore();
      final goal = SavingsGoal(
        id: 'goal-history',
        name: 'Viagem',
        targetAmount: 1000,
        savedAmount: 150,
        walletId: 'context-wallet',
        createdByUserId: userId,
        memberIds: const [userId, 'user-2'],
        createdAt: DateTime(2026, 8, 1),
        updatedAt: DateTime(2026, 8, 20),
      );

      final goalReference = firestore.collection('savingsGoals').doc(goal.id);
      await goalReference.set(SavingsGoalModel.toMap(goal));
      await goalReference.collection('movements').doc('older').set({
        'id': 'older',
        'goalId': goal.id,
        'walletId': 'wallet-1',
        'type': 'contribution',
        'amount': 200,
        'createdByUserId': userId,
        'occurredAt': DateTime(2026, 8, 10).toIso8601String(),
      });
      await goalReference.collection('movements').doc('newer').set({
        'id': 'newer',
        'goalId': goal.id,
        'walletId': 'wallet-2',
        'type': 'withdrawal',
        'amount': 50,
        'createdByUserId': 'user-2',
        'occurredAt': DateTime(2026, 8, 20).toIso8601String(),
      });

      final repository = SavingsGoalRepository(
        firestore: firestore,
        auth: signedInAuth(),
      );
      final movements = await repository.getMovements(goalId: goal.id);

      expect(movements, hasLength(2));
      expect(movements.first.id, 'newer');
      expect(movements.first.isWithdrawal, isTrue);
      expect(movements.last.id, 'older');
      expect(movements.last.isContribution, isTrue);
    });

    test('histórico de meta respeita os membros persistidos', () async {
      final firestore = FakeFirebaseFirestore();
      final goal = SavingsGoal(
        id: 'private-goal',
        name: 'Meta privada',
        targetAmount: 1000,
        walletId: 'context-wallet',
        createdByUserId: 'user-2',
        memberIds: const ['user-2'],
        createdAt: DateTime(2026, 8, 1),
        updatedAt: DateTime(2026, 8, 1),
      );

      await firestore
          .collection('savingsGoals')
          .doc(goal.id)
          .set(SavingsGoalModel.toMap(goal));

      final repository = SavingsGoalRepository(
        firestore: firestore,
        auth: signedInAuth(),
      );

      expect(repository.getMovements(goalId: goal.id), throwsStateError);
    });
  });
}
