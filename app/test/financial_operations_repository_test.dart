import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:app/features/goals/data/models/savings_goal_model.dart';
import 'package:app/features/goals/data/repositories/savings_goal_repository.dart';
import 'package:app/features/goals/domain/models/savings_goal.dart';
import 'package:app/features/home/data/models/credit_card_invoice_model.dart';
import 'package:app/features/home/data/models/credit_card_model.dart';
import 'package:app/features/home/data/models/wallet_model.dart';
import 'package:app/features/home/data/repositories/credit_card_repository.dart';
import 'package:app/features/transactions/data/models/transaction_model.dart';
import 'package:app/features/transactions/data/repositories/transaction_repository.dart';

void main() {
  const userId = 'user-1';
  final firestore = FakeFirebaseFirestore();

  MockFirebaseAuth signedInAuth() =>
      MockFirebaseAuth(mockUser: MockUser(uid: userId), signedIn: true);

  WalletModel wallet({required String id, double balance = 1000}) => WalletModel(
    id: id,
    name: id,
    balance: balance,
    ownerId: userId,
    memberIds: const [userId],
    createdAt: DateTime(2026, 8, 1),
    updatedAt: DateTime(2026, 8, 1),
  );

  TransactionModel transaction({
    required String id,
    required String walletId,
    double value = 100,
    String type = 'expense',
    String paymentMethod = 'pix',
    String paymentSourceId = 'financial-wallet',
    String financialStatus = 'pending',
  }) => TransactionModel(
    id: id,
    description: id,
    value: value,
    type: type,
    date: DateTime(2026, 8, 10),
    walletId: walletId,
    paidByMemberId: userId,
    paymentMethod: paymentMethod,
    paymentSourceId: paymentSourceId,
    financialStatus: financialStatus,
    category: 'Outros',
    subcategory: 'Geral',
  );

  CreditCardInvoiceModel invoice({
    String status = CreditCardInvoiceModel.openStatus,
    DateTime? paidAt,
  }) => CreditCardInvoiceModel(
    id: '2026-08',
    cardId: 'card-1',
    ownerMemberId: userId,
    referenceYear: 2026,
    referenceMonth: 8,
    closingDate: DateTime(2026, 8, 20),
    dueDate: DateTime(2026, 9, 10),
    total: 120,
    status: status,
    paidAt: paidAt,
    paymentWalletId: status == CreditCardInvoiceModel.paidStatus
        ? 'financial-wallet'
        : null,
    createdAt: DateTime(2026, 8, 1),
    updatedAt: paidAt ?? DateTime(2026, 8, 1),
  );

  group('contratos das operações financeiras', () {
    test('createFinancialTransactions envia carteiras e transações', () async {
      final item = transaction(
        id: 'immediate-1',
        walletId: 'transaction-wallet',
        financialStatus: 'settled',
      ).copyWith(financialSettledAt: DateTime(2026, 8, 10, 12));
      String? functionName;
      Map<String, dynamic>? payload;
      final repository = TransactionRepository(
        firestore: firestore,
        auth: signedInAuth(),
        financialCallable: (name, data) async {
          functionName = name;
          payload = data;
          return {'transactions': [item.toMap()]};
        },
      );

      final result = await repository.createTransactionsWithFinancialImpact(
        [item],
        transactionWallet: wallet(id: 'transaction-wallet'),
        financialWallet: wallet(id: 'financial-wallet'),
      );

      expect(functionName, 'createFinancialTransactions');
      expect(payload!['transactionWalletId'], 'transaction-wallet');
      expect(payload!['financialWalletId'], 'financial-wallet');
      expect((payload!['transactions'] as List).single['createdByUserId'], userId);
      expect(result.single.id, item.id);
      expect(result.single.isFinanciallySettled, isTrue);
    });

    test('createFinancialTransactions ignora lista vazia sem chamar backend', () async {
      var calls = 0;
      final repository = TransactionRepository(
        firestore: firestore,
        auth: signedInAuth(),
        financialCallable: (name, payload) async {
          calls++;
          return {'transactions': <Map<String, dynamic>>[]};
        },
      );

      final result = await repository.createTransactionsWithFinancialImpact(
        const [],
        transactionWallet: wallet(id: 'transaction-wallet'),
        financialWallet: wallet(id: 'financial-wallet'),
      );

      expect(result, isEmpty);
      expect(calls, 0);
    });

    test('settleFinancialObligation envia IDs e data efetiva', () async {
      final obligation = transaction(
        id: 'obligation-1',
        walletId: 'transaction-wallet',
      );
      final settled = obligation.copyWith(
        financialStatus: 'settled',
        financialSettledAt: DateTime(2026, 8, 10, 12),
      );
      Map<String, dynamic>? payload;
      final repository = TransactionRepository(
        firestore: firestore,
        auth: signedInAuth(),
        financialCallable: (name, data) async {
          expect(name, 'settleFinancialObligation');
          payload = data;
          return {'transaction': settled.toMap()};
        },
      );

      final result = await repository.settleFinancialObligation(
        obligation: obligation,
        transactionWallet: wallet(id: 'transaction-wallet'),
        financialWallet: wallet(id: 'financial-wallet'),
        settledAt: DateTime(2026, 8, 10, 12),
      );

      expect(payload!['transactionId'], obligation.id);
      expect(payload!['transactionWalletId'], 'transaction-wallet');
      expect(payload!['financialWalletId'], 'financial-wallet');
      expect(payload!['settledAt'], '2026-08-10T12:00:00.000');
      expect(result.isFinanciallySettled, isTrue);
    });

    test('settleRecurringOccurrence envia chave determinística e data', () async {
      final template = transaction(
        id: 'series-1',
        walletId: 'transaction-wallet',
        financialStatus: 'settled',
      ).copyWith(
        isRecurring: true,
        recurringId: 'series-1',
        recurringFrequency: 'monthly',
        recurringStartDate: DateTime(2026, 8, 10),
      );
      const occurrenceId = 'series-1_2026-09-10';
      final occurrenceDate = DateTime(2026, 9, 10);
      Map<String, dynamic>? payload;
      final repository = TransactionRepository(
        firestore: firestore,
        auth: signedInAuth(),
        financialCallable: (name, data) async {
          expect(name, 'settleRecurringOccurrence');
          payload = data;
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

      expect(payload!['occurrenceId'], occurrenceId);
      expect(payload!['occurrenceDate'], occurrenceDate.toIso8601String());
      expect(payload!['recurringTemplateId'], template.id);
      expect(result.id, occurrenceId);
    });

    test('registerCreditCardPurchase envia compra vinculada ao cartão', () async {
      final card = CreditCardModel(
        id: 'card-1',
        ownerMemberId: userId,
        walletId: 'transaction-wallet',
        name: 'Cartão',
        creditLimit: 2000,
        closingDay: 20,
        dueDay: 10,
      );
      final purchase = transaction(
        id: 'purchase-1',
        walletId: 'transaction-wallet',
        value: 120,
        paymentMethod: 'creditCard',
        paymentSourceId: card.id,
        financialStatus: 'invoice',
      );
      Map<String, dynamic>? payload;
      final repository = CreditCardRepository(
        firestore: firestore,
        auth: signedInAuth(),
        callable: (name, data) async {
          expect(name, 'registerCreditCardPurchase');
          payload = data;
          return {'invoice': invoice().toMap()};
        },
      );

      final result = await repository.registerPurchase(
        cardId: card.id,
        transactionModel: purchase,
        transactionWallet: wallet(id: 'transaction-wallet'),
      );

      expect(payload!['cardId'], card.id);
      expect(payload!['transactionWalletId'], 'transaction-wallet');
      expect((payload!['transaction'] as Map)['id'], purchase.id);
      expect(result.total, 120);
    });

    test('payCreditCardInvoice envia cartão, fatura e pagamento', () async {
      final paidAt = DateTime(2026, 8, 15, 9);
      Map<String, dynamic>? payload;
      final repository = CreditCardRepository(
        firestore: firestore,
        auth: signedInAuth(),
        callable: (name, data) async {
          expect(name, 'payCreditCardInvoice');
          payload = data;
          return {
            'invoice': invoice(
              status: CreditCardInvoiceModel.paidStatus,
              paidAt: paidAt,
            ).toMap(),
          };
        },
      );

      final result = await repository.payInvoice(
        cardId: ' card-1 ',
        invoiceId: ' 2026-08 ',
        walletId: ' financial-wallet ',
        paidAt: paidAt,
      );

      expect(payload!['cardId'], 'card-1');
      expect(payload!['invoiceId'], '2026-08');
      expect(payload!['walletId'], 'financial-wallet');
      expect(payload!['paidAt'], paidAt.toIso8601String());
      expect(result.isPaid, isTrue);
    });

    test('moveSavingsGoalMoney envia operationId e interpreta a meta retornada', () async {
      final goal = SavingsGoal(
        id: 'goal-1',
        name: 'Reserva',
        targetAmount: 1000,
        savedAmount: 200,
        walletId: 'context-wallet',
        createdByUserId: userId,
        memberIds: const [userId],
        createdAt: DateTime(2026, 8, 1),
        updatedAt: DateTime(2026, 8, 10),
      );
      Map<String, dynamic>? payload;
      final repository = SavingsGoalRepository(
        firestore: firestore,
        auth: signedInAuth(),
        callable: (name, data) async {
          expect(name, 'moveSavingsGoalMoney');
          payload = data;
          return {'goal': SavingsGoalModel.toMap(goal)};
        },
      );

      final result = await repository.contribute(
        goalId: goal.id,
        sourceWallet: wallet(id: 'financial-wallet'),
        amount: 200,
        operationId: ' contribution-1 ',
        occurredAt: DateTime(2026, 8, 10),
      );

      expect(payload!['goalId'], goal.id);
      expect(payload!['walletId'], 'financial-wallet');
      expect(payload!['amount'], 200);
      expect(payload!['operationId'], 'contribution-1');
      expect(payload!['movementType'], 'contribution');
      expect(payload!['occurredAt'], '2026-08-10T00:00:00.000');
      expect(result.savedAmount, 200);
    });

    test('moveSavingsGoalMoney identifica retirada como withdrawal', () async {
      final goal = SavingsGoal(
        id: 'goal-1',
        name: 'Reserva',
        targetAmount: 1000,
        savedAmount: 400,
        walletId: 'context-wallet',
        createdByUserId: userId,
        memberIds: const [userId],
        createdAt: DateTime(2026, 8, 1),
        updatedAt: DateTime(2026, 8, 10),
      );
      Map<String, dynamic>? payload;
      final repository = SavingsGoalRepository(
        firestore: firestore,
        auth: signedInAuth(),
        callable: (name, data) async {
          expect(name, 'moveSavingsGoalMoney');
          payload = data;
          return {'goal': SavingsGoalModel.toMap(goal)};
        },
      );

      await repository.withdraw(
        goalId: goal.id,
        destinationWallet: wallet(id: 'financial-wallet'),
        amount: 100,
        operationId: 'withdrawal-1',
      );

      expect(payload!['operationId'], 'withdrawal-1');
      expect(payload!['movementType'], 'withdrawal');
    });
  });
}
