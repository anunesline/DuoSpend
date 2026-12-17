import 'package:app/features/home/data/models/credit_card_model.dart';
import 'package:app/features/home/data/models/wallet_model.dart';
import 'package:app/features/home/data/repositories/credit_card_repository.dart';
import 'package:app/features/home/data/repositories/wallet_repository.dart';
import 'package:app/features/transactions/data/repositories/balance_settlement_repository.dart';
import 'package:app/features/transactions/data/repositories/transaction_repository.dart';
import 'package:app/features/transactions/domain/financial_split/financial_split_service.dart';
import 'package:app/features/transactions/domain/models/payment_method.dart';
import 'package:app/features/transactions/domain/purchase/services/balance_settlement_synchronizer.dart';
import 'package:app/features/transactions/transaction/usecases/create_transaction_usecase.dart';
import 'package:app/features/transactions/presentation/widgets/installment_transaction_section.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support/fake_credit_card_callable.dart';

const _userId = 'owner';

void main() {
  test(
    '05/09 usa setembro e avança três competências sem âncora manual',
    () async {
      final harness = await _Harness.create();
      final card = await harness.creditCard();

      final result = await harness.purchase(
        card: card,
        purchaseDate: DateTime(2026, 9, 5),
        firstInstallmentDate: DateTime(2020, 1, 1),
      );

      expect(result.transactions.map((item) => item.date), [
        DateTime(2026, 9, 5),
        DateTime(2026, 10, 5),
        DateTime(2026, 11, 5),
      ]);
      expect(await harness.invoiceMonths(card.id), [9, 10, 11]);
      expect(await harness.invoiceDueDays(card.id), [17, 17, 17]);
    },
  );

  test(
    '12/09 usa outubro pelo fechamento e avança três competências',
    () async {
      final harness = await _Harness.create();
      final card = await harness.creditCard();

      final result = await harness.purchase(
        card: card,
        purchaseDate: DateTime(2026, 9, 12),
        firstInstallmentDate: DateTime(2020, 1, 1),
      );

      expect(result.transactions.map((item) => item.date), [
        DateTime(2026, 9, 12),
        DateTime(2026, 10, 12),
        DateTime(2026, 11, 12),
      ]);
      expect(await harness.invoiceMonths(card.id), [10, 11, 12]);
      expect(await harness.invoiceDueDays(card.id), [17, 17, 17]);
    },
  );

  test('crédito sem carteira usa o ciclo do cartão', () async {
    final harness = await _Harness.create();
    final card = await harness.creditCard(withWallet: false);

    await harness.purchase(card: card, purchaseDate: DateTime(2026, 9, 12));

    expect(card.walletId, isNull);
    expect(await harness.invoiceMonths(card.id), [10, 11, 12]);
  });

  test('saldo continua rejeitando parcelamento no domínio', () async {
    final harness = await _Harness.create();
    final card = await harness.cards.createCard(
      name: 'VR',
      modality: CardModality.balance,
      balanceAmount: 500,
    );

    await expectLater(
      harness.purchase(card: card, purchaseDate: DateTime(2026, 9, 5)),
      throwsA(isA<Exception>()),
    );
  });

  test('crédito legado sem ciclo falha de forma controlada', () async {
    final harness = await _Harness.create();
    const card = CreditCardModel(
      id: 'legacy-card',
      ownerMemberId: _userId,
      name: 'Legado',
      creditLimit: 1000,
    );
    await harness.firestore
        .collection('creditCards')
        .doc(card.id)
        .set(card.toMap());

    await expectLater(
      harness.purchase(card: card, purchaseDate: DateTime(2026, 9, 5)),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('ciclo de fatura'),
        ),
      ),
    );
  });

  testWidgets(
    'UI automática remove data manual e não oferece parcelar indisponível',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: InstallmentTransactionSection(
              enabled: true,
              automaticFirstInstallmentDate: true,
              isInstallment: true,
              installmentCount: 3,
              firstInstallmentDate: DateTime(2026, 9, 5),
              onInstallmentChanged: (_) {},
              onInstallmentCountChanged: (_) {},
              onFirstInstallmentDateChanged: (_) {},
            ),
          ),
        ),
      );
      expect(find.text('Primeira parcela'), findsNothing);
      expect(
        find.text(
          'A primeira parcela será definida pela data da compra e pelo ciclo do cartão.',
        ),
        findsOneWidget,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: InstallmentTransactionSection(
              enabled: true,
              available: false,
              isInstallment: false,
              installmentCount: 2,
              firstInstallmentDate: DateTime(2026, 9, 5),
              onInstallmentChanged: (_) {},
              onInstallmentCountChanged: (_) {},
              onFirstInstallmentDateChanged: (_) {},
            ),
          ),
        ),
      );
      expect(find.text('Parcelar'), findsNothing);
    },
  );
}

