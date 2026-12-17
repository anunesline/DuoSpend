import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:app/features/home/data/models/credit_card_model.dart';
import 'package:app/features/home/data/models/wallet_model.dart';
import 'package:app/features/home/data/repositories/credit_card_repository.dart';
import 'package:app/features/home/data/repositories/wallet_repository.dart';
import 'package:app/features/transactions/data/repositories/balance_settlement_repository.dart';
import 'package:app/features/transactions/data/repositories/transaction_repository.dart';
import 'package:app/features/transactions/data/models/transaction_model.dart';
import 'package:app/features/transactions/domain/financial_split/financial_split_service.dart';
import 'package:app/features/transactions/domain/models/payment_method.dart';
import 'package:app/features/transactions/domain/purchase/services/balance_settlement_synchronizer.dart';
import 'package:app/features/transactions/domain/services/transaction_maintenance_service.dart';
import 'package:app/features/transactions/transaction/usecases/create_transaction_usecase.dart';
import 'support/fake_credit_card_callable.dart';

void main() {
  const userId = 'owner';

  WalletModel contextWallet() => WalletModel(
    id: 'context',
    name: 'Compras',
    balance: 500,
    ownerId: userId,
    memberIds: const [userId],
    createdAt: DateTime(2026, 10, 1),
    updatedAt: DateTime(2026, 10, 1),
  );

  Future<_Harness> harness() async {
    final firestore = FakeFirebaseFirestore();
    final auth = MockFirebaseAuth(
      mockUser: MockUser(uid: userId),
      signedIn: true,
    );
    final wallet = contextWallet();
    await firestore.collection('wallets').doc(wallet.id).set(wallet.toMap());
    final transactionRepository = TransactionRepository(
      firestore: firestore,
      auth: auth,
    );
    final walletRepository = WalletRepository(firestore: firestore, auth: auth);
    final cardRepository = CreditCardRepository(
      firestore: firestore,
      auth: auth,
      callable: fakeCreditCardCallable(firestore, ownerId: userId),
    );
    final create = CreateTransactionUseCase(
      transactionRepository: transactionRepository,
      walletRepository: walletRepository,
      creditCardRepository: cardRepository,
      financialSplitService: const FinancialSplitService(),
      settlementSynchronizer: BalanceSettlementSynchronizer(
        transactionRepository: transactionRepository,
        settlementRepository: BalanceSettlementRepository(
          firestore: firestore,
          auth: auth,
        ),
      ),
    );
    return _Harness(
      firestore: firestore,
      auth: auth,
      wallet: wallet,
      walletRepository: walletRepository,
      cardRepository: cardRepository,
      create: create,
    );
  }

  Future<CreateTransactionResult> createCardPurchase({
    required _Harness value,
    required String transactionId,
    required String cardId,
  }) => value.create(
    transactionId: transactionId,
    description: 'Mercado',
    value: 25,
    type: 'expense',
    walletId: value.wallet.id,
    wallet: value.wallet,
    category: 'Alimentação',
    subcategory: 'Mercado',
    paidByMemberId: userId,
    purchaseFor: 'self',
    partnerMemberId: null,
    items: const [],
    paymentMethod: PaymentMethod.creditCard,
    paymentSourceId: cardId,
    transactionDate: DateTime(2026, 10, 1),
    createdByUserId: userId,
  );

  test(
    'crédito sem carteira cria fatura sem debitar a carteira de contexto',
    () async {
      final value = await harness();
      final card = await value.cardRepository.createCard(
        name: 'Crédito sem conta',
        creditLimit: 100,
        closingDay: 20,
        dueDay: 10,
      );

      final result = await createCardPurchase(
        value: value,
        transactionId: 'credit-without-wallet',
        cardId: card.id,
      );
      final reloadedCard = await value.cardRepository.getCardById(card.id);
      final invoices = await value.cardRepository.getInvoices(cardId: card.id);
      final persistedWallet = await value.firestore
          .collection('wallets')
          .doc(value.wallet.id)
          .get();

      expect(result.financialWallet, isNull);
      expect(result.transaction.createdByUserId, userId);
      expect(result.transaction.isSettledByInvoice, isTrue);
      expect(reloadedCard?.usedLimit, 25);
      expect(invoices.single.total, 25);
      expect(persistedWallet.data()?['balance'], 500);
      final persistedTransaction = await value.firestore
          .collection('users')
          .doc(userId)
          .collection('transactions')
          .doc(result.transaction.id)
          .get();
      expect(persistedTransaction.data()?['createdByUserId'], userId);

      await expectLater(
        _maintenance(value).deleteTransaction(result.transaction),
        throwsStateError,
      );
      final restoredCard = await value.cardRepository.getCardById(card.id);
      final restoredInvoices = await value.cardRepository.getInvoices(cardId: card.id);
      final walletAfterDeletion = await value.firestore
          .collection('wallets')
          .doc(value.wallet.id)
          .get();
      expect(restoredCard?.usedLimit, 25);
      expect(restoredInvoices.single.total, 25);
      expect(walletAfterDeletion.data()?['balance'], 500);
    },
  );

  test(
    'saldo sem carteira debita e devolve o saldo sem carteira externa',
    () async {
      final value = await harness();
      final card = await value.cardRepository.createCard(
        name: 'VR sem conta',
        modality: CardModality.balance,
        balanceAmount: 100,
      );

      final result = await createCardPurchase(
        value: value,
        transactionId: 'balance-without-wallet',
        cardId: card.id,
      );
      final chargedCard = await value.cardRepository.getCardById(card.id);
      final invoices = await value.cardRepository.getInvoices(cardId: card.id);
      final walletAfterPurchase = await value.firestore
          .collection('wallets')
          .doc(value.wallet.id)
          .get();

      expect(result.financialWallet, isNull);
      expect(result.transaction.isFinanciallySettled, isTrue);
      expect(chargedCard?.availableBalance, 75);
      expect(invoices, isEmpty);
      expect(walletAfterPurchase.data()?['balance'], 500);

      await expectLater(
        _maintenance(value).deleteTransaction(result.transaction),
        throwsStateError,
      );

      final restoredCard = await value.cardRepository.getCardById(card.id);
      final walletAfterDeletion = await value.firestore
          .collection('wallets')
          .doc(value.wallet.id)
          .get();
      expect(restoredCard?.availableBalance, 75);
      expect(walletAfterDeletion.data()?['balance'], 500);
    },
  );

  test('pendência existente entra na fatura uma única vez', () async {
    final value = await harness();
    final card = await value.cardRepository.createCard(
      name: 'Crédito conversão',
      creditLimit: 100,
      closingDay: 20,
      dueDay: 10,
    );
    final pending = TransactionModel(
      id: 'pending-to-invoice',
      description: 'Mercado pendente',
      value: 25,
      type: 'expense',
      date: DateTime(2026, 10, 2),
      walletId: value.wallet.id,
      createdByUserId: userId,
      plannedPayerMemberId: userId,
      financialStatus: 'pending',
      category: 'Alimentação',
      subcategory: 'Mercado',
    );
    final reference = value.firestore
        .collection('users')
        .doc(userId)
        .collection('transactions')
        .doc(pending.id);
    await reference.set(pending.toMap());
    final invoiced = pending.copyWith(
      paidByMemberId: userId,
      paymentMethod: 'creditCard',
      paymentSourceId: card.id,
      financialStatus: 'invoice',
      clearFinancialSettledAt: true,
    );

    await value.cardRepository.registerPurchase(
      cardId: card.id,
      transactionModel: invoiced,
      transactionWallet: value.wallet,
    );
    await value.cardRepository.registerPurchase(
      cardId: card.id,
      transactionModel: invoiced,
      transactionWallet: value.wallet,
    );

    final persisted = TransactionModel.fromMap((await reference.get()).data()!);
    final reloadedCard = await value.cardRepository.getCardById(card.id);
    final invoices = await value.cardRepository.getInvoices(cardId: card.id);
    expect(persisted.isSettledByInvoice, isTrue);
    expect(persisted.paymentSourceId, card.id);
    expect(reloadedCard?.usedLimit, 25);
    expect(invoices.single.total, 25);
  });

  test('PIX continua exigindo uma carteira financeira resolvível', () async {
    final firestore = FakeFirebaseFirestore();
    final auth = MockFirebaseAuth(
      mockUser: MockUser(uid: userId),
      signedIn: true,
    );
    final wallet = contextWallet();
    final transactionRepository = TransactionRepository(
      firestore: firestore,
      auth: auth,
    );
    final create = CreateTransactionUseCase(
      transactionRepository: transactionRepository,
      walletRepository: WalletRepository(firestore: firestore, auth: auth),
      creditCardRepository: CreditCardRepository(
        firestore: firestore,
        auth: auth,
      ),
      financialSplitService: const FinancialSplitService(),
      settlementSynchronizer: BalanceSettlementSynchronizer(
        transactionRepository: transactionRepository,
        settlementRepository: BalanceSettlementRepository(
          firestore: firestore,
          auth: auth,
        ),
      ),
    );

    await expectLater(
      create(
        transactionId: 'pix-without-wallet',
        description: 'Mercado',
        value: 25,
        type: 'expense',
        walletId: wallet.id,
        wallet: wallet,
        category: 'Alimentação',
        subcategory: 'Mercado',
        paidByMemberId: userId,
        purchaseFor: 'self',
        partnerMemberId: null,
        items: const [],
        paymentMethod: PaymentMethod.pix,
        paymentSourceId: 'missing-wallet',
      ),
      throwsException,
    );
  });
}

TransactionMaintenanceService _maintenance(_Harness value) =>
    TransactionMaintenanceService(
      firestore: value.firestore,
      auth: value.auth,
      walletRepository: value.walletRepository,
      settlementSynchronizer: BalanceSettlementSynchronizer(
        transactionRepository: TransactionRepository(
          firestore: value.firestore,
          auth: value.auth,
        ),
        settlementRepository: BalanceSettlementRepository(
          firestore: value.firestore,
          auth: value.auth,
        ),
      ),
    );

class _Harness {
  final FakeFirebaseFirestore firestore;
  final MockFirebaseAuth auth;
  final WalletModel wallet;
  final WalletRepository walletRepository;
  final CreditCardRepository cardRepository;
  final CreateTransactionUseCase create;

  const _Harness({
    required this.firestore,
    required this.auth,
    required this.wallet,
    required this.walletRepository,
    required this.cardRepository,
    required this.create,
  });
}
