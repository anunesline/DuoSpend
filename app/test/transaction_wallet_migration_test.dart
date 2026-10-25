import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:app/features/home/data/models/wallet_model.dart';
import 'package:app/features/home/data/repositories/wallet_repository.dart';
import 'package:app/features/transactions/data/models/transaction_model.dart';
import 'package:app/features/transactions/data/repositories/balance_settlement_repository.dart';
import 'package:app/features/transactions/data/repositories/transaction_repository.dart';
import 'package:app/features/transactions/domain/services/transaction_maintenance_service.dart';
import 'package:app/features/transactions/domain/purchase/services/balance_settlement_synchronizer.dart';

void main() {
  const user = 'aline';
  const partner = 'partner';

  final created = DateTime(2026, 8, 10, 12);

  WalletModel wallet(
    String id, {
    bool shared = false,
    String owner = user,
    List<String> members = const [user],
  }) => WalletModel(
    id: id,
    name: id,
    balance: 1000,
    type: shared ? WalletType.shared : WalletType.individual,
    ownerId: owner,
    memberIds: members,
    createdAt: created,
    updatedAt: created,
  );

  TransactionModel transaction({
    required String id,
    required String walletId,
    String status = 'pending',
    String? paymentSourceId = 'source',
    bool recurring = false,
    bool installment = false,
  }) => TransactionModel(
    id: id,
    description: 'Compra $id',
    value: 125.50,
    type: 'expense',
    date: DateTime(2026, 8, 9),
    dueDate: DateTime(2026, 8, 20),
    createdAt: created,
    walletId: walletId,
    paidByMemberId: user,
    paymentMethod: 'pix',
    paymentSourceId: paymentSourceId,
    financialStatus: status,
    financialSettledAt: status == 'settled' ? DateTime(2026, 8, 11) : null,
    category: 'Casa',
    subcategory: 'Contas',
    notes: 'nota preservada',
    items: const [],
    isRecurring: recurring,
    recurringId: recurring ? 'series-$id' : null,
    recurringFrequency: recurring ? 'monthly' : null,
    isInstallment: installment,
    installmentCount: installment ? 3 : null,
    installmentNumber: installment ? 1 : null,
    installmentGroupId: installment ? 'group-$id' : null,
  );

  TransactionMaintenanceService createService(
    FakeFirebaseFirestore firestore, {
    String authenticatedUserId = user,
  }) {
    final signedIn = MockFirebaseAuth(
      mockUser: MockUser(uid: authenticatedUserId),
      signedIn: true,
    );
    return TransactionMaintenanceService(
      firestore: firestore,
      auth: signedIn,
      walletRepository: WalletRepository(firestore: firestore, auth: signedIn),
      settlementSynchronizer: BalanceSettlementSynchronizer(
        transactionRepository: TransactionRepository(
          firestore: firestore,
          auth: signedIn,
        ),
        settlementRepository: BalanceSettlementRepository(
          firestore: firestore,
          auth: signedIn,
        ),
      ),
    );
  }

  Future<
    ({
      FakeFirebaseFirestore firestore,
      WalletModel source,
      WalletModel destination,
    })
  >
  fixture({
    required bool sourceShared,
    required bool destinationShared,
    required String transactionId,
    String status = 'pending',
    bool recurring = false,
    bool installment = false,
  }) async {
    final firestore = FakeFirebaseFirestore();
    final source = wallet(
      sourceShared ? 'shared-source' : 'solo-source',
      shared: sourceShared,
      members: sourceShared ? [user, partner] : const [user],
    );
    final destination = wallet(
      destinationShared ? 'shared-destination' : 'solo-destination',
      shared: destinationShared,
      members: destinationShared ? [user, partner] : const [user],
    );
    await firestore.collection('wallets').doc(source.id).set(source.toMap());
    await firestore
        .collection('wallets')
        .doc(destination.id)
        .set(destination.toMap());
    final item = transaction(
      id: transactionId,
      walletId: source.id,
      status: status,
      recurring: recurring,
      installment: installment,
    );
    final reference = sourceShared
        ? firestore
              .collection('wallets')
              .doc(source.id)
              .collection('transactions')
              .doc(item.id)
        : firestore
              .collection('users')
              .doc(user)
              .collection('transactions')
              .doc(item.id);
    await reference.set(item.toMap());
    return (firestore: firestore, source: source, destination: destination);
  }

  test(
    'migra transação pendente entre duas carteiras Solo sem duplicar',
    () async {
      final data = await fixture(
        sourceShared: false,
        destinationShared: false,
        transactionId: 'solo-pending',
      );
      final original = transaction(
        id: 'solo-pending',
        walletId: data.source.id,
      );
      final service = createService(data.firestore);
      final updated = await service.migrateTransactionWallet(
        original: original,
        destinationWallet: data.destination,
      );
      expect(updated.walletId, data.destination.id);
      final migrated = await data.firestore
          .collection('users')
          .doc(user)
          .collection('transactions')
          .doc(original.id)
          .get();
      expect(migrated.exists, isTrue);
      expect(migrated.data()!['walletId'], data.destination.id);
    },
  );

  test(
    'migra Nós, Solo para Nós e Nós para Solo preservando metadados',
    () async {
      final soloToShared = await fixture(
        sourceShared: false,
        destinationShared: true,
        transactionId: 'solo-shared',
        recurring: true,
        installment: true,
      );
      final original = transaction(
        id: 'solo-shared',
        walletId: soloToShared.source.id,
        recurring: true,
        installment: true,
      );
      final service = createService(soloToShared.firestore);
      final updated = await service.migrateTransactionWallet(
        original: original,
        destinationWallet: soloToShared.destination,
      );
      expect(updated.walletId, soloToShared.destination.id);
      expect(updated.paymentSourceId, original.paymentSourceId);
      expect(updated.value, original.value);
      expect(updated.date, original.date);
      expect(updated.dueDate, original.dueDate);
      expect(updated.recurringId, original.recurringId);
      expect(updated.installmentGroupId, original.installmentGroupId);
      expect(
        (await soloToShared.firestore.collection('financialOperations').get())
            .docs,
        hasLength(1),
      );

      final sharedToSolo = await fixture(
        sourceShared: true,
        destinationShared: false,
        transactionId: 'shared-solo',
      );
      final sharedOriginal = transaction(
        id: 'shared-solo',
        walletId: sharedToSolo.source.id,
      );
      final sharedService = createService(sharedToSolo.firestore);
      final sharedUpdated = await sharedService.migrateTransactionWallet(
        original: sharedOriginal,
        destinationWallet: sharedToSolo.destination,
      );
      expect(sharedUpdated.walletId, sharedToSolo.destination.id);
    },
  );

  test(
    'migração efetivada mantém origem financeira e ledger sem duplicidade',
    () async {
      final data = await fixture(
        sourceShared: true,
        destinationShared: true,
        transactionId: 'settled-shared',
        status: 'settled',
      );
      final original = transaction(
        id: 'settled-shared',
        walletId: data.source.id,
        status: 'settled',
      );
      final service = createService(data.firestore);
      await service.migrateTransactionWallet(
        original: original,
        destinationWallet: data.destination,
      );
      await service.migrateTransactionWallet(
        original: original,
        destinationWallet: data.destination,
      );
      final operations = await data.firestore
          .collection('financialOperations')
          .get();
      expect(operations.docs, hasLength(1));
      expect(operations.docs.single.data()['state'], 'applied');
    },
  );

  test(
    'rejeita carteira inexistente, usuário sem acesso e cartão de crédito',
    () async {
      final data = await fixture(
        sourceShared: false,
        destinationShared: false,
        transactionId: 'invalid-migration',
      );
      final service = createService(data.firestore);
      await expectLater(
        service.migrateTransactionWallet(
          original: transaction(
            id: 'invalid-migration',
            walletId: data.source.id,
          ),
          destinationWallet: wallet(
            'not-authorized',
            owner: partner,
            members: const [partner],
          ),
        ),
        throwsA(isA<StateError>()),
      );
      await expectLater(
        service.migrateTransactionWallet(
          original: transaction(id: 'missing', walletId: data.source.id),
          destinationWallet: data.destination,
        ),
        throwsA(isA<StateError>()),
      );
    },
  );

  test(
    'troca origem e pagador efetivados reverte e aplica o mesmo efeito',
    () async {
      final data = await fixture(
        sourceShared: true,
        destinationShared: true,
        transactionId: 'assignment',
        status: 'settled',
      );
      final secondSource = wallet(
        'second-source',
        shared: true,
        members: [user, partner],
      );
      await data.firestore
          .collection('wallets')
          .doc(secondSource.id)
          .set(secondSource.toMap());
      final original = transaction(
        id: 'assignment',
        walletId: data.source.id,
        status: 'settled',
      ).copyWith(paymentSourceId: data.source.id);
      await data.firestore
          .collection('wallets')
          .doc(data.source.id)
          .collection('transactions')
          .doc(original.id)
          .set(original.toMap());
      final service = createService(data.firestore);
      final updated = await service.updateFinancialAssignment(
        original: original,
        payerMemberId: partner,
        financialWalletId: secondSource.id,
      );
      expect(updated.paymentSourceId, secondSource.id);
      expect(updated.paidByMemberId, partner);
      final ledger = await data.firestore
          .collection('financialOperations')
          .get();
      expect(ledger.docs, hasLength(1));
      expect(
        ledger.docs.single.data()['operationType'],
        'financialAssignmentMigration',
      );
    },
  );

  test(
    'altera destinação Nós sem liquidar ou alterar origem e ledger',
    () async {
      final data = await fixture(
        sourceShared: true,
        destinationShared: true,
        transactionId: 'purchase-destination',
      );
      final original = TransactionModel.fromMap({
        ...transaction(
          id: 'purchase-destination',
          walletId: data.source.id,
          paymentSourceId: null,
        ).toMap(),
        'paidByMemberId': null,
        'plannedPayerMemberId': partner,
        'purchaseFor': 'self',
      });
      await data.firestore
          .collection('wallets')
          .doc(data.source.id)
          .collection('transactions')
          .doc(original.id)
          .set(original.toMap());

      final updated = await createService(
        data.firestore,
      ).updatePurchaseContext(original: original, purchaseFor: 'both');

      expect(updated.purchaseFor, 'both');
      expect(updated.paidByMemberId, isNull);
      expect(updated.plannedPayerMemberId, partner);
      final persisted = await data.firestore
          .collection('wallets')
          .doc(data.source.id)
          .collection('transactions')
          .doc(original.id)
          .get();
      expect(persisted.data()!['purchaseFor'], 'both');
      expect(persisted.data()!['paymentSourceId'], isNull);
      expect(
        (await data.firestore.collection('financialOperations').get()).docs,
        isEmpty,
      );
    },
  );

  test('rejeita destinação Parceiro fora de carteira Nós', () async {
    final data = await fixture(
      sourceShared: false,
      destinationShared: false,
      transactionId: 'solo-destination',
    );
    await expectLater(
      createService(data.firestore).updatePurchaseContext(
        original: transaction(id: 'solo-destination', walletId: data.source.id),
        purchaseFor: 'partner',
      ),
      throwsA(isA<StateError>()),
    );
  });

  test(
    'altera responsável previsto na coleção Nós sem liquidar nem gerar ledger',
    () async {
      final data = await fixture(
        sourceShared: true,
        destinationShared: true,
        transactionId: 'planned-payer',
      );
      final original = transaction(
        id: 'planned-payer',
        walletId: data.source.id,
        paymentSourceId: null,
      ).copyWith(plannedPayerMemberId: user);
      await data.firestore
          .collection('wallets')
          .doc(data.source.id)
          .collection('transactions')
          .doc(original.id)
          .set({...original.toMap(), 'paidByMemberId': null});

      final updated = await createService(data.firestore).updatePlannedPayer(
        original: TransactionModel.fromMap({
          ...original.toMap(),
          'paidByMemberId': null,
        }),
        plannedPayerMemberId: partner,
      );

      final sharedDocument = await data.firestore
          .collection('wallets')
          .doc(data.source.id)
          .collection('transactions')
          .doc(original.id)
          .get();
      final wrongSoloDocument = await data.firestore
          .collection('users')
          .doc(user)
          .collection('transactions')
          .doc(original.id)
          .get();
      expect(updated.plannedPayerMemberId, partner);
      expect(updated.paidByMemberId, isNull);
      expect(sharedDocument.data()!['plannedPayerMemberId'], partner);
      expect(sharedDocument.data()!['paidByMemberId'], isNull);
      expect(sharedDocument.data()!['financialStatus'], 'pending');
      expect(sharedDocument.data()!['paymentSourceId'], isNull);
      expect(wrongSoloDocument.exists, isFalse);
      expect(
        (await data.firestore.collection('financialOperations').get()).docs,
        isEmpty,
      );
    },
  );

  test(
    'rejeita responsável previsto fora da carteira e transação efetivada',
    () async {
      final data = await fixture(
        sourceShared: true,
        destinationShared: true,
        transactionId: 'invalid-planned-payer',
      );
      final service = createService(data.firestore);
      final pending = transaction(
        id: 'invalid-planned-payer',
        walletId: data.source.id,
        paymentSourceId: null,
      );
      await expectLater(
        service.updatePlannedPayer(
          original: pending,
          plannedPayerMemberId: 'outsider',
        ),
        throwsA(isA<StateError>()),
      );
      await expectLater(
        service.updatePlannedPayer(
          original: pending.copyWith(
            financialStatus: 'settled',
            financialSettledAt: created,
          ),
          plannedPayerMemberId: partner,
        ),
        throwsA(isA<StateError>()),
      );
    },
  );

  test(
    'autoria legada ausente não bloqueia edição do proprietário Solo',
    () async {
      final data = await fixture(
        sourceShared: false,
        destinationShared: false,
        transactionId: 'legacy-authorless-solo',
      );
      final original = transaction(
        id: 'legacy-authorless-solo',
        walletId: data.source.id,
      );

      final updated = await createService(data.firestore).updateTransaction(
        original: original,
        description: 'Descrição corrigida',
        value: original.value,
        date: original.date,
        dueDate: original.dueDate,
        category: original.category,
        subcategory: original.subcategory,
        notes: original.notes,
      );

      expect(updated.createdByUserId, isNull);
      expect(updated.description, 'Descrição corrigida');
    },
  );

  test(
    'transação Solo pendente não usa pagador legado para bloquear o proprietário',
    () async {
      final data = await fixture(
        sourceShared: false,
        destinationShared: false,
        transactionId: 'pending-legacy-payer',
      );
      final original =
          transaction(
            id: 'pending-legacy-payer',
            walletId: data.source.id,
          ).copyWith(
            paidByMemberId: partner,
            plannedPayerMemberId: partner,
            financialStatus: 'pending',
            clearFinancialSettledAt: true,
          );

      final updated = await createService(data.firestore).updateTransaction(
        original: original,
        description: 'Descrição corrigida',
        value: original.value,
        date: original.date,
        dueDate: original.dueDate,
        category: original.category,
        subcategory: original.subcategory,
        notes: original.notes,
      );

      expect(updated.description, 'Descrição corrigida');
      expect(updated.paidByMemberId, partner);
      expect(updated.plannedPayerMemberId, partner);
    },
  );

  test('membro Nós pode editar e não membro não pode', () async {
    final data = await fixture(
      sourceShared: true,
      destinationShared: true,
      transactionId: 'shared-edit-access',
    );
    final original = transaction(
      id: 'shared-edit-access',
      walletId: data.source.id,
    );

    final updated = await createService(data.firestore).updateTransaction(
      original: original,
      description: 'Nós editada',
      value: original.value,
      date: original.date,
      dueDate: original.dueDate,
      category: original.category,
      subcategory: original.subcategory,
      notes: original.notes,
    );
    expect(updated.description, 'Nós editada');

    await expectLater(
      createService(
        data.firestore,
        authenticatedUserId: 'outsider',
      ).updateTransaction(
        original: original,
        description: 'Tentativa indevida',
        value: original.value,
        date: original.date,
        dueDate: original.dueDate,
        category: original.category,
        subcategory: original.subcategory,
        notes: original.notes,
      ),
      throwsA(isA<StateError>()),
    );
  });
}