class _Harness {
  _Harness._(this.firestore, this.cards, this.useCase, this.wallet);

  final FakeFirebaseFirestore firestore;
  final CreditCardRepository cards;
  final CreateTransactionUseCase useCase;
  final WalletModel wallet;

  static Future<_Harness> create() async {
    final firestore = FakeFirebaseFirestore();
    final auth = MockFirebaseAuth(
      signedIn: true,
      mockUser: MockUser(uid: _userId),
    );
    final wallet = WalletModel(
      id: 'context',
      name: 'Compras',
      balance: 1000,
      ownerId: _userId,
      memberIds: const [_userId],
      createdAt: DateTime(2026, 9),
      updatedAt: DateTime(2026, 9),
    );
    await firestore.collection('wallets').doc(wallet.id).set(wallet.toMap());
    final cards = CreditCardRepository(
      firestore: firestore,
      auth: auth,
      callable: fakeCreditCardCallable(firestore, ownerId: _userId),
    );
    final transactions = TransactionRepository(
      firestore: firestore,
      auth: auth,
    );
    return _Harness._(
      firestore,
      cards,
      CreateTransactionUseCase(
        transactionRepository: transactions,
        walletRepository: WalletRepository(firestore: firestore, auth: auth),
        creditCardRepository: cards,
        financialSplitService: const FinancialSplitService(),
        settlementSynchronizer: BalanceSettlementSynchronizer(
          transactionRepository: transactions,
          settlementRepository: BalanceSettlementRepository(
            firestore: firestore,
            auth: auth,
          ),
        ),
      ),
      wallet,
    );
  }

  Future<CreditCardModel> creditCard({bool withWallet = true}) =>
      cards.createCard(
        name: 'Crédito',
        walletId: withWallet ? wallet.id : null,
        creditLimit: 1000,
        closingDay: 10,
        dueDay: 17,
      );

  Future<CreateTransactionResult> purchase({
    required CreditCardModel card,
    required DateTime purchaseDate,
    DateTime? firstInstallmentDate,
  }) => useCase(
    transactionId: 'purchase-${card.id}-${purchaseDate.day}',
    description: 'Compra',
    value: 300,
    type: 'expense',
    walletId: wallet.id,
    wallet: wallet,
    category: 'Alimentação',
    subcategory: 'Mercado',
    paidByMemberId: _userId,
    purchaseFor: 'self',
    partnerMemberId: null,
    items: const [],
    isInstallment: true,
    installmentCount: 3,
    firstInstallmentDate: firstInstallmentDate,
    paymentMethod: PaymentMethod.creditCard,
    paymentSourceId: card.id,
    transactionDate: purchaseDate,
  );

  Future<List<int>> invoiceMonths(String cardId) async =>
      (await cards.getInvoices(
        cardId: cardId,
      )).map((invoice) => invoice.referenceMonth).toList()..sort();

  Future<List<int>> invoiceDueDays(String cardId) async =>
      (await cards.getInvoices(
        cardId: cardId,
      )).map((invoice) => invoice.dueDate.day).toList()..sort();
}
