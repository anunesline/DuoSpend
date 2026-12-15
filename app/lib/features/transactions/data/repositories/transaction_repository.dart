import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_functions/cloud_functions.dart';

import '../../../home/data/models/wallet_model.dart';
import '../models/transaction_model.dart';
import '../../domain/services/pending_settlement_creation_store.dart';

typedef FinancialCallable = Future<Map<String, dynamic>> Function(
  String name,
  Map<String, dynamic> payload,
);

class TransactionRepository {
  final FirebaseFirestore _firestore;
  final FirebaseAuth _auth;
  final FinancialCallable? _financialCallable;
  final PendingSettlementCreationStore _pendingCreationStore;
  String? get authenticatedUid => _auth.currentUser?.uid;

  TransactionRepository({
    FirebaseFirestore? firestore,
    FirebaseAuth? auth,
    this._financialCallable,
    this._pendingCreationStore = const PendingSettlementCreationStore(),
  }) : _firestore = firestore ?? FirebaseFirestore.instance,
       _auth = auth ?? FirebaseAuth.instance;

  Future<Map<String, dynamic>> _callFinancialFunction(
    String name,
    Map<String, dynamic> payload,
  ) async {
    final callable = _financialCallable;
    if (callable != null) return callable(name, payload);
    final result = await FirebaseFunctions.instance
        .httpsCallable(name)
        .call(payload);
    return Map<String, dynamic>.from(result.data as Map);
  }

  Future<void> addTransaction(
    TransactionModel transaction, {
    WalletModel? wallet,
  }) => addTransactions([transaction], wallet: wallet);

  Future<void> addTransactions(
    List<TransactionModel> transactions, {
    WalletModel? wallet,
  }) async {
    if (transactions.isEmpty) return;
    final uid = _requireAuthenticatedUser().uid;
    await _callFinancialFunction('createUnpostedTransactions', {
      'sharedWalletId': wallet?.isShared == true ? wallet!.id : null,
      'transactions': transactions.map((item) {
        final author = item.createdByUserId?.trim();
        return item.copyWith(
          createdByUserId: author == null || author.isEmpty ? uid : author,
        ).toMap();
      }).toList(),
    });
  }

  Future<List<TransactionModel>> createTransactionsWithFinancialImpact(
    List<TransactionModel> transactions, {
    required WalletModel transactionWallet,
    required WalletModel financialWallet,
  }) async {
    if (transactions.isEmpty) return const <TransactionModel>[];
    final user = _requireAuthenticatedUser();
    final data = await _callFinancialFunction(
      'createFinancialTransactions',
      {
        'transactionWalletId': transactionWallet.id,
        'financialWalletId': financialWallet.id,
        'transactions': transactions
            .map(
              (item) => item
                  .copyWith(
                    createdByUserId:
                        item.createdByUserId?.trim().isNotEmpty == true
                        ? item.createdByUserId!.trim()
                        : user.uid,
                  )
                  .toMap(),
            )
            .toList(),
      },
    );
    return (data['transactions'] as List)
        .map(
          (item) => TransactionModel.fromMap(
            Map<String, dynamic>.from(item as Map),
          ),
        )
        .toList(growable: false);
  }

  Future<TransactionModel> settleFinancialObligation({
    required TransactionModel obligation,
    required WalletModel transactionWallet,
    required WalletModel financialWallet,
    DateTime? settledAt,
  }) async {
    _requireAuthenticatedUser();
    final data = await _callFinancialFunction(
      'settleFinancialObligation',
      {
        'transactionId': obligation.id,
        'transactionWalletId': transactionWallet.id,
        'financialWalletId': financialWallet.id,
        'settledAt': settledAt?.toIso8601String(),
      },
    );
    return TransactionModel.fromMap(
      Map<String, dynamic>.from(data['transaction'] as Map),
    );
  }

