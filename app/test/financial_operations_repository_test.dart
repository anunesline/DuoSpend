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
import 'package:app/features/home/data/repositories/invoice_command_store.dart';
import 'package:app/features/transactions/data/models/transaction_model.dart';
import 'package:app/features/transactions/data/repositories/transaction_repository.dart';
import 'package:app/features/transactions/domain/purchase/models/purchase_model.dart';
import 'support/fake_goal_listing.dart';

class _MemoryInvoiceCommandStore implements InvoiceCommandStore {
  final List<PendingInvoiceCommand> commands = [];

  @override
  Future<PendingInvoiceCommand?> findUnresolved({
    required String uid,
    required String walletId,
    required String operation,
  }) async => commands.where((item) => item.uid == uid &&
      item.walletId == walletId && item.operation == operation).firstOrNull;

  @override
  Future<PendingInvoiceCommand?> find({
    required String operation,
    required String entityId,
    required String payloadFingerprint,
  }) async => commands
      .where(
        (item) =>
            item.operation == operation &&
            item.entityId == entityId &&
            item.payloadFingerprint == payloadFingerprint,
      )
      .firstOrNull;

  @override
  Future<void> remove(String commandId) async {
    commands.removeWhere((item) => item.commandId == commandId);
  }

  @override
  Future<void> save(PendingInvoiceCommand command) async {
    commands.add(command);
  }
}

