import '../../../home/data/models/wallet_model.dart';
import '../../data/models/transaction_model.dart';
import '../../data/repositories/transaction_repository.dart';
import '../../domain/models/shared_transaction_confirmation_status.dart';
import '../../domain/purchase/services/balance_settlement_synchronizer.dart';
import '../../domain/services/pending_settlement_creation_store.dart';

class AcceptSharedTransactionUseCase {
  final TransactionRepository _transactionRepository;
  final BalanceSettlementSynchronizer _settlementSynchronizer;
  final PendingSettlementCreationStore _pendingStore;
  String lastSettlementReconciliationStatus = 'notRequired';

  AcceptSharedTransactionUseCase({
    required TransactionRepository transactionRepository,
    required BalanceSettlementSynchronizer settlementSynchronizer,
    PendingSettlementCreationStore pendingStore = const PendingSettlementCreationStore(),
  })  : _transactionRepository = transactionRepository,
        _settlementSynchronizer = settlementSynchronizer,
        _pendingStore = pendingStore;

  Future<TransactionModel> call({
    required TransactionModel transaction,
    required WalletModel wallet,
    required String respondingMemberId,
  }) async {
    lastSettlementReconciliationStatus = 'notRequired';
    final normalizedRespondingMemberId =
        respondingMemberId.trim();

    final persistedTransaction = await _getPersistedTransaction(
      transaction: transaction,
      wallet: wallet,
    );

    _validate(
      transaction: persistedTransaction,
      wallet: wallet,
      respondingMemberId: normalizedRespondingMemberId,
    );

    final uid = _transactionRepository.authenticatedUid;
    if (uid == null || uid.trim() != normalizedRespondingMemberId) {
      throw StateError('Sessão incompatível com o membro que confirma.');
    }
    final pending = PendingSettlementCreation(
      uid: uid,
      walletId: wallet.id,
      sourceKind: 'shared-acceptance',
      sourceKey: persistedTransaction.id,
      commands: [
        {
          'name': 'updateTransactionDetails',
          'payload': {
            'transactionId': persistedTransaction.id,
            'walletId': wallet.id,
            'shared': true,
            'patch': {'confirmationStatus': 'accepted'},
          },
        },
      ],
    );
    final previous = await _pendingStore.load(uid, wallet.id);
    if (previous != null &&
        (previous.sourceKind != pending.sourceKind ||
            previous.sourceKey != pending.sourceKey)) {
      throw StateError('Há uma operação anterior sem resultado confirmado. Atualize os acertos.');
    }

    if (persistedTransaction.confirmationStatus.isAccepted) {
      return persistedTransaction;
    }

    if (persistedTransaction.confirmationStatus.isRejected) {
      throw StateError(
        'A despesa compartilhada já foi recusada e não pode ser aceita.',
      );
    }

    final acceptedTransaction = persistedTransaction.copyWith(
      confirmationStatus:
          SharedTransactionConfirmationStatus.accepted,
      confirmationResolvedAt: DateTime.now(),
      confirmationRespondedByMemberId:
          normalizedRespondingMemberId,
    );

    // Persist the exact replay payload before the backend can commit acceptance.
    await _pendingStore.stage(pending);

    try {
      await _transactionRepository.updateTransaction(
        acceptedTransaction,
        wallet: wallet,
      );
    } catch (_) {
      throw StateError('O resultado da confirmação ainda não foi verificado. Atualize os acertos antes de tentar novamente.');
    }

    try {
      lastSettlementReconciliationStatus = await _settlementSynchronizer.synchronize(
        walletId: wallet.id,
        sourceKind: 'shared-acceptance',
        sourceKey: acceptedTransaction.id,
      );
      await _pendingStore.clear(pending);
    } catch (_) {
      // The acceptance has already committed. Its projection remains recoverable.
      lastSettlementReconciliationStatus = 'unknown';
    }

    return acceptedTransaction;
  }


  Future<TransactionModel> _getPersistedTransaction({
    required TransactionModel transaction,
    required WalletModel wallet,
  }) async {
    final transactions = await _transactionRepository
        .getTransactionsByWallet(wallet.id, wallet: wallet);

    for (final persistedTransaction in transactions) {
      if (persistedTransaction.id == transaction.id) {
        return persistedTransaction;
      }
    }

    throw StateError('A transação compartilhada não foi encontrada.');
  }

  void _validate({
    required TransactionModel transaction,
    required WalletModel wallet,
    required String respondingMemberId,
  }) {
    if (!wallet.isShared) {
      throw StateError(
        'A confirmação bilateral exige uma carteira compartilhada.',
      );
    }

    if (transaction.walletId.trim() != wallet.id.trim()) {
      throw StateError(
        'A transação não pertence à carteira compartilhada informada.',
      );
    }

    if (respondingMemberId.isEmpty) {
      throw StateError(
        'O membro responsável pela confirmação não foi informado.',
      );
    }

    if (!wallet.memberIds.contains(respondingMemberId)) {
      throw StateError(
        'O membro informado não pertence à carteira compartilhada.',
      );
    }

    if (!transaction.isSharedExpense) {
      throw StateError(
        'Somente despesas compartilhadas podem ser confirmadas.',
      );
    }

    final payerMemberId = transaction.paidByMemberId?.trim();

    if (payerMemberId == null || payerMemberId.isEmpty) {
      throw StateError(
        'Não foi possível identificar o autor da despesa compartilhada.',
      );
    }

    if (payerMemberId == respondingMemberId) {
      throw StateError(
        'O autor da despesa não pode confirmar a própria solicitação.',
      );
    }
  }
}