  Future<TransactionModel> reverseSettledTransaction({
    required TransactionModel transaction,
    required WalletModel transactionWallet,
  }) async {
    _requireAuthenticatedUser();
    final data = await _callFinancialFunction(
      'reverseSettledTransaction',
      {
        'transactionId': transaction.id,
        'transactionWalletId': transactionWallet.id,
      },
    );
    return TransactionModel.fromMap(
      Map<String, dynamic>.from(data['transaction'] as Map),
    );
  }

  /// Materializa e liquida uma única ocorrência futura de uma recorrência.
  /// O [occurrenceId] é a chave determinística já exibida pelo Calendário.
  Future<TransactionModel> settleRecurringOccurrence({
    required TransactionModel recurringTemplate,
    required String occurrenceId,
    required DateTime occurrenceDate,
    required WalletModel transactionWallet,
    required WalletModel financialWallet,
    DateTime? settledAt,
  }) async {
    final uid = _requireAuthenticatedUser().uid;
    final expected = <String, dynamic>{
      'occurrenceId': occurrenceId.trim(),
      'occurrenceDate': occurrenceDate.toIso8601String(),
      'recurringTemplateId': recurringTemplate.id,
      'transactionWalletId': transactionWallet.id,
      'financialWalletId': financialWallet.id,
    };
    PendingSettlementCreation? pending;
    Map<String, dynamic> payload;
    if (transactionWallet.isShared) {
      final previous = await _pendingCreationStore.load(uid, transactionWallet.id);
      if (previous != null) {
        if (previous.sourceKind != 'recurring-settlement' ||
            previous.sourceKey != occurrenceId.trim() ||
            previous.commands.length != 1 ||
            previous.commands.single['name'] != 'settleRecurringOccurrence') {
          throw StateError('Há outra operação financeira sem resultado confirmado. Atualize os acertos.');
        }
        payload = Map<String, dynamic>.from(
            previous.commands.single['payload'] as Map);
        if (expected.entries.any((entry) => payload[entry.key] != entry.value)) {
          throw StateError('A operação pendente possui dados diferentes. Atualize os acertos.');
        }
        pending = previous;
      } else {
        payload = {...expected,
          'settledAt': (settledAt ?? DateTime.now().toUtc()).toIso8601String()};
        pending = PendingSettlementCreation(uid: uid,
          walletId: transactionWallet.id, sourceKind: 'recurring-settlement',
          sourceKey: occurrenceId.trim(), commands: [
            {'name': 'settleRecurringOccurrence', 'payload': payload},
          ]);
      }
      await _pendingCreationStore.stage(pending);
    } else {
      payload = {...expected, 'settledAt': settledAt?.toIso8601String()};
    }
    Map<String, dynamic> data;
    try {
      data = await _callFinancialFunction('settleRecurringOccurrence', payload);
    } catch (_) {
      if (pending != null) {
        throw StateError('O resultado da ocorrência ainda não foi confirmado. '
            'Atualize os acertos antes de tentar outra operação.');
      }
      rethrow;
    }
    if (pending != null) {
      if (data['reconciliationStatus'] == 'notRequired') {
        await _pendingCreationStore.clear(pending);
      } else {
        try {
          await _pendingCreationStore.recover(pending,
            callable: _callFinancialFunction,
            currentUid: () => authenticatedUid);
        } catch (_) {
          throw StateError('A ocorrência foi registrada, mas a reconciliação '
              'ainda não foi confirmada. Atualize os acertos.');
        }
      }
    }
    return TransactionModel.fromMap(
      Map<String, dynamic>.from(data['transaction'] as Map),
    );
  }

  Future<void> updateTransaction(
    TransactionModel transaction, {
    WalletModel? wallet,
  }) async {
    final user = _requireAuthenticatedUser();

    if (wallet == null || !wallet.isShared) {
      await _updateDetails(transaction, shared: false, actor: user.uid);

      return;
    }

    _validateSharedWalletAccess(wallet: wallet, userId: user.uid);

    if (transaction.walletId.trim() != wallet.id.trim()) {
      throw Exception(
        'A transação não pertence à carteira compartilhada informada.',
      );
    }

    await _updateDetails(transaction, shared: true, actor: user.uid);
  }

