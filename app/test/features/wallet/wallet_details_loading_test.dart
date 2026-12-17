import 'dart:async';

import 'package:app/features/goals/data/models/savings_goal_model.dart';
import 'package:app/features/goals/domain/models/savings_goal.dart';
import 'package:app/features/home/data/models/credit_card_invoice_model.dart';
import 'package:app/features/home/data/models/credit_card_model.dart';
import 'package:app/features/home/data/models/wallet_model.dart';
import 'package:app/features/transactions/data/models/transaction_model.dart';
import 'package:app/features/wallet/presentation/controllers/wallet_details_controller.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/fake_goal_listing.dart';
import '../../support/mock_wallet_read_transport.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final today = DateTime(2026, 9, 10);
  late FakeFirebaseFirestore db;
  late MockFirebaseAuth auth;

  setUp(() async {
    db = FakeFirebaseFirestore();
    auth = MockFirebaseAuth(mockUser: MockUser(uid: 'user'), signedIn: true);
    await mockWalletReadTransport(db, auth);
  });

  Future<WalletModel> seedAccount(
    String id, {
    required double balance,
    double factor = 1,
    int goalCount = 1,
    bool legacy = false,
  }) async {
    final wallet = WalletModel(
      id: id,
      name: 'Conta $id',
      balance: balance,
      ownerId: 'user',
      accountKind: AccountKind.bank,
      createdAt: today,
      updatedAt: today,
    );
    final walletRef = legacy
        ? db.collection('users').doc('user').collection('wallets').doc(id)
        : db.collection('wallets').doc(id);
    await walletRef.set(wallet.toMap());

    final entries = [
      ('income', 'income', 500.0, 5, 'settled'),
      ('expense', 'expense', 100.0, 6, 'settled'),
      ('pending-income', 'income', 200.0, 15, 'pending'),
      ('pending-expense', 'expense', 50.0, 20, 'pending'),
    ];
    for (final (suffix, type, amount, day, status) in entries) {
      final transaction = TransactionModel(
        id: '$id-$suffix',
        description: '$id $suffix',
        walletId: id,
        value: amount * factor,
        type: type,
        date: DateTime(2026, 9, day),
        financialStatus: status,
        category: 'Categoria $id',
        subcategory: 'Outros',
      );
      await db
          .collection('users')
          .doc('user')
          .collection('transactions')
          .doc(transaction.id)
          .set(transaction.toMap());
    }

    final card = CreditCardModel(
      id: 'card-$id',
      walletId: id,
      ownerMemberId: 'user',
      name: 'Cartão $id',
      creditLimit: 5000,
      closingDay: 10,
      dueDay: 25,
    );
    final cardRef = db.collection('creditCards').doc(card.id);
    await cardRef.set(card.toMap());
    final invoice = CreditCardInvoiceModel(
      id: 'invoice-$id',
      cardId: card.id,
      ownerMemberId: 'user',
      referenceYear: 2026,
      referenceMonth: 9,
      closingDate: today,
      dueDate: DateTime(2026, 9, 25),
      total: 75 * factor,
      createdAt: today,
      updatedAt: today,
    );
    await cardRef.collection('invoices').doc(invoice.id).set(invoice.toMap());

    for (var index = 0; index < goalCount; index++) {
      final goal = SavingsGoal(
        id: 'goal-$id-$index',
        name: 'Meta $id $index',
        walletId: id,
        targetAmount: 1000,
        createdByUserId: 'user',
        memberIds: const ['user'],
        createdAt: today,
        updatedAt: today,
      );
      await db
          .collection('savingsGoals')
          .doc(goal.id)
          .set(SavingsGoalModel.toMap(goal));
    }
    return wallet;
  }

  WalletDetailsController controllerFor(WalletModel wallet) {
    final controller = WalletDetailsController(
      wallet: wallet,
      loader: (selected) => WalletDetailsData.load(
        selected,
        firestore: db,
        auth: auth,
        goalsLoader: fakeGoalListingRepository(firestore: db, auth: auth)
            .getGoalsByWallet,
      ),
      clock: () => today,
    );
    addTearDown(controller.dispose);
    return controller;
  }

  test('goal failure does not delay or clear wallet transactions', () async {
    final wallet = WalletModel(id: 'solo', name: 'Solo', balance: 100);
    final goals = Completer<List<SavingsGoal>>();
    final transaction = TransactionModel(
      id: 'tx', description: 'Persistida', walletId: wallet.id, value: 12,
      type: 'expense', date: today, category: 'Casa', subcategory: 'Outros',
    );
    final controller = WalletDetailsController(
      wallet: wallet,
      loader: (_) async => WalletDetailsData(wallet: wallet, transactions: [transaction]),
      goalsLoader: (_) => goals.future,
      clock: () => today,
    );
    addTearDown(controller.dispose);
    await controller.load();
    expect(controller.loading, isFalse);
    expect(controller.loadingGoals, isTrue);
    expect(controller.periodTransactions.single.id, 'tx');
    final finished = Completer<void>();
    controller.addListener(() {
      if (!controller.loadingGoals && !finished.isCompleted) finished.complete();
    });
    goals.completeError(StateError('permission-denied'));
    await finished.future;
    expect(controller.activeGoalCount, isNull, reason: 'Unknown is not zero.');
    expect(controller.error, isNull);
    expect(controller.periodTransactions.single.id, 'tx');
  });

  test(
    'real wallet loader isolates both accounts and every aggregate',
    () async {
      final a = await seedAccount('A', balance: 1000);
      final b = await seedAccount('B', balance: 9000, factor: 2, goalCount: 2);

      for (final (wallet, factor, goalCount) in [(a, 1.0, 1), (b, 2.0, 2)]) {
        final controller = controllerFor(wallet);
        await controller.load();

        expect(controller.error, isNull);
        expect(controller.data.wallet.id, wallet.id);
        expect(controller.data.wallet.balance, wallet.balance);
        expect(
          controller.periodTransactions.map((entry) => entry.id),
          unorderedEquals([
            '${wallet.id}-income',
            '${wallet.id}-expense',
            '${wallet.id}-pending-income',
            '${wallet.id}-pending-expense',
          ]),
        );
        expect(controller.income, 500 * factor);
        expect(controller.expense, 100 * factor);
        expect(controller.currentMonthChange, 400 * factor);
        expect(controller.incomeRatio, closeTo(5 / 6, .0001));
        expect(controller.expenseRatio, closeTo(1 / 6, .0001));
        expect(controller.categoryReport.totalIncome, 500 * factor);
        expect(controller.categoryReport.totalExpense, 100 * factor);
        expect(
          controller.categoryReport.expenseByCategory.single.category,
          'Categoria ${wallet.id}',
        );
        expect(
          controller.forecast.projectedBalance,
          wallet.balance + 75 * factor,
        );
        expect(controller.upcoming.map((entry) => entry.value), [
          200 * factor,
          50 * factor,
          75 * factor,
        ]);
        expect(controller.data.cards.map((card) => card.id), [
          'card-${wallet.id}',
        ]);
        expect(controller.data.invoices.map((invoice) => invoice.id), [
          'invoice-${wallet.id}',
        ]);
        expect(
          controller.currentInvoice('card-${wallet.id}')?.total,
          75 * factor,
        );
        expect(
          controller.currentInvoice(wallet.id == 'A' ? 'card-B' : 'card-A'),
          isNull,
        );
        expect(controller.activeGoalCount, goalCount);
        expect(
          controller.data.goals.map((goal) => goal.walletId),
          everyElement(wallet.id),
        );
      }
    },
  );

  test(
    'refresh keeps the opened account after balances and primary change',
    () async {
      final a = await seedAccount('A', balance: 1000);
      final b = await seedAccount('B', balance: 9000, factor: 2);
      final controller = controllerFor(b);
      await controller.load();
      await db.collection('wallets').doc(a.id).update({'balance': 99999});
      await db.collection('wallets').doc(b.id).update({'balance': 9200});
      await db.collection('users').doc('user').set({'primaryWalletId': a.id});
      await controller.load();

      expect(controller.error, isNull);
      expect(controller.data.wallet.id, b.id);
      expect(controller.data.wallet.balance, 9200);
      expect(controller.forecast.projectedBalance, 9350);
      expect(controller.expense, 200);
      expect(controller.data.cards.single.walletId, b.id);
      expect(
        controller.data.transactions.map((entry) => entry.walletId),
        everyElement(b.id),
      );
    },
  );

  test(
    'legacy principal keeps its ID and links beside a modern account',
    () async {
      final legacy = await seedAccount('principal', balance: 300, legacy: true);
      await seedAccount('modern', balance: 8000, factor: 2);
      final controller = controllerFor(legacy);
      final before = db.dump();
      await controller.load();

      expect(controller.error, isNull);
      expect(controller.data.wallet.id, 'principal');
      expect(controller.data.wallet.balance, 300);
      expect(controller.forecast.projectedBalance, 375);
      expect(controller.data.cards.single.walletId, 'principal');
      expect(controller.data.invoices.single.cardId, 'card-principal');
      expect(controller.data.goals.single.walletId, 'principal');
      expect(
        controller.data.transactions.map((entry) => entry.walletId),
        everyElement('principal'),
      );
      expect(
        db.dump(),
        before,
        reason: 'Opening details must not migrate or duplicate data.',
      );
      expect(
        (await db.collection('wallets').doc('principal').get()).exists,
        isFalse,
      );
    },
  );
}
