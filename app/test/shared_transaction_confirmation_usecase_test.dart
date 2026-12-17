import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:app/features/home/data/models/wallet_model.dart';
import 'package:app/features/transactions/data/models/transaction_model.dart';
import 'package:app/features/transactions/data/repositories/balance_settlement_repository.dart';
import 'package:app/features/transactions/data/repositories/transaction_repository.dart';
import 'package:app/features/transactions/domain/models/shared_transaction_confirmation_status.dart';
import 'package:app/features/transactions/domain/purchase/services/balance_settlement_synchronizer.dart';
import 'package:app/features/transactions/domain/services/pending_settlement_creation_store.dart';
import 'package:app/features/transactions/transaction/usecases/accept_shared_transaction_usecase.dart';
import 'package:app/features/transactions/transaction/usecases/reject_shared_transaction_usecase.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  MockFirebaseAuth auth(String userId) => MockFirebaseAuth(
        mockUser: MockUser(uid: userId),
        signedIn: true,
      );

  final wallet = WalletModel(
    id: 'shared-wallet',
    name: 'Casa',
    balance: 0,
    type: WalletType.shared,
    ownerId: 'aline',
    memberIds: const ['aline', 'matheus'],
  );

  TransactionModel pendingTransaction() => TransactionModel(
        id: 'transaction-1',
        description: 'Mercado',
        value: 100,
        type: 'expense',
        date: DateTime(2026, 8, 25),
        walletId: wallet.id,
        paidByMemberId: 'aline',
        purchaseFor: 'both',
        splitType: 'equal',
        memberShares: const {'aline': 50, 'matheus': 50},
        confirmationStatus: SharedTransactionConfirmationStatus.pending,
        category: 'Mercado',
        subcategory: 'Geral',
      );

  Future<TransactionRepository> pendingRepository(
    FakeFirebaseFirestore firestore,
    {bool loseResponseAfterCommit = false,
    bool failBeforeCommit = false,
    List<Map<String, dynamic>>? sentPayloads}
  ) async {
    final original = pendingTransaction().copyWith(createdByUserId: 'aline');
    await firestore.doc('wallets/${wallet.id}/transactions/${original.id}')
        .set(original.toMap());
    return TransactionRepository(
      firestore: firestore,
      auth: auth('matheus'),
      financialCallable: (name, payload) async {
        sentPayloads?.add(Map<String, dynamic>.from(payload));
        expect(name, 'updateTransactionDetails');
        expect(payload['shared'], true);
        expect(payload['walletId'], wallet.id);
        final patch = Map<String, dynamic>.from(payload['patch'] as Map);
        expect(patch.keys, ['confirmationStatus']);
        final reference = firestore.doc(
          'wallets/${wallet.id}/transactions/${payload['transactionId']}',
        );
        final current = (await reference.get()).data()!;
        final status = current['confirmationStatus'];
        if (status == patch['confirmationStatus']) {
          return {'transaction': current};
        }
        if (status != 'pending') {
          throw StateError('A confirmação já foi resolvida.');
        }
        if (failBeforeCommit) {
          throw StateError('Falha anterior ao commit.');
        }
        final decision = {
          'confirmationStatus': patch['confirmationStatus'],
          'confirmationRespondedByMemberId': 'matheus',
          'confirmationResolvedAt': DateTime.utc(2026, 8, 26).toIso8601String(),
        };
        await reference.update(decision);
        if (loseResponseAfterCommit) {
          throw StateError('Resposta perdida depois do commit.');
        }
        return {'transaction': {...current, ...decision}};
      },
    );
  }

  AcceptSharedTransactionUseCase acceptUseCase(
    FakeFirebaseFirestore firestore,
    TransactionRepository repository,
  ) {
    return AcceptSharedTransactionUseCase(
      transactionRepository: repository,
      settlementSynchronizer: BalanceSettlementSynchronizer(
        reconcile: (_, __, ___) async => {'status': 'applied'},
        transactionRepository: repository,
        settlementRepository: BalanceSettlementRepository(
          firestore: firestore,
          auth: auth('matheus'),
        ),
      ),
    );
  }

  test('repetir aceite preserva a decisão persistida', () async {
    final firestore = FakeFirebaseFirestore();
    final repository = await pendingRepository(firestore);
    final accept = acceptUseCase(firestore, repository);
    final original = pendingTransaction();

    final accepted = await accept(
      transaction: original,
      wallet: wallet,
      respondingMemberId: 'matheus',
    );
    final persisted = (await repository.getTransactionsByWallet(
      wallet.id, wallet: wallet,
    )).single;
    final repeated = await accept(
      transaction: original,
      wallet: wallet,
      respondingMemberId: 'matheus',
    );

    expect(accepted.confirmationStatus, persisted.confirmationStatus);
    expect(repeated.confirmationStatus, persisted.confirmationStatus);
    expect(
      repeated.confirmationResolvedAt,
      persisted.confirmationResolvedAt,
    );
    expect(
      repeated.confirmationRespondedByMemberId,
      persisted.confirmationRespondedByMemberId,
    );
  });

  test('aceite grava identidade antes do commit e limpa após reconciliação', () async {
    final firestore = FakeFirebaseFirestore();
    final repository = await pendingRepository(firestore);
    final accept = acceptUseCase(firestore, repository);
    const store = PendingSettlementCreationStore();
    await accept(transaction: pendingTransaction(), wallet: wallet,
      respondingMemberId: 'matheus');
    expect(await store.load('matheus', wallet.id), isNull);
    final persisted = (await repository.getTransactionsByWallet(
      wallet.id, wallet: wallet)).single;
    expect(persisted.confirmationStatus.isAccepted, isTrue);
  });

  test('resposta perdida preserva comando e recuperação usa mesmo payload', () async {
    final firestore = FakeFirebaseFirestore();
    final payloads = <Map<String, dynamic>>[];
    final repository = await pendingRepository(firestore,
      loseResponseAfterCommit: true, sentPayloads: payloads);
    final accept = acceptUseCase(firestore, repository);
    const store = PendingSettlementCreationStore();

    await expectLater(accept(transaction: pendingTransaction(), wallet: wallet,
      respondingMemberId: 'matheus'), throwsStateError);
    final pending = await store.load('matheus', wallet.id);
    expect(pending, isNotNull);
    expect(pending!.sourceKind, 'shared-acceptance');
    expect(pending.sourceKey, 'transaction-1');
    expect(pending.commands.single['payload'], payloads.single);
    final before = (await repository.getTransactionsByWallet(wallet.id,
      wallet: wallet)).single;
    expect(before.confirmationStatus.isAccepted, isTrue);

    final replayed = <Map<String, dynamic>>[];
    final status = await store.recover(pending, currentUid: () => 'matheus',
      callable: (name, payload) async {
        if (name == 'reconcileSharedSettlementSource') {
          return {'status': 'applied'};
        }
        expect(name, 'updateTransactionDetails');
        replayed.add(payload);
        return {'transaction': before.toMap()};
      });
    expect(status, 'applied');
    expect(replayed.single, payloads.single);
    expect(await store.load('matheus', wallet.id), isNull);
    final after = (await repository.getTransactionsByWallet(wallet.id,
      wallet: wallet)).single;
    expect(after.confirmationStatus, before.confirmationStatus);
    expect(after.confirmationResolvedAt, before.confirmationResolvedAt);
  });

  test('falha anterior ao commit mantém a identidade e não altera a transação', () async {
    final firestore = FakeFirebaseFirestore();
    final repository = await pendingRepository(firestore,
      failBeforeCommit: true);
    final accept = acceptUseCase(firestore, repository);
    const store = PendingSettlementCreationStore();
    await expectLater(accept(transaction: pendingTransaction(), wallet: wallet,
      respondingMemberId: 'matheus'), throwsStateError);
    final pending = await store.load('matheus', wallet.id);
    expect(pending?.sourceKey, 'transaction-1');
    final persisted = (await repository.getTransactionsByWallet(wallet.id,
      wallet: wallet)).single;
    expect(persisted.confirmationStatus.isPending, isTrue);
  });

  test('falha de reconciliação preserva aceite e comando recuperável', () async {
    final firestore = FakeFirebaseFirestore();
    final repository = await pendingRepository(firestore);
    final accept = AcceptSharedTransactionUseCase(
      transactionRepository: repository,
      settlementSynchronizer: BalanceSettlementSynchronizer(
        reconcile: (_, __, ___) => throw StateError('Rede indisponível')),
    );
    final result = await accept(transaction: pendingTransaction(),
      wallet: wallet, respondingMemberId: 'matheus');
    expect(result.confirmationStatus.isAccepted, isTrue);
    expect(accept.lastSettlementReconciliationStatus, 'unknown');
    const store = PendingSettlementCreationStore();
    expect((await store.load('matheus', wallet.id))?.sourceKey,
      'transaction-1');
  });

  test('decisão oposta após aceite é bloqueada', () async {
    final firestore = FakeFirebaseFirestore();
    final repository = await pendingRepository(firestore);
    final original = pendingTransaction();
    final accept = acceptUseCase(firestore, repository);
    final reject = RejectSharedTransactionUseCase(
      transactionRepository: repository,
    );

    await accept(
      transaction: original,
      wallet: wallet,
      respondingMemberId: 'matheus',
    );

    await expectLater(
      reject(
        transaction: original,
        wallet: wallet,
        respondingMemberId: 'matheus',
      ),
      throwsStateError,
    );
  });

  test('membro inválido não pode responder à confirmação', () async {
    final firestore = FakeFirebaseFirestore();
    final repository = await pendingRepository(firestore);
    final reject = RejectSharedTransactionUseCase(
      transactionRepository: repository,
    );

    await expectLater(
      reject(
        transaction: pendingTransaction(),
        wallet: wallet,
        respondingMemberId: 'externo',
      ),
      throwsStateError,
    );
  });
}