  Future<void> _updateDetails(TransactionModel transaction, {
    required bool shared,
    required String actor,
  }) async {
    final data = transaction.toMap();
    final confirm = shared && transaction.confirmationRespondedByMemberId == actor &&
        transaction.confirmationStatus.isResolved;
    final fields = [
      'description', 'category', 'subcategory', 'notes',
      if (transaction.isFinanciallyPending) ...['date', 'dueDate', 'value'],
      if (transaction.isRecurring) ...['recurringFrequency', 'recurringStartDate',
        'recurringEndDate', 'recurringNeverEnds'],
    ];
    await _callFinancialFunction('updateTransactionDetails', {
      'transactionId': transaction.id,
      'walletId': transaction.walletId,
      'shared': shared,
      'patch': confirm
          ? {'confirmationStatus': transaction.confirmationStatus.value}
          : {for (final key in fields) key: data[key]},
    });
  }

  Future<List<TransactionModel>> getTransactions() async {
    final user = _auth.currentUser;

    if (user == null) {
      return [];
    }

    return _getTransactionsFromReference(
      _individualTransactionsReference(user.uid),
    );
  }

  Future<List<TransactionModel>> getTransactionsByWallet(
    String walletId, {
    WalletModel? wallet,
  }) async {
    final user = _auth.currentUser;

    if (user == null) {
      return [];
    }

    final normalizedWalletId = walletId.trim();

    if (normalizedWalletId.isEmpty) {
      return [];
    }

    if (wallet != null && wallet.isShared) {
      _validateSharedWalletAccess(wallet: wallet, userId: user.uid);

      if (wallet.id.trim() != normalizedWalletId) {
        throw Exception(
          'A carteira informada não corresponde ao walletId solicitado.',
        );
      }

      return _getTransactionsFromReference(
        _sharedTransactionsReference(normalizedWalletId),
      );
    }

    final transactions = await getTransactions();

    return List<TransactionModel>.unmodifiable(
      transactions.where(
        (transaction) => transaction.walletId.trim() == normalizedWalletId,
      ),
    );
  }

  /// Retorna todas as transações recorrentes do usuário autenticado.
  Future<List<TransactionModel>> getRecurringTransactions() async {
    final transactions = await getTransactions();

    return List<TransactionModel>.unmodifiable(
      transactions.where((transaction) => transaction.isRecurring),
    );
  }

  /// Retorna as transações recorrentes de uma carteira específica.
  Future<List<TransactionModel>> getRecurringTransactionsByWallet(
    String walletId, {
    WalletModel? wallet,
  }) async {
    final transactions = await getTransactionsByWallet(
      walletId,
      wallet: wallet,
    );

    return List<TransactionModel>.unmodifiable(
      transactions.where((transaction) => transaction.isRecurring),
    );
  }

  /// Busca todas as transações pertencentes a uma série recorrente.
  Future<List<TransactionModel>> getTransactionsByRecurringId(
    String recurringId, {
    String? walletId,
    WalletModel? wallet,
  }) async {
    final normalizedRecurringId = recurringId.trim();

    if (normalizedRecurringId.isEmpty) {
      throw ArgumentError.value(
        recurringId,
        'recurringId',
        'O ID da recorrência não pode ficar vazio.',
      );
    }

    final transactions = walletId == null
        ? await getTransactions()
        : await getTransactionsByWallet(walletId, wallet: wallet);

    return List<TransactionModel>.unmodifiable(
      transactions.where(
        (transaction) =>
            transaction.recurringId?.trim() == normalizedRecurringId,
      ),
    );
  }

  /// Atualiza uma transação recorrente existente.
  Future<void> updateRecurringTransaction(
    TransactionModel transaction, {
    WalletModel? wallet,
  }) async {
    if (!transaction.isRecurring) {
      throw ArgumentError(
        'A transação informada não está marcada como recorrente.',
      );
    }

    final recurringId = transaction.recurringId?.trim();

    if (recurringId == null || recurringId.isEmpty) {
      throw ArgumentError(
        'A transação recorrente precisa possuir um recurringId.',
      );
    }

    await updateTransaction(transaction, wallet: wallet);
  }

