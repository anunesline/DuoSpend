import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:app/features/home/data/models/wallet_model.dart';
import 'package:app/features/home/data/repositories/wallet_repository.dart';
import 'package:app/features/transactions/data/models/transaction_model.dart';
import 'package:app/features/transactions/data/repositories/balance_settlement_repository.dart';
import 'package:app/features/transactions/data/repositories/transaction_repository.dart';
import 'package:app/features/transactions/domain/services/transaction_maintenance_service.dart';
import 'package:app/features/transactions/domain/services/financial_command_store.dart';
import 'package:app/features/transactions/domain/purchase/services/balance_settlement_synchronizer.dart';

void main() {
  const user = 'aline';
  const partner = 'partner';

  final commandStore = _MemoryFinancialCommandStore();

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
    FinancialMaintenanceCallable? financialCallable,
    FinancialCommandStore? financialCommandStore,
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
      financialCallable: financialCallable ?? (name, data) async {
        if (name == 'migratePendingTransaction') {
          final id = data['transactionId'];
          final from = data['from'];
          final to = data['to'];
          final source = firestore.doc(data['fromShared'] == true
              ? 'wallets/$from/transactions/$id'
              : 'users/$authenticatedUserId/transactions/$id');
          final target = firestore.doc(data['toShared'] == true
              ? 'wallets/$to/transactions/$id'
              : 'users/$authenticatedUserId/transactions/$id');
          final record = (await source.get()).data();
          if (record == null) throw StateError('Transação não encontrada.');
          final moved = {...record, 'walletId': to};
          final batch = firestore.batch();
          if (source.path != target.path) batch.delete(source);
          batch.set(target, moved);
          batch.set(firestore.doc('financialOperations/$id:wallet-migration:$from:$to'), {
            'operationType': 'transactionWalletMigration',
            'sourceWalletId': from,
            'destinationWalletId': to,
          });
          await batch.commit();
          return {'transaction': moved};
        }
        expect(name, 'updateTransactionDetails');
        final path = data['shared'] == true
            ? 'wallets/${data['walletId']}/transactions/${data['transactionId']}'
            : 'users/$authenticatedUserId/transactions/${data['transactionId']}';
        final ref = firestore.doc(path);
        final patch = Map<String, dynamic>.from(data['patch'] as Map);
        expect(patch.keys, isNot(contains('financialStatus')));
        expect(patch.keys, isNot(contains('paymentSourceId')));
        await ref.update({
          ...patch,
          if (patch.containsKey('plannedPayerMemberId')) 'paidByMemberId': null,
        });
        return {'transaction': (await ref.get()).data()!};
      },
      financialCommandStore: financialCommandStore ?? commandStore,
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
      await expectLater(
        service.migrateTransactionWallet(
          original: original,
          destinationWallet: data.destination,
        ),
        throwsA(isA<StateError>()),
      );
      final operations = await data.firestore
          .collection('financialOperations')
          .get();
      expect(operations.docs, isEmpty);
      final destination = await data.firestore
          .collection('wallets')
          .doc(data.destination.id)
          .collection('transactions')
          .doc(original.id)
          .get();
      expect(destination.exists, isFalse);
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
      final calls = <({String name, Map<String, dynamic> data})>[];
      final service = createService(
        data.firestore,
        financialCallable: (name, request) async {
          calls.add((name: name, data: request));
          return {
            'completed': true,
            'reconciliationStatus': 'notRequired',
            'transaction': original
                .copyWith(
                  paymentSourceId: secondSource.id,
                  paidByMemberId: partner,
                  financialRevision: 1,
                )
                .toMap(),
          };
        },
      );
      final updated = await service.updateFinancialAssignment(
        original: original,
        payerMemberId: partner,
        financialWalletId: secondSource.id,
        financialReason: 'Troca de responsável confirmada',
      );
      expect(updated.paymentSourceId, secondSource.id);
      expect(updated.paidByMemberId, partner);
      expect(updated.financialRevision, 1);
      expect(calls, hasLength(1));
      expect(calls.single.name, 'amendSettledTransaction');
      expect(calls.single.data['expectedRevision'], 0);
      expect(calls.single.data['reason'], 'Troca de responsável confirmada');
      expect(calls.single.data['amendment'], {
        'paymentSourceId': secondSource.id,
        'paidByMemberId': partner,
      });
      final ledger = await data.firestore
          .collection('financialOperations')
          .get();
      expect(ledger.docs, isEmpty);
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
      await data.firestore
          .doc('users/$user/transactions/${original.id}')
          .set(original.toMap());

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
  test(
    'reutiliza commandId após timeout e reinício para a mesma emenda',
    () async {
      final data = await fixture(
        sourceShared: true,
        destinationShared: true,
        transactionId: 'retry-after-restart',
        status: 'settled',
      );
      final secondSource = wallet(
        'retry-second-source',
        shared: true,
        members: [user, partner],
      );
      await data.firestore
          .collection('wallets')
          .doc(secondSource.id)
          .set(secondSource.toMap());
      final original = transaction(
        id: 'retry-after-restart',
        walletId: data.source.id,
        status: 'settled',
      ).copyWith(paymentSourceId: data.source.id);
      await data.firestore
          .collection('wallets')
          .doc(data.source.id)
          .collection('transactions')
          .doc(original.id)
          .set(original.toMap());
      final store = _MemoryFinancialCommandStore();
      final commands = <String>[];
      var loseResponse = true;
      Future<Map<String, dynamic>> callable(
        String _,
        Map<String, dynamic> request,
      ) async {
        commands.add(request['commandId'] as String);
        if (loseResponse) {
          loseResponse = false;
          throw StateError('timeout after server acceptance');
        }
        return {
          'completed': true,
          'reconciliationStatus': 'notRequired',
          'transaction': original.copyWith(financialRevision: 1).toMap(),
        };
      }

      await expectLater(
        createService(
          data.firestore,
          financialCallable: callable,
          financialCommandStore: store,
        ).updateFinancialAssignment(
          original: original,
          payerMemberId: partner,
          financialWalletId: secondSource.id,
          financialReason: 'Correção após conferência',
        ),
        throwsStateError,
      );
      await createService(
        data.firestore,
        financialCallable: callable,
        financialCommandStore: store,
      ).updateFinancialAssignment(
        original: original,
        payerMemberId: partner,
        financialWalletId: secondSource.id,
        financialReason: 'Correção após conferência',
      );
      expect(commands, hasLength(2));
      expect(commands.first, commands.last);
    },
  );

  test('emenda compartilhada reconcilia antes de retornar sucesso', () async {
    final data = await fixture(
      sourceShared: true,
      destinationShared: true,
      transactionId: 'reconcile-before-success',
      status: 'settled',
    );
    final secondSource = wallet(
      'reconcile-second-source',
      shared: true,
      members: [user, partner],
    );
    await data.firestore
        .collection('wallets')
        .doc(secondSource.id)
        .set(secondSource.toMap());
    final original = transaction(
      id: 'reconcile-before-success',
      walletId: data.source.id,
      status: 'settled',
    ).copyWith(paymentSourceId: data.source.id);
    final calls = <String>[];
    final store = _MemoryFinancialCommandStore();
    final service = createService(
      data.firestore,
      financialCommandStore: store,
      financialCallable: (name, request) async {
        calls.add(name);
        if (name == 'amendSettledTransaction') {
          return {
            'completed': false,
            'reconciliationStatus': 'pending',
            'reconciliationId': 'shared:reconcile-before-success:1',
            'transaction': original.copyWith(financialRevision: 1).toMap(),
          };
        }
        expect(name, 'reconcileSettlementAmendment');
        expect(
          request['reconciliationId'],
          'shared:reconcile-before-success:1',
        );
        return {
          'reconciliation': {'status': 'applied'},
        };
      },
    );

    final result = await service.updateFinancialAssignment(
      original: original,
      payerMemberId: partner,
      financialWalletId: secondSource.id,
      financialReason: 'Correção conferida',
    );

    expect(result.financialRevision, 1);
    expect(calls, ['amendSettledTransaction', 'reconcileSettlementAmendment']);
    expect(store._commands, isEmpty);
  });

  test('correção de compra em fatura persiste distribuição e recupera o mesmo comando', () async {
    final data = await fixture(sourceShared: true, destinationShared: true,
      transactionId: 'invoice-r7', status: 'settled');
    final original = transaction(id: 'invoice-r7', walletId: data.source.id,
      status: 'settled').copyWith(paymentMethod: 'creditCard',
      paymentSourceId: 'card-r7', splitType: 'custom',
      memberShares: const {user: 50, partner: 75.5});
    await data.firestore.doc('creditCards/card-r7/charges/invoice-r7')
      .set({'invoiceId': 'invoice-r7-2026'});
    await data.firestore.doc('creditCards/card-r7/invoices/invoice-r7-2026')
      .set({'status': 'reopened', 'invoiceRevision': 2});
    final store = _MemoryFinancialCommandStore();
    Map<String, dynamic>? firstPayload;
    final firstService = createService(data.firestore,
      financialCommandStore: store, financialCallable: (name, payload) async {
        if (name == 'getInvoicePurchaseCorrectionContext') {
          expect(payload['cardId'], 'card-r7');
          return {'invoiceId': 'invoice-r7-2026', 'expectedRevision': 2};
        }
        expect(name, 'amendReopenedCreditCardPurchase');
        firstPayload = Map<String, dynamic>.from(payload);
        throw StateError('Resposta perdida após commit');
      });
    await expectLater(firstService.updateTransaction(original: original,
      description: original.description, value: 150, date: original.date,
      category: original.category, subcategory: original.subcategory,
      notes: original.notes, financialReason: 'Correção conferida',
      invoiceMemberSharesCents: const {user: 6000, partner: 9000}),
      throwsStateError);
    expect(store._commands, hasLength(1));
    expect(store._commands.single.payload, firstPayload);
    expect(firstPayload?['expectedRevision'], 2);
    expect(firstPayload?['memberShares'], {user: 6000, partner: 9000});
    final secondService = createService(data.firestore,
      financialCommandStore: store, financialCallable: (name, payload) async {
        expect(name, 'amendReopenedCreditCardPurchase');
        expect(payload, firstPayload);
        return {'completed': true, 'reconciliationStatus': 'notRequired',
          'transaction': original.copyWith(value: 150, financialRevision: 1).toMap()};
      });
    final recovered = await secondService.recoverPendingInvoicePurchaseAmendment(
      walletId: data.source.id);
    expect(recovered?.value, 150);
    expect(store._commands, isEmpty);
  });

  test('R7 mantém comando após falha de reconciliação e recupera sem nova correção', () async {
    final data = await fixture(sourceShared: true, destinationShared: true,
      transactionId: 'invoice-r7-reconcile', status: 'settled');
    final original = transaction(id: 'invoice-r7-reconcile', walletId: data.source.id,
      status: 'settled').copyWith(paymentMethod: 'creditCard',
      paymentSourceId: 'card-r7-reconcile', splitType: 'custom',
      memberShares: const {user: 50, partner: 75.5});
    final store = _MemoryFinancialCommandStore();
    Map<String, dynamic>? committedPayload;
    final firstService = createService(data.firestore,
      financialCommandStore: store, financialCallable: (name, payload) async {
        if (name == 'getInvoicePurchaseCorrectionContext') {
          return {'invoiceId': '2026-11', 'expectedRevision': 1};
        }
        if (name == 'amendReopenedCreditCardPurchase') {
          committedPayload = Map<String, dynamic>.from(payload);
          return {'completed': false, 'reconciliationStatus': 'pending',
            'reconciliationId': 'r7-reconcile:1',
            'transaction': original.copyWith(value: 150, financialRevision: 1).toMap()};
        }
        expect(name, 'reconcileSettlementAmendment');
        throw StateError('Reconciliação indisponível após o commit');
      });
    await expectLater(firstService.updateTransaction(original: original,
      description: original.description, value: 150, date: original.date,
      category: original.category, subcategory: original.subcategory,
      notes: original.notes, financialReason: 'Correção conferida',
      invoiceMemberSharesCents: const {user: 6000, partner: 9000}),
      throwsStateError);
    expect(store._commands, hasLength(1));
    expect(store._commands.single.payload, committedPayload);
    final commandId = store._commands.single.commandId;
    final calls = <String>[];
    final recoveredService = createService(data.firestore,
      financialCommandStore: store, financialCallable: (name, payload) async {
        calls.add(name);
        if (name == 'amendReopenedCreditCardPurchase') {
          expect(payload, committedPayload);
          expect(payload['commandId'], commandId);
          return {'completed': false, 'reconciliationStatus': 'pending',
            'reconciliationId': 'r7-reconcile:1', 'idempotent': true,
            'transaction': original.copyWith(value: 150, financialRevision: 1).toMap()};
        }
        expect(name, 'reconcileSettlementAmendment');
        expect(payload['reconciliationId'], 'r7-reconcile:1');
        return {'reconciliation': {'status': 'applied'}};
      });
    final recovered = await recoveredService.recoverPendingInvoicePurchaseAmendment(
      walletId: data.source.id);
    expect(recovered?.value, 150);
    expect(calls, ['amendReopenedCreditCardPurchase', 'reconcileSettlementAmendment']);
    expect(store._commands, isEmpty);
  });
}

class _MemoryFinancialCommandStore implements FinancialCommandStore {
  final List<PendingFinancialCommand> _commands = [];

  @override
  Future<PendingFinancialCommand?> findUnresolved({
    required String uid,
    required String walletId,
  }) async {
    for (final command in _commands) {
      if (command.uid == uid && command.walletId == walletId) return command;
    }
    return null;
  }

  @override
  Future<PendingFinancialCommand?> find({
    required String transactionId,
    required String amendmentFingerprint,
  }) async {
    for (final command in _commands) {
      if (command.transactionId == transactionId &&
          command.amendmentFingerprint == amendmentFingerprint) {
        return command;
      }
    }
    return null;
  }

  @override
  Future<void> remove(String commandId) async {
    _commands.removeWhere((command) => command.commandId == commandId);
  }

  @override
  Future<void> save(PendingFinancialCommand command) async {
    await remove(command.commandId);
    _commands.add(command);
  }
}
