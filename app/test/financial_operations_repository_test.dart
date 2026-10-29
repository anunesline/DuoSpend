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

    test('settleFinancialObligation envia IDs e interpreta a transação retornada', () async {
      final obligation = transaction(
        id: 'obligation-1',
        walletId: 'transaction-wallet',
      );
      final settled = obligation.copyWith(
        financialStatus: 'settled',
        financialSettledAt: DateTime(2026, 8, 10, 12),
      );
      String? calledFunction;
      Map<String, dynamic>? calledPayload;
      final repository = TransactionRepository(
        auth: signedInAuth(),
        financialCallable: (name, payload) async {
          calledFunction = name;
          calledPayload = payload;
          return {'transaction': settled.toMap(), 'idempotent': false};
        },
      );

      final result = await repository.settleFinancialObligation(
        obligation: obligation,
        transactionWallet: wallet(id: 'transaction-wallet'),
        financialWallet: wallet(id: 'financial-wallet'),
        settledAt: DateTime(2026, 8, 10, 12),
      );

      expect(calledFunction, 'settleFinancialObligation');
      expect(calledPayload!['transactionId'], obligation.id);
      expect(calledPayload!['transactionWalletId'], 'transaction-wallet');
      expect(calledPayload!['financialWalletId'], 'financial-wallet');
      expect(calledPayload!['settledAt'], '2026-08-10T12:00:00.000');
      expect(result.id, obligation.id);
      expect(result.isFinanciallySettled, isTrue);
    });

    test('settleRecurringOccurrence envia a chave determinística e a data', () async {
      final template = recurringTransaction(
        id: 'series-1',
        walletId: 'transaction-wallet',
        type: 'expense',
      );
      const occurrenceId = 'series-1_2026-09-10';
      final occurrenceDate = DateTime(2026, 9, 10);
      Map<String, dynamic>? calledPayload;
      final repository = TransactionRepository(
        auth: signedInAuth(),
        financialCallable: (name, payload) async {
          expect(name, 'settleRecurringOccurrence');
          calledPayload = payload;
          return {'transaction': template.copyWith(id: occurrenceId).toMap()};
        },
      );

      final result = await repository.settleRecurringOccurrence(
        recurringTemplate: template,
        occurrenceId: ' $occurrenceId ',
        occurrenceDate: occurrenceDate,
        transactionWallet: wallet(id: 'transaction-wallet'),
        financialWallet: wallet(id: 'financial-wallet'),
      );

      expect(calledPayload!['occurrenceId'], occurrenceId);
      expect(calledPayload!['occurrenceDate'], occurrenceDate.toIso8601String());
      expect(calledPayload!['recurringTemplateId'], template.id);
      expect(calledPayload!['transactionWalletId'], 'transaction-wallet');
      expect(calledPayload!['financialWalletId'], 'financial-wallet');
      expect(result.id, occurrenceId);
    });

    test('reverseSettledTransaction envia somente a referência da transação', () async {
      final original = transaction(
        id: 'settled-1',
        walletId: 'transaction-wallet',
        financialStatus: 'settled',
      );
      Map<String, dynamic>? calledPayload;
      final repository = TransactionRepository(
        auth: signedInAuth(),
        financialCallable: (name, payload) async {
          expect(name, 'reverseSettledTransaction');
          calledPayload = payload;
          return {'transaction': original.toMap(), 'idempotent': false};
        },
      );

      final result = await repository.reverseSettledTransaction(
        transaction: original,
        transactionWallet: wallet(id: 'transaction-wallet'),
      );

      expect(calledPayload, {
        'transactionId': original.id,
        'transactionWalletId': 'transaction-wallet',
      });
      expect(result.id, original.id);
    });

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