  /// Exclui todas as transações pertencentes a uma série recorrente.
  Future<void> deleteRecurringSeries({
    required String recurringId,
    required String walletId,
    WalletModel? wallet,
  }) async {
    final user = _requireAuthenticatedUser();
    final normalizedRecurringId = recurringId.trim();
    final normalizedWalletId = walletId.trim();

    if (normalizedRecurringId.isEmpty) {
      throw ArgumentError.value(
        recurringId,
        'recurringId',
        'O ID da recorrência não pode ficar vazio.',
      );
    }

    if (normalizedWalletId.isEmpty) {
      throw ArgumentError.value(
        walletId,
        'walletId',
        'O ID da carteira não pode ficar vazio.',
      );
    }

    if (wallet != null && wallet.isShared) {
      _validateSharedWalletAccess(wallet: wallet, userId: user.uid);

      if (wallet.id.trim() != normalizedWalletId) {
        throw Exception(
          'A carteira informada não corresponde ao walletId solicitado.',
        );
      }

    }

    await _callFinancialFunction('deletePendingTransactions', {
      'walletId': normalizedWalletId,
      'shared': wallet?.isShared ?? false,
      'recurringId': normalizedRecurringId,
    });
  }

  /// Procura a transação criada para representar
  /// o pagamento de um acerto financeiro.
  ///
  /// Retorna null quando ainda não existe uma transação
  /// vinculada ao settlement informado.
  Future<TransactionModel?> findSettlementTransaction({
    required String walletId,
    required String settlementId,
    WalletModel? wallet,
  }) async {
    final normalizedWalletId = walletId.trim();
    final normalizedSettlementId = settlementId.trim();

    if (normalizedWalletId.isEmpty) {
      throw ArgumentError.value(
        walletId,
        'walletId',
        'O ID da carteira não pode ficar vazio.',
      );
    }

    if (normalizedSettlementId.isEmpty) {
      throw ArgumentError.value(
        settlementId,
        'settlementId',
        'O ID do acerto não pode ficar vazio.',
      );
    }

    final transactions = await getTransactionsByWallet(
      normalizedWalletId,
      wallet: wallet,
    );

    for (final transaction in transactions) {
      if (!transaction.isSettlement) {
        continue;
      }

      if (transaction.settlementId?.trim() == normalizedSettlementId) {
        return transaction;
      }
    }

    return null;
  }

  /// Informa se o acerto já possui uma transação
  /// registrada no histórico financeiro.
  Future<bool> settlementTransactionExists({
    required String walletId,
    required String settlementId,
    WalletModel? wallet,
  }) async {
    final transaction = await findSettlementTransaction(
      walletId: walletId,
      settlementId: settlementId,
      wallet: wallet,
    );

    return transaction != null;
  }

  Future<List<TransactionModel>> _getTransactionsFromReference(
    CollectionReference<Map<String, dynamic>> reference,
  ) async {
    final snapshot = await reference.orderBy('date', descending: true).get();

    return List<TransactionModel>.unmodifiable(
      snapshot.docs.map(
        (document) => TransactionModel.fromMap(document.data()),
      ),
    );
  }

  CollectionReference<Map<String, dynamic>> _individualTransactionsReference(
    String userId,
  ) {
    return _firestore
        .collection('users')
        .doc(userId)
        .collection('transactions');
  }

  CollectionReference<Map<String, dynamic>> _sharedTransactionsReference(
    String walletId,
  ) {
    return _firestore
        .collection('wallets')
        .doc(walletId)
        .collection('transactions');
  }

  void _validateSharedWalletAccess({
    required WalletModel wallet,
    required String userId,
  }) {
    if (!wallet.isShared) {
      throw Exception('A carteira informada não é compartilhada.');
    }

    if (!wallet.memberIds.contains(userId)) {
      throw Exception('O usuário não pertence à carteira compartilhada.');
    }
  }

  User _requireAuthenticatedUser() {
    final user = _auth.currentUser;

    if (user == null) {
      throw Exception('Usuário não autenticado.');
    }

    return user;
  }
}
