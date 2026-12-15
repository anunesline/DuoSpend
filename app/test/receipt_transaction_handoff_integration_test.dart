import 'dart:async';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:app/features/home/data/models/credit_card_model.dart';
import 'package:app/features/home/data/models/wallet_model.dart';
import 'package:app/features/home/data/repositories/credit_card_repository.dart';
import 'package:app/features/home/data/repositories/wallet_repository.dart';
import 'package:app/features/household_routines/domain/services/shopping_list_transaction_synchronizer.dart';
import 'package:app/features/receipt_scanner/application/receipt_transaction_item_mapper.dart';
import 'package:app/features/receipt_scanner/domain/models/receipt_scan_item.dart';
import 'package:app/features/receipt_scanner/domain/models/receipt_transaction_draft.dart';
import 'package:app/features/transactions/data/repositories/balance_settlement_repository.dart';
import 'package:app/features/transactions/data/repositories/transaction_repository.dart';
import 'fixtures/fake_purchase_repository.dart';
import 'package:app/features/transactions/data/models/transaction_item_model.dart';
import 'package:app/features/transactions/data/models/transaction_model.dart';
import 'package:app/features/transactions/domain/financial_split/financial_split_service.dart';
import 'package:app/features/transactions/domain/models/payment_method.dart';
import 'package:app/features/transactions/domain/models/shared_transaction_confirmation_status.dart';
import 'package:app/features/transactions/domain/purchase/services/balance_settlement_synchronizer.dart';
import 'package:app/features/transactions/domain/purchase/commands/create_purchase_command.dart';
import 'package:app/features/transactions/presentation/controllers/purchase_controller.dart';
import 'package:app/features/transactions/transaction/usecases/create_transaction_usecase.dart';
import 'package:app/features/transactions/presentation/controllers/transaction_controller.dart';

import 'support/fake_credit_card_callable.dart';

class _DelayedTransactionRepository extends TransactionRepository {
  final Completer<void> release = Completer<void>();
  int writes = 0;

  _DelayedTransactionRepository({
    required FakeFirebaseFirestore firestore,
    required MockFirebaseAuth auth,
  }) : super(firestore: firestore, auth: auth);

  @override
  Future<void> addTransactions(
    List<TransactionModel> transactions, {
    WalletModel? wallet,
  }) async {
    writes++;
    await release.future;
  }
}

class _FailingTransactionRepository extends TransactionRepository {
  _FailingTransactionRepository({
    required FakeFirebaseFirestore firestore,
    required MockFirebaseAuth auth,
  }) : super(firestore: firestore, auth: auth);

  @override
  Future<void> addTransactions(
    List<TransactionModel> transactionModels, {
    WalletModel? wallet,
  }) => throw StateError('financial save failed');
}

class _RecordingShoppingListSynchronizer
    implements ShoppingListPurchaseSynchronizer {
  int calls = 0;

  @override
  Future<ShoppingListSyncReport> synchronize({
    required String scopeId,
    required String transactionId,
    required DateTime purchasedAt,
    required String? purchasedBy,
    required List<PurchasedTransactionItem> items,
  }) async {
    calls++;
    return ShoppingListSyncReport(
      receivedItems: items.length,
      matchedItems: 0,
      ambiguousItems: 0,
    );
  }
}