void main() {
  const userId = 'user-1';
  final firestore = FakeFirebaseFirestore();

  MockFirebaseAuth signedInAuth() =>
      MockFirebaseAuth(mockUser: MockUser(uid: userId), signedIn: true);

  WalletModel wallet({required String id, double balance = 1000}) =>
      WalletModel(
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
          return {
            'transactions': [item.toMap()],
          };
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
      expect(
        (payload!['transactions'] as List).single['createdByUserId'],
        userId,
      );
      expect(result.single.id, item.id);
      expect(result.single.isFinanciallySettled, isTrue);
    });

    test(
      'createFinancialTransactions ignora lista vazia sem chamar backend',
      () async {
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
      },
    );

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

    test(
      'settleRecurringOccurrence envia chave determinística e data',
      () async {
        final template =
            transaction(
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
      },
    );

    test(
      'registerCreditCardPurchase envia compra vinculada ao cartão',
      () async {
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
          invoiceCommandStore: _MemoryInvoiceCommandStore(),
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
        expect(payload!.containsKey('receipt'), isFalse);

        final receipt = PurchaseModel(
          id: 'receipt-independent-id', userId: userId, walletId: 'transaction-wallet',
          scopeId: 'user:$userId', merchantName: 'Loja', financialCategory: 'Mercado',
          financialSubcategory: 'Outros', items: const [], subtotal: 120, discount: 0,
          total: 120, purchaseDate: purchase.date, createdAt: purchase.date, updatedAt: purchase.date,
        );
        await repository.registerPurchase(
          cardId: card.id,
          transactionModel: purchase,
          transactionWallet: wallet(id: 'transaction-wallet'),
          receipt: receipt,
        );
        expect(payload!['receipt'], receipt.toMap());
        expect((await firestore.collection('users').doc(userId).collection('purchases').get()).docs, isEmpty);
      },
    );

    test('payCreditCardInvoice envia cartão, fatura e pagamento', () async {
      final paidAt = DateTime(2026, 8, 15, 9);
      Map<String, dynamic>? payload;
      final repository = CreditCardRepository(
        firestore: firestore,
        auth: signedInAuth(),
        invoiceCommandStore: _MemoryInvoiceCommandStore(),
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
        expectedRevision: 2,
        walletId: ' financial-wallet ',
      );

      expect(payload!['cardId'], 'card-1');
      expect(payload!['invoiceId'], '2026-08');
      expect(payload!['walletId'], 'financial-wallet');
      expect(payload!['expectedRevision'], 2);
      expect(payload!['commandId'], isNotEmpty);
      expect(result.isPaid, isTrue);
    });

    test(
      'moveSavingsGoalMoney envia operationId e interpreta a meta retornada',
      () async {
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
      },
    );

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

  group('operações locais de metas', () {
    SavingsGoal goal({
      String id = 'goal-1',
      String ownerId = userId,
      List<String> members = const [userId],
      double savedAmount = 0,
    }) => SavingsGoal(
      id: id,
      name: 'Reserva',
      targetAmount: 1000,
      savedAmount: savedAmount,
      walletId: 'context-wallet',
      createdByUserId: ownerId,
      memberIds: members,
      createdAt: DateTime(2026, 8, 1),
      updatedAt: DateTime(2026, 8, 10),
    );

    test(
      'edição não permite reduzir alvo abaixo do saldo persistido',
      () async {
        final localFirestore = FakeFirebaseFirestore();
        final persistedGoal = goal(savedAmount: 600);
        await localFirestore
            .collection('savingsGoals')
            .doc(persistedGoal.id)
            .set(SavingsGoalModel.toMap(persistedGoal));
        final repository = fakeGoalListingRepository(
          firestore: localFirestore,
          auth: signedInAuth(),
        );

        expect(
          repository.update(
            goalId: persistedGoal.id,
            name: 'Reserva atualizada',
            targetAmount: 500,
          ),
          throwsStateError,
        );
        final saved = await localFirestore
            .collection('savingsGoals')
            .doc(persistedGoal.id)
            .get();
        expect(saved.data()!['targetAmount'], 1000);
        expect(saved.data()!['savedAmount'], 600);
      },
    );

    test('somente responsável pode editar meta compartilhada', () async {
      final localFirestore = FakeFirebaseFirestore();
      final sharedGoal = goal(
        ownerId: 'user-2',
        members: const [userId, 'user-2'],
      );
      await localFirestore
          .collection('savingsGoals')
          .doc(sharedGoal.id)
          .set(SavingsGoalModel.toMap(sharedGoal));
      final repository = fakeGoalListingRepository(
        firestore: localFirestore,
        auth: signedInAuth(),
      );

      expect(
        repository.update(
          goalId: sharedGoal.id,
          name: 'Novo nome',
          targetAmount: 1200,
        ),
        throwsStateError,
      );
    });

    test('arquivamento vazio é idempotente', () async {
      final localFirestore = FakeFirebaseFirestore();
      final emptyGoal = goal(id: 'empty-goal');
      await localFirestore
          .collection('savingsGoals')
          .doc(emptyGoal.id)
          .set(SavingsGoalModel.toMap(emptyGoal));
      final repository = fakeGoalListingRepository(
        firestore: localFirestore,
        auth: signedInAuth(),
      );

      await repository.archive(goalId: emptyGoal.id);
      final archivedAgain = await repository.archive(goalId: emptyGoal.id);
      expect(archivedAgain.isArchived, isTrue);
    });

    test('meta com valor reservado não pode ser arquivada', () async {
      final localFirestore = FakeFirebaseFirestore();
      final fundedGoal = goal(id: 'funded-goal', savedAmount: 100);
      await localFirestore
          .collection('savingsGoals')
          .doc(fundedGoal.id)
          .set(SavingsGoalModel.toMap(fundedGoal));
      final repository = fakeGoalListingRepository(
        firestore: localFirestore,
        auth: signedInAuth(),
      );

      expect(repository.archive(goalId: fundedGoal.id), throwsStateError);
      final saved = await localFirestore
          .collection('savingsGoals')
          .doc(fundedGoal.id)
          .get();
      expect(saved.data()!['status'], 'active');
      expect(saved.data()!['savedAmount'], 100);
    });

    test('histórico de meta é ordenado do mais recente', () async {
      final localFirestore = FakeFirebaseFirestore();
      final historyGoal = goal(
        id: 'history-goal',
        ownerId: userId,
        members: const [userId, 'user-2'],
        savedAmount: 150,
      );
      final ref = localFirestore.collection('savingsGoals').doc(historyGoal.id);
      await ref.set(SavingsGoalModel.toMap(historyGoal));
      await ref.collection('movements').doc('older').set({
        'id': 'older',
        'goalId': historyGoal.id,
        'walletId': 'wallet-1',
        'type': 'contribution',
        'amount': 200,
        'createdByUserId': userId,
        'occurredAt': DateTime(2026, 8, 10).toIso8601String(),
      });
      await ref.collection('movements').doc('newer').set({
        'id': 'newer',
        'goalId': historyGoal.id,
        'walletId': 'wallet-2',
        'type': 'withdrawal',
        'amount': 50,
        'createdByUserId': 'user-2',
        'occurredAt': DateTime(2026, 8, 20).toIso8601String(),
      });
      final repository = fakeGoalListingRepository(
        firestore: localFirestore,
        auth: signedInAuth(),
      );

      final movements = await repository.getMovements(goalId: historyGoal.id);
      expect(movements, hasLength(2));
      expect(movements.first.id, 'newer');
      expect(movements.last.id, 'older');
    });
  });
}