void main() {
  const userId = 'aline';
  const partnerId = 'matheus';

  MockFirebaseAuth auth() =>
      MockFirebaseAuth(mockUser: MockUser(uid: userId), signedIn: true);

  FinancialCallable financialCallable(FakeFirebaseFirestore firestore) {
    return (name, payload) async {
      if (name == 'createUnpostedTransactions') {
        final walletId = payload['sharedWalletId'] as String?;
        final reference = walletId == null
            ? firestore.collection('users').doc(userId)
            : firestore.collection('wallets').doc(walletId);
        final rows = payload['transactions'] as List;
        for (final row in rows) {
          final data = Map<String, dynamic>.from(row as Map);
          await reference.collection('transactions').doc(data['id'] as String).set(data);
        }
        return {'count': rows.length};
      }
      if (name != 'settleFinancialObligation') {
        throw StateError('Callable financeiro inesperado: $name');
      }
      final transactionId = payload['transactionId'] as String;
      final financialWalletId = payload['financialWalletId'] as String;
      final transactionReference = firestore
          .collection('users')
          .doc(userId)
          .collection('transactions')
          .doc(transactionId);
      final transactionData = (await transactionReference.get()).data()!;
      final transaction = TransactionModel.fromMap(transactionData);
      if (transaction.isFinanciallySettled) {
        return {'transaction': transaction.toMap()};
      }
      final settledAt = payload['settledAt'] == null
          ? DateTime.now()
          : DateTime.parse(payload['settledAt'] as String);
      final settled = transaction.copyWith(
        financialStatus: 'settled',
        financialSettledAt: settledAt,
      );
      final walletReference = firestore
          .collection('wallets')
          .doc(financialWalletId);
      final walletData = (await walletReference.get()).data()!;
      final balance = (walletData['balance'] as num).toDouble();
      final delta = transaction.type == 'expense'
          ? -transaction.value
          : transaction.value;
      await walletReference.update({'balance': balance + delta});
      await transactionReference.set(settled.toMap());
      return {'transaction': settled.toMap()};
    };
  }

  WalletModel individualWallet({required String id, double balance = 1000}) =>
      WalletModel(
        id: id,
        name: id,
        balance: balance,
        ownerId: userId,
        memberIds: const [userId],
        createdAt: DateTime(2026, 8, 26),
        updatedAt: DateTime(2026, 8, 26),
      );

  WalletModel sharedWallet() => WalletModel(
    id: 'casa',
    name: 'Casa',
    balance: 0,
    type: WalletType.shared,
    ownerId: userId,
    memberIds: const [userId, partnerId],
    createdAt: DateTime(2026, 8, 26),
    updatedAt: DateTime(2026, 8, 26),
  );

  ReceiptTransactionDraft draft() => ReceiptTransactionDraft(
    description: 'Mercado Duo',
    purchaseDate: DateTime(2026, 8, 25),
    amount: 30,
    paymentMethodSuggestion: 'pix',
    items: const [
      ReceiptScanItem(
        description: 'Arroz',
        quantity: 2,
        unit: 'un',
        unitPrice: 15,
        totalPrice: 30,
      ),
    ],
  );

  Future<CreateTransactionUseCase> useCase({
    required FakeFirebaseFirestore firestore,
    required WalletModel financialWallet,
  }) async {
    await firestore
        .collection('wallets')
        .doc(financialWallet.id)
        .set(financialWallet.toMap());
    final signedInAuth = auth();
    final transactionRepository = TransactionRepository(
      firestore: firestore,
      auth: signedInAuth,
      financialCallable: financialCallable(firestore),
    );
    return CreateTransactionUseCase(
      transactionRepository: transactionRepository,
      walletRepository: WalletRepository(
        firestore: firestore,
        auth: signedInAuth,
      ),
      creditCardRepository: CreditCardRepository(
        firestore: firestore,
        auth: signedInAuth,
        callable: fakeCreditCardCallable(firestore, ownerId: userId),
      ),
      financialSplitService: const FinancialSplitService(),
      settlementSynchronizer: BalanceSettlementSynchronizer(
        transactionRepository: transactionRepository,
        settlementRepository: BalanceSettlementRepository(
          firestore: firestore,
          auth: signedInAuth,
        ),
      ),
    );
  }

  List<TransactionItemModel> mapItems(ReceiptTransactionDraft value) =>
      const ReceiptTransactionItemMapper().map(
        items: value.items,
        category: 'Alimentação',
        subcategory: 'Mercado',
        taxonomyId: 'mercado',
        createdAt: DateTime(2026, 8, 26),
      );

  group('handoff Scanner Fiscal -> Nova Transação', () {
    test(
      'compra OCR confirmada mantém produto, desconto e data no fluxo normal',
      () async {
        final firestore = FakeFirebaseFirestore();
        final signedInAuth = auth();
        final wallet = individualWallet(id: 'compras');
        final create = await useCase(
          firestore: firestore,
          financialWallet: wallet,
        );
        final sync = _RecordingShoppingListSynchronizer();
        final purchases = PurchaseController(
          purchaseRepository: fakePurchaseRepository(
            firestore: firestore,
            auth: signedInAuth,
          ),
        );
        final transactions = TransactionController(
          createTransactionUseCase: create,
          shoppingListSynchronizer: sync,
        );
        final date = DateTime(2026, 9, 18);
        final mapped = const ReceiptTransactionItemMapper().map(
          items: const [
            ReceiptScanItem(
              description: 'Arroz Buriti 5 kg',
              brand: 'Buriti',
              productId: 'buriti',
              quantity: 2,
              unit: 'UN',
              unitPrice: 15,
              totalPrice: 30,
            ),
          ],
          category: 'Mercado',
          subcategory: 'Mercado',
          taxonomyId: 'alimentos',
          createdAt: DateTime(2026, 9, 23),
        );
        purchases.setMerchant(merchantName: 'Mercado Exemplo');
        purchases.setDiscount(2);
        purchases.addTransactionItem(mapped.single);
        transactions.addItem(mapped.single);
        final completed = await purchases.completePurchase(
          CreatePurchaseCommand(
            id: 'ocr-confirmed',
            userId: userId,
            walletId: wallet.id,
            purchaseDate: date,
          ),
        );
        expect(completed?.purchase.purchaseDate, date);
        expect(completed?.purchase.discount, 2);
        expect(completed?.purchase.total, 28);
        expect(completed?.purchase.items.single.productId, 'buriti');

        final financial = await transactions.saveTransaction(
          transactionId: 'ocr-confirmed',
          description: 'Mercado Exemplo',
          value: 28,
          type: 'expense',
          walletId: wallet.id,
          wallet: wallet,
          category: 'Mercado',
          subcategory: 'Mercado',
          paidByMemberId: userId,
          purchaseFor: 'self',
          financialWalletId: wallet.id,
          paymentMethod: PaymentMethod.pix,
          paymentSourceId: wallet.id,
          transactionDate: date,
          householdListScopeId: 'user:$userId',
        );
        expect(financial.transaction.date, date);
        expect(financial.transaction.items.single.productId, 'buriti');
        expect(sync.calls, 1);
        final persisted = await firestore
            .collection('users')
            .doc(userId)
            .collection('purchases')
            .doc('ocr-confirmed')
            .get();
        expect(persisted.data()?['discount'], 2);
        expect(persisted.data()?['purchaseDate'], date.toIso8601String());
      },
    );
    test('cancelar ou apenas manter um draft não persiste transação', () async {
      final firestore = FakeFirebaseFirestore();
      final value = draft();

      expect(value.canContinueToTransaction, isTrue);
      final transactions = await firestore
          .collection('users')
          .doc(userId)
          .collection('transactions')
          .get();
      expect(transactions.docs, isEmpty);
    });

    test(
      'confirma draft em carteira individual pelo fluxo financeiro normal',
      () async {
        final firestore = FakeFirebaseFirestore();
        final financialWallet = individualWallet(id: 'inter');
        final transactionWallet = individualWallet(id: 'compras');
        final create = await useCase(
          firestore: firestore,
          financialWallet: financialWallet,
        );
        final value = draft();

        final result = await create(
          transactionId: 'receipt-solo',
          description: value.description,
          value: value.amount!,
          type: 'expense',
          walletId: transactionWallet.id,
          wallet: transactionWallet,
          category: 'Alimentação',
          subcategory: 'Mercado',
          paidByMemberId: userId,
          purchaseFor: 'self',
          partnerMemberId: null,
          financialWalletId: financialWallet.id,
          paymentMethod: PaymentMethod.pix,
          paymentSourceId: financialWallet.id,
          transactionDate: value.purchaseDate,
          items: mapItems(value),
        );

        final transactions = await firestore
            .collection('users')
            .doc(userId)
            .collection('transactions')
            .get();
        final savedFinancialWallet = await firestore
            .collection('wallets')
            .doc(financialWallet.id)
            .get();

        expect(transactions.docs, hasLength(1));
        expect(result.transaction.date, value.purchaseDate);
        expect(result.transaction.items.single.name, 'Arroz');
        expect(result.transaction.isFinanciallyPending, isTrue);
        expect(savedFinancialWallet.data()!['balance'], 1000);
      },
    );

    test(
      'PIX com vencimento hoje só debita após confirmação explícita',
      () async {
        final firestore = FakeFirebaseFirestore();
        final financialWallet = individualWallet(id: 'inter');
        final transactionWallet = individualWallet(id: 'compras');
        final create = await useCase(
          firestore: firestore,
          financialWallet: financialWallet,
        );
        final today = DateTime.now();

        final created = await create(
          transactionId: 'pix-due-today',
          description: 'Conta de hoje',
          value: 30,
          type: 'expense',
          walletId: transactionWallet.id,
          wallet: transactionWallet,
          category: 'Moradia',
          subcategory: 'Conta',
          paidByMemberId: userId,
          purchaseFor: 'self',
          partnerMemberId: null,
          financialWalletId: financialWallet.id,
          paymentMethod: PaymentMethod.pix,
          paymentSourceId: financialWallet.id,
          transactionDate: today,
          items: const [],
        );

        final repository = TransactionRepository(
          firestore: firestore,
          auth: auth(),
          financialCallable: financialCallable(firestore),
        );
        final beforePayment = await firestore
            .collection('wallets')
            .doc(financialWallet.id)
            .get();

        expect(created.transaction.isFinanciallyPending, isTrue);
        expect(created.transaction.financialSettledAt, isNull);
        expect(beforePayment.data()!['balance'], 1000);

        await repository.settleFinancialObligation(
          obligation: created.transaction,
          transactionWallet: transactionWallet,
          financialWallet: financialWallet,
        );
        await repository.settleFinancialObligation(
          obligation: created.transaction,
          transactionWallet: transactionWallet,
          financialWallet: financialWallet,
        );

        final reloaded = await repository.getTransactionsByWallet(
          transactionWallet.id,
          wallet: transactionWallet,
        );
        final afterPayment = await firestore
            .collection('wallets')
            .doc(financialWallet.id)
            .get();

        expect(reloaded.single.isFinanciallySettled, isTrue);
        expect(afterPayment.data()!['balance'], 970);
      },
    );

    test(
      'preserva criação, vencimento e liquidação antecipada após recarga',
      () async {
        final firestore = FakeFirebaseFirestore();
        final financialWallet = individualWallet(id: 'inter');
        final transactionWallet = individualWallet(id: 'compras');
        final create = await useCase(
          firestore: firestore,
          financialWallet: financialWallet,
        );
        final createdAt = DateTime.utc(2026, 9, 30, 0, 56);
        final dueDate = DateTime(2026, 10, 5);
        final settledAt = DateTime(2026, 9, 28, 20, 42);

        final created = await create(
          transactionId: 'pix-paid-early',
          description: 'Conta futura',
          value: 30,
          type: 'expense',
          walletId: transactionWallet.id,
          wallet: transactionWallet,
          category: 'Moradia',
          subcategory: 'Conta',
          paidByMemberId: userId,
          purchaseFor: 'self',
          partnerMemberId: null,
          financialWalletId: financialWallet.id,
          paymentMethod: PaymentMethod.pix,
          paymentSourceId: financialWallet.id,
          transactionDate: dueDate,
          createdAt: createdAt,
          items: const [],
        );
        final repository = TransactionRepository(
          firestore: firestore,
          auth: auth(),
          financialCallable: financialCallable(firestore),
        );

        expect(created.transaction.createdAt, createdAt);
        expect(created.transaction.date, dueDate);
        expect(created.transaction.financialSettledAt, isNull);

        await repository.settleFinancialObligation(
          obligation: created.transaction,
          transactionWallet: transactionWallet,
          financialWallet: financialWallet,
          settledAt: settledAt,
        );
        final reloaded = await repository.getTransactionsByWallet(
          transactionWallet.id,
          wallet: transactionWallet,
        );
        final savedFinancialWallet = await firestore
            .collection('wallets')
            .doc(financialWallet.id)
            .get();

        expect(reloaded.single.createdAt, createdAt);
        expect(reloaded.single.createdAt.isUtc, isTrue);
        expect(reloaded.single.createdAt.toLocal().isUtc, isFalse);
        expect(
          reloaded.single.createdAt.toLocal().microsecondsSinceEpoch,
          createdAt.microsecondsSinceEpoch,
        );
        expect(reloaded.single.date, dueDate);
        expect(reloaded.single.financialSettledAt, settledAt);
        expect(savedFinancialWallet.data()!['balance'], 970);
      },
    );

    test('PIX futuro permanece pendente e não reduz o saldo', () async {
      final firestore = FakeFirebaseFirestore();
      final financialWallet = individualWallet(id: 'inter');
      final transactionWallet = individualWallet(id: 'compras');
      final create = await useCase(
        firestore: firestore,
        financialWallet: financialWallet,
      );
      final future = DateTime.now().add(const Duration(days: 1));

      final created = await create(
        transactionId: 'pix-future',
        description: 'Conta futura',
        value: 30,
        type: 'expense',
        walletId: transactionWallet.id,
        wallet: transactionWallet,
        category: 'Moradia',
        subcategory: 'Conta',
        paidByMemberId: userId,
        purchaseFor: 'self',
        partnerMemberId: null,
        financialWalletId: financialWallet.id,
        paymentMethod: PaymentMethod.pix,
        paymentSourceId: financialWallet.id,
        transactionDate: future,
        items: const [],
      );
      final savedFinancialWallet = await firestore
          .collection('wallets')
          .doc(financialWallet.id)
          .get();

      expect(created.transaction.isFinanciallyPending, isTrue);
      expect(created.transaction.financialSettledAt, isNull);
      expect(savedFinancialWallet.data()!['balance'], 1000);
    });

    test(
      'confirma draft compartilhado mantendo confirmação bilateral pendente',
      () async {
        final firestore = FakeFirebaseFirestore();
        final financialWallet = individualWallet(id: 'inter');
        final transactionWallet = sharedWallet();
        final create = await useCase(
          firestore: firestore,
          financialWallet: financialWallet,
        );
        final value = draft();

        final result = await create(
          transactionId: 'receipt-shared',
          description: value.description,
          value: value.amount!,
          type: 'expense',
          walletId: transactionWallet.id,
          wallet: transactionWallet,
          category: 'Alimentação',
          subcategory: 'Mercado',
          paidByMemberId: userId,
          purchaseFor: 'both',
          partnerMemberId: partnerId,
          financialWalletId: financialWallet.id,
          paymentMethod: PaymentMethod.pix,
          paymentSourceId: financialWallet.id,
          transactionDate: value.purchaseDate,
          items: mapItems(value),
        );

        final transactions = await firestore
            .collection('wallets')
            .doc(transactionWallet.id)
            .collection('transactions')
            .get();
        final savedFinancialWallet = await firestore
            .collection('wallets')
            .doc(financialWallet.id)
            .get();

        expect(transactions.docs, hasLength(1));
        expect(
          result.transaction.confirmationStatus,
          SharedTransactionConfirmationStatus.pending,
        );
        expect(result.transaction.memberShares, {userId: 15, partnerId: 15});
        expect(result.transaction.isFinanciallyPending, isTrue);
        expect(savedFinancialWallet.data()!['balance'], 1000);
      },
    );

    test('confirma draft no cartão uma vez, sem débito imediato', () async {
      final firestore = FakeFirebaseFirestore();
      final financialWallet = individualWallet(id: 'inter');
      final transactionWallet = individualWallet(id: 'compras');
      final card = CreditCardModel(
        id: 'card-1',
        ownerMemberId: userId,
        walletId: financialWallet.id,
        name: 'Cartão',
        creditLimit: 1000,
        closingDay: 20,
        dueDay: 10,
      );
      await firestore.collection('creditCards').doc(card.id).set(card.toMap());
      final create = await useCase(
        firestore: firestore,
        financialWallet: financialWallet,
      );
      final value = draft();

      await create(
        transactionId: 'receipt-card',
        description: value.description,
        value: value.amount!,
        type: 'expense',
        walletId: transactionWallet.id,
        wallet: transactionWallet,
        category: 'Alimentação',
        subcategory: 'Mercado',
        paidByMemberId: userId,
        purchaseFor: 'self',
        partnerMemberId: null,
        financialWalletId: financialWallet.id,
        paymentMethod: PaymentMethod.creditCard,
        paymentSourceId: card.id,
        transactionDate: value.purchaseDate,
        items: mapItems(value),
      );

      final charges = await firestore
          .collection('creditCards')
          .doc(card.id)
          .collection('charges')
          .get();
      final savedFinancialWallet = await firestore
          .collection('wallets')
          .doc(financialWallet.id)
          .get();

      expect(charges.docs, hasLength(1));
      expect(savedFinancialWallet.data()!['balance'], 1000);
    });

    test('duplo toque durante a confirmação cria uma única operação', () async {
      final firestore = FakeFirebaseFirestore();
      final financialWallet = individualWallet(id: 'inter');
      final signedInAuth = auth();
      await firestore
          .collection('wallets')
          .doc(financialWallet.id)
          .set(financialWallet.toMap());
      final repository = _DelayedTransactionRepository(
        firestore: firestore,
        auth: signedInAuth,
      );
      final create = CreateTransactionUseCase(
        transactionRepository: repository,
        walletRepository: WalletRepository(
          firestore: firestore,
          auth: signedInAuth,
        ),
        creditCardRepository: CreditCardRepository(
          firestore: firestore,
          auth: signedInAuth,
        ),
        financialSplitService: const FinancialSplitService(),
        settlementSynchronizer: BalanceSettlementSynchronizer(
          transactionRepository: repository,
          settlementRepository: BalanceSettlementRepository(
            firestore: firestore,
            auth: signedInAuth,
          ),
        ),
      );
      final controller = TransactionController(
        createTransactionUseCase: create,
      );
      final value = draft();

      final firstSave = controller.saveTransaction(
        transactionId: 'receipt-double-tap',
        description: value.description,
        value: value.amount!,
        type: 'expense',
        walletId: 'compras',
        wallet: individualWallet(id: 'compras'),
        category: 'Alimentação',
        subcategory: 'Mercado',
        paidByMemberId: userId,
        purchaseFor: 'self',
        financialWalletId: financialWallet.id,
        paymentMethod: PaymentMethod.pix,
        paymentSourceId: financialWallet.id,
      );
      await Future<void>.delayed(Duration.zero);

      await expectLater(
        controller.saveTransaction(
          transactionId: 'receipt-double-tap',
          description: value.description,
          value: value.amount!,
          type: 'expense',
          walletId: 'compras',
          wallet: individualWallet(id: 'compras'),
          category: 'Alimentação',
          subcategory: 'Mercado',
          paidByMemberId: userId,
          purchaseFor: 'self',
          financialWalletId: financialWallet.id,
          paymentMethod: PaymentMethod.pix,
          paymentSourceId: financialWallet.id,
        ),
        throwsStateError,
      );
      expect(repository.writes, 1);

      repository.release.complete();
      await firstSave;
    });

    test(
      'falha ao salvar transação não inicia sincronização de lista',
      () async {
        final firestore = FakeFirebaseFirestore();
        final signedInAuth = auth();
        final financialWallet = individualWallet(id: 'inter');
        await firestore
            .collection('wallets')
            .doc(financialWallet.id)
            .set(financialWallet.toMap());
        final repository = _FailingTransactionRepository(
          firestore: firestore,
          auth: signedInAuth,
        );
        final synchronizer = _RecordingShoppingListSynchronizer();
        final create = CreateTransactionUseCase(
          transactionRepository: repository,
          walletRepository: WalletRepository(
            firestore: firestore,
            auth: signedInAuth,
          ),
          creditCardRepository: CreditCardRepository(
            firestore: firestore,
            auth: signedInAuth,
          ),
          financialSplitService: const FinancialSplitService(),
          settlementSynchronizer: BalanceSettlementSynchronizer(
            transactionRepository: repository,
            settlementRepository: BalanceSettlementRepository(
              firestore: firestore,
              auth: signedInAuth,
            ),
          ),
        );
        final controller =
            TransactionController(
              createTransactionUseCase: create,
              shoppingListSynchronizer: synchronizer,
            )..addItem(
              TransactionItemModel(
                id: 'milk-item',
                transactionId: 'failed-transaction',
                name: 'Leite',
                brand: '',
                quantity: 1,
                unit: 'un',
                unitPrice: 10,
                totalPrice: 10,
                taxonomyId: '',
                category: 'Alimentação',
                subcategory: 'Mercado',
                productCategoryId: '',
                productCategoryName: '',
                createdAt: DateTime.utc(2026, 9, 5),
              ),
            );

        await expectLater(
          controller.saveTransaction(
            transactionId: 'failed-transaction',
            description: 'Mercado',
            value: 10,
            type: 'expense',
            walletId: 'compras',
            wallet: individualWallet(id: 'compras'),
            category: 'Alimentação',
            subcategory: 'Mercado',
            paidByMemberId: userId,
            purchaseFor: 'self',
            financialWalletId: financialWallet.id,
            paymentMethod: PaymentMethod.pix,
            paymentSourceId: financialWallet.id,
            householdListScopeId: 'user:aline',
          ),
          throwsStateError,
        );
        expect(synchronizer.calls, 0);
      },
    );
  });
}
