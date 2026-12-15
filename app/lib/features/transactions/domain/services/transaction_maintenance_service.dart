import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:uuid/uuid.dart';

import '../../../home/data/models/wallet_model.dart';
import '../../../home/data/repositories/wallet_repository.dart';
import '../../../../shared/knowledge/taxonomy/duo_taxonomy.dart';
import '../../data/models/transaction_model.dart';
import '../financial_split/financial_split_rules.dart';
import '../purchase/services/balance_settlement_synchronizer.dart';
import 'financial_command_store.dart';

enum RecurringEditScope { onlyThis, thisAndFollowing }

typedef FinancialMaintenanceCallable =
    Future<Map<String, dynamic>> Function(
      String name,
      Map<String, dynamic> data,
    );

class FinancialReconciliationPendingException implements Exception {
  const FinancialReconciliationPendingException();

  @override
  String toString() =>
      'A correção financeira foi registrada e aguarda reconciliação dos acertos.';
}

class TransactionMaintenanceService {
  final FirebaseAuth _auth;
  final WalletRepository _walletRepository;
  final FinancialMaintenanceCallable _financialCallable;
  final FinancialCommandStore _financialCommandStore;

  TransactionMaintenanceService({
    FirebaseFirestore? firestore,
    FirebaseAuth? auth,
    WalletRepository? walletRepository,
    BalanceSettlementSynchronizer? settlementSynchronizer,
    FinancialMaintenanceCallable? financialCallable,
    FinancialCommandStore? financialCommandStore,
  }) : _auth = auth ?? FirebaseAuth.instance,
       _walletRepository = walletRepository ?? WalletRepository(firestore: firestore, auth: auth),
       _financialCallable = financialCallable ?? _defaultFinancialCallable,
       _financialCommandStore =
           financialCommandStore ?? SharedPreferencesFinancialCommandStore();

  Future<TransactionModel> updateTransaction({
    required TransactionModel original,
    required String description,
    required double value,
    required DateTime date,
    DateTime? dueDate,
    required String category,
    required String subcategory,
    String? notes,
    String? financialReason,
    Map<String, int>? invoiceMemberSharesCents,
  }) async {
    final userId = _requireUserId();
    final wallet = await _requireTransactionWallet(original.walletId);
    _validateCanManage(original, wallet, userId);

    final normalizedDescription = description.trim();
    final normalizedCategory = DuoTaxonomy.canonicalCategory(category);
    final normalizedSubcategory = subcategory.trim();
    if (normalizedDescription.isEmpty) {
      throw ArgumentError('A descrição não pode ficar vazia.');
    }
    if (!value.isFinite || value <= 0) {
      throw ArgumentError('O valor precisa ser maior que zero.');
    }

    final valueChanged = !_sameAmount(original.value, value);
    final dateChanged = !_sameMoment(original.date, date);

    if (original.isFinanciallyReversed && valueChanged) {
      throw StateError('Uma transação estornada não pode alterar seu valor.');
    }

    if (original.paymentMethod == 'creditCard' && dateChanged) {
      throw StateError(
        'A data de uma compra faturada não pode ser movida para outro ciclo.',
      );
    }

    if (original.hasFinancialSplit && valueChanged &&
        !(original.paymentMethod == 'creditCard' && invoiceMemberSharesCents != null)) {
      throw StateError(
        'Altere a divisão financeira recriando o lançamento. '
        'Descrição, categoria, data e observações continuam editáveis.',
      );
    }

    final updated = original.copyWith(
      description: normalizedDescription,
      value: value,
      date: date,
      dueDate: dueDate ?? original.dueDate,
      category: normalizedCategory.isEmpty
          ? original.category
          : normalizedCategory,
      subcategory: normalizedSubcategory.isEmpty
          ? original.subcategory
          : normalizedSubcategory,
      notes: notes?.trim(),
    );

    if (original.paymentMethod == 'creditCard' && valueChanged) {
      return _amendReopenedCreditCardPurchase(
        original: original,
        updated: updated,
        reason: financialReason,
        memberSharesCents: invoiceMemberSharesCents,
      );
    }

    if (!valueChanged || !original.isFinanciallySettled) {
      final before = original.toMap();
      final after = updated.toMap();
      final result = await _financialCallable('updateTransactionDetails', {
        'transactionId': original.id,
        'walletId': original.walletId,
        'shared': wallet.isShared,
        'patch': {
          'description': after['description'],
          'category': after['category'],
          'subcategory': after['subcategory'],
          'notes': after['notes'],
          for (final key in ['value', 'date', 'dueDate'])
            if (before[key] != after[key]) key: after[key],
        },
      });
      return TransactionModel.fromMap(
        Map<String, dynamic>.from(result['transaction'] as Map),
      );
    }

    return _amendSettledTransaction(
      original: original,
      amendment: {
        'amount': value,
        'description': normalizedDescription,
        'date': date.toIso8601String(),
        'dueDate': dueDate?.toIso8601String(),
        'category': normalizedCategory,
        'subcategory': normalizedSubcategory,
        'notes': notes?.trim(),
      },
      reason: financialReason,
    );
  }

  /// Moves the transaction record between Solo/Nos wallet collections and,
  /// when there is ledger evidence, moves the persisted balance effect too.
  Future<TransactionModel> migrateTransactionWallet({
    required TransactionModel original,
    required WalletModel destinationWallet,
  }) async {
    final userId = _requireUserId();
    final sourceWallet = await _requireTransactionWallet(original.walletId);
    _validateCanManage(original, sourceWallet, userId);
    if (!destinationWallet.hasMember(userId)) {
      throw StateError('Você não participa da carteira de destino.');
    }
    if (destinationWallet.id == sourceWallet.id) return original;
    if (original.paymentMethod == 'creditCard') {
      throw StateError('Compras no crédito permanecem vinculadas à fatura.');
    }
    if (original.isFinanciallySettled) {
      throw StateError(
        'Transações efetivadas não podem mudar de carteira pelo Flutter. '
        'É necessária uma operação de backend para preservar o histórico.',
      );
    }

    final result = await _financialCallable('migratePendingTransaction', {
      'transactionId': original.id,
      'from': sourceWallet.id,
      'to': destinationWallet.id,
      'fromShared': sourceWallet.isShared,
      'toShared': destinationWallet.isShared,
    });
    return TransactionModel.fromMap(
      Map<String, dynamic>.from(result['transaction'] as Map),
    );
  }

  /// Changes the payer and financial source as one financial operation.
  ///
  /// For an already settled transaction, the previous source is reversed and
  /// the new source is applied in the same Firestore transaction. This method
  /// deliberately does not support credit-card purchases: their source is a
  /// card/fatura contract, not a wallet balance.
  Future<TransactionModel> updateFinancialAssignment({
    required TransactionModel original,
    required String payerMemberId,
    required String financialWalletId,
    String? financialReason,
  }) async {
    final userId = _requireUserId();
    final transactionWallet = await _requireTransactionWallet(
      original.walletId,
    );
    _validateCanManage(original, transactionWallet, userId);

    if (original.paymentMethod == 'creditCard') {
      throw StateError(
        'A origem financeira de compras no crédito pertence à fatura.',
      );
    }

    final payer = payerMemberId.trim();
    final sourceId = financialWalletId.trim();
    if (payer.isEmpty || sourceId.isEmpty) {
      throw ArgumentError('Informe pagador e carteira de origem.');
    }

    final sourceWallet = await _walletRepository.getWalletById(sourceId);
    if (sourceWallet == null || !sourceWallet.hasMember(userId)) {
      throw StateError('A carteira de origem não está disponível para você.');
    }
    if (sourceWallet.isIndividual && !sourceWallet.isOwner(payer)) {
      throw StateError('A carteira pessoal não pertence ao pagador.');
    }
    if (sourceWallet.isShared && !sourceWallet.hasMember(payer)) {
      throw StateError('O pagador não participa da carteira compartilhada.');
    }

    if (original.isFinanciallySettled) {
      return _amendSettledTransaction(
        original: original,
        amendment: {
          'paymentSourceId': sourceWallet.id,
          'paidByMemberId': payer,
        },
        reason: financialReason,
      );
    }
    final result = await _financialCallable('assignPendingTransaction', {
      'walletId': transactionWallet.id,
      'shared': transactionWallet.isShared,
      'transactionId': original.id,
      'payerId': payer,
      'sourceId': sourceWallet.id,
      'expectedPayer': original.paidByMemberId,
      'expectedSource': original.paymentSourceId,
      'expectedValue': original.value,
    });
    return TransactionModel.fromMap(
      Map<String, dynamic>.from(result['transaction'] as Map),
    );
  }

  /// Changes only who is expected to pay a pending shared transaction.
  ///
  /// This is metadata, not a financial assignment: it must not select a
  /// source, settle the transaction, move balances, or write a ledger entry.
  Future<TransactionModel> updatePlannedPayer({
    required TransactionModel original,
    required String plannedPayerMemberId,
  }) async {
    final userId = _requireUserId();
    final wallet = await _requireTransactionWallet(original.walletId);
    _validateCanManage(original, wallet, userId);

    if (!wallet.isShared) {
      throw StateError(
        'O responsável previsto só pode ser alterado em uma transação Nós.',
      );
    }
    if (original.isFinanciallySettled) {
      throw StateError(
        'Uma transação efetivada deve corrigir o pagador e a origem financeira.',
      );
    }

    final plannedPayer = plannedPayerMemberId.trim();
    if (plannedPayer.isEmpty || !wallet.hasMember(plannedPayer)) {
      throw StateError('O responsável previsto não participa desta carteira.');
    }

    return _updatePersistedContext(original, wallet, {
      'plannedPayerMemberId': plannedPayer,
    });
  }

  /// Updates who the expense belongs to without changing who paid it or any
  /// financial assignment. Financial shares remain untouched on purpose.
  Future<TransactionModel> updatePurchaseContext({
    required TransactionModel original,
    required String purchaseFor,
  }) async {
    final userId = _requireUserId();
    final wallet = await _requireTransactionWallet(original.walletId);
    _validateCanManage(original, wallet, userId);

    final normalized = purchaseFor.trim();
    if (!FinancialSplitRules.isValidPurchaseDestination(normalized)) {
      throw ArgumentError('Contexto da compra inválido.');
    }
    if (!wallet.isShared && normalized != FinancialSplitRules.purchaseForSelf) {
      throw StateError(
        'Contextos Parceiro e Nós exigem uma carteira compartilhada.',
      );
    }
    return _updatePersistedContext(original, wallet, {'purchaseFor': normalized});
  }

  Future<TransactionModel> _updatePersistedContext(
    TransactionModel original,
    WalletModel wallet,
    Map<String, dynamic> patch,
  ) async {
    final result = await _financialCallable('updateTransactionDetails', {
      'transactionId': original.id,
      'walletId': wallet.id,
      'shared': wallet.isShared,
      'patch': patch,
    });
    return TransactionModel.fromMap(
      Map<String, dynamic>.from(result['transaction'] as Map),
    );
  }

  /// Splits a recurring template at the selected occurrence instead of
  /// overwriting its future projection. The original segment keeps its past
  /// values; the following segment retains the same recurringId.
  Future<TransactionModel> updateRecurringOccurrence({
    required TransactionModel original,
    required DateTime occurrenceDate,
    required RecurringEditScope scope,
    required String description,
    required double value,
    required DateTime date,
    required String category,
    required String subcategory,
    String? notes,
  }) async {
    if (!original.isRecurring) {
      throw ArgumentError('A transação não pertence a uma recorrência.');
    }
    if (original.isFinanciallySettled) {
      throw StateError(
        'Uma ocorrência recorrente já efetivada não pode alterar a série.',
      );
    }

    final userId = _requireUserId();
    final wallet = await _requireTransactionWallet(original.walletId);
    _validateCanManage(original, wallet, userId);
    final normalizedDescription = description.trim();
    final normalizedCategory = DuoTaxonomy.canonicalCategory(category);
    final normalizedSubcategory = subcategory.trim();
    if (normalizedDescription.isEmpty || !value.isFinite || value <= 0) {
      throw ArgumentError('Confira descrição e valor.');
    }
    if (original.paymentMethod == 'creditCard' &&
        (!_sameAmount(original.value, value) ||
            !_sameMoment(original.date, date))) {
      throw StateError(
        'Em compras no crédito, valor e data pertencem à fatura.',
      );
    }
    if (original.hasFinancialSplit && !_sameAmount(original.value, value)) {
      throw StateError('Altere a divisão financeira recriando o lançamento.');
    }

    final result = await _financialCallable('editRecurringOccurrence', {
      'transactionId': original.id,
      'walletId': wallet.id,
      'shared': wallet.isShared,
      'occurrenceDay': occurrenceDate.toIso8601String().substring(0, 10),
      'scope': scope.name,
      'patch': {
        'description': normalizedDescription,
        'value': value,
        'date': date.toIso8601String(),
        'category': normalizedCategory.isEmpty ? original.category : normalizedCategory,
        'subcategory': normalizedSubcategory.isEmpty ? original.subcategory : normalizedSubcategory,
        'notes': notes?.trim(),
      },
    });
    return TransactionModel.fromMap(
      Map<String, dynamic>.from(result['transaction'] as Map),
    );
  }

  Future<void> deleteTransaction(TransactionModel transaction) async {
    final userId = _requireUserId();
    final wallet = await _requireTransactionWallet(transaction.walletId);
    _validateCanManage(transaction, wallet, userId);

    if (transaction.isSettlement) {
      throw StateError(
        'Acertos financeiros não podem ser excluídos como uma transação comum.',
      );
    }

    if (transaction.paymentMethod == 'creditCard') {
      await _deleteCreditCardPurchase(
        transaction: transaction,
        wallet: wallet,
        userId: userId,
      );
    } else {
      await _deleteRegularTransaction(
        transaction: transaction,
        wallet: wallet,
      );
    }

    // The backend only deletes independent pending transactions without
    // member shares. No settlement changes result from this operation.
  }

  Future<void> _deleteRegularTransaction({
    required TransactionModel transaction,
    required WalletModel wallet,
  }) async {
    if (transaction.isFinanciallyPending) {
      await _financialCallable('deletePendingTransactions', {
        'transactionId': transaction.id,
        'walletId': wallet.id,
        'shared': wallet.isShared,
      });
      return;
    }

    throw StateError(
      'Transações efetivadas não podem ser excluídas. Registre um estorno '
      'auditável para preservar o histórico financeiro.',
    );
  }

  Future<void> _deleteCreditCardPurchase({
    required TransactionModel transaction,
    required WalletModel wallet,
    required String userId,
  }) async {
    throw StateError(
      'Compras com cartão não podem ser excluídas diretamente. Preserve a '
      'compra e registre um estorno auditável.',
    );

  }

  Future<WalletModel> _requireTransactionWallet(String walletId) async {
    final wallet = await _walletRepository.getWalletById(walletId);
    if (wallet == null) {
      throw StateError('Carteira da transação não encontrada.');
    }
    return wallet;
  }

  void _validateCanManage(
    TransactionModel transaction,
    WalletModel wallet,
    String userId,
  ) {
    if (!wallet.hasMember(userId)) {
      throw StateError('Você não participa da carteira desta transação.');
    }
    if (wallet.isShared) {
      // Any member may correct a shared transaction. The financial source
      // validation below still prevents access to another member's wallet.
    } else if (transaction.isFinanciallySettled &&
        transaction.paidByMemberId?.trim().isNotEmpty == true &&
        transaction.paidByMemberId!.trim() != userId) {
      throw StateError(
        'Somente quem lançou/pagou pode alterar esta transação.',
      );
    }
    if (wallet.isIndividual && !wallet.isOwner(userId)) {
      throw StateError('Você não pode alterar transações desta carteira.');
    }
  }

  bool _sameAmount(double first, double second) {
    return (first * 100).round() == (second * 100).round();
  }

  bool _sameMoment(DateTime first, DateTime second) {
    return first.millisecondsSinceEpoch == second.millisecondsSinceEpoch;
  }


  String _requireUserId() {
    final userId = _auth.currentUser?.uid.trim();
    if (userId == null || userId.isEmpty) {
      throw StateError('É necessário estar autenticado.');
    }
    return userId;
  }

  Future<TransactionModel> _amendSettledTransaction({
    required TransactionModel original,
    required Map<String, dynamic> amendment,
    required String? reason,
  }) async {
    final normalizedReason = reason?.trim() ?? '';
    if (normalizedReason.isEmpty) {
      throw ArgumentError('Informe o motivo da correção financeira.');
    }
    final request = <String, dynamic>{
      'expectedRevision': original.financialRevision,
      'transactionId': original.id,
      'transactionWalletId': original.walletId,
      'amendment': amendment,
      'reason': normalizedReason,
    };
    // The revision may have advanced on the server before a restarted app can
    // reload it. The pending command is therefore identified by the immutable
    // user intent, not by the locally cached revision.
    final fingerprint = financialAmendmentFingerprint({
      'transactionId': original.id,
      'amendment': amendment,
      'reason': normalizedReason,
    });
    final pending = await _financialCommandStore.find(
      transactionId: original.id,
      amendmentFingerprint: fingerprint,
    );
    final uid = _requireUserId();
    final unresolved = await _financialCommandStore.findUnresolved(
      uid: uid, walletId: original.walletId,
    );
    if (unresolved != null && unresolved.amendmentFingerprint != fingerprint) {
      throw StateError('Há uma emenda anterior sem resultado confirmado. Recupere-a antes de continuar.');
    }
    if (pending != null && (pending.uid != uid ||
        pending.walletId != original.walletId || pending.payload == null)) {
      throw StateError('A identidade da emenda pendente não pode ser recuperada com segurança.');
    }
    final commandId = pending?.commandId ?? const Uuid().v4();
    final payload = pending?.payload ?? <String, dynamic>{
      'commandId': commandId, ...request,
    };
    if (pending == null) {
      await _financialCommandStore.save(
        PendingFinancialCommand(
          commandId: commandId,
          transactionId: original.id,
          amendmentFingerprint: fingerprint,
          uid: uid,
          walletId: original.walletId,
          payload: payload,
        ),
      );
    }
    var result = await _financialCallable('amendSettledTransaction', payload);
    if (_requireUserId() != uid) {
      throw StateError('Sessão alterada durante a emenda financeira.');
    }
    result = await _reconcileIfRequired(result);
    _requireCompletedFinancialCommand(result);
    if (_requireUserId() != uid) {
      throw StateError('Sessão alterada durante a emenda financeira.');
    }
    await _financialCommandStore.remove(commandId);
    return TransactionModel.fromMap(
      Map<String, dynamic>.from(
        Map<String, dynamic>.from(result)['transaction'] as Map,
      ),
    );
  }

  /// Replays exactly the durable request after a process restart. The backend
  /// rechecks current membership and the original actor before returning data.
  Future<TransactionModel?> recoverPendingSettledAmendment({
    required String walletId,
  }) async {
    final uid = _requireUserId();
    final pending = await _financialCommandStore.findUnresolved(
      uid: uid, walletId: walletId,
    );
    if (pending == null || pending.payload?['amendment'] == null) return null;
    final payload = pending.payload;
    if (payload == null || payload['commandId'] != pending.commandId ||
        payload['transactionId'] != pending.transactionId ||
        payload['transactionWalletId'] != walletId ||
        financialAmendmentFingerprint({
          'transactionId': pending.transactionId,
          'amendment': payload['amendment'],
          'reason': payload['reason'],
        }) != pending.amendmentFingerprint) {
      throw StateError('Comando de emenda persistido inconsistente.');
    }
    var result = await _financialCallable('amendSettledTransaction', payload);
    if (_requireUserId() != uid) throw StateError('Sessão alterada durante a recuperação financeira.');
    result = await _reconcileIfRequired(result);
    _requireCompletedFinancialCommand(result);
    if (_requireUserId() != uid) throw StateError('Sessão alterada durante a recuperação financeira.');
    await _financialCommandStore.remove(pending.commandId);
    return TransactionModel.fromMap(
      Map<String, dynamic>.from(result['transaction'] as Map),
    );
  }

  Future<TransactionModel> _amendReopenedCreditCardPurchase({
    required TransactionModel original,
    required TransactionModel updated,
    required String? reason,
    required Map<String, int>? memberSharesCents,
  }) async {
    final normalizedReason = reason?.trim() ?? '';
    if (normalizedReason.isEmpty) {
      throw ArgumentError('Informe o motivo da correção financeira.');
    }
    final cardId = original.paymentSourceId?.trim() ?? '';
    if (cardId.isEmpty) {
      throw StateError('A compra não possui cartão de origem.');
    }
    final uid = _requireUserId();
    final existing = await _financialCommandStore.findUnresolved(
      uid: uid, walletId: original.walletId,
    );
    if (existing != null) {
      throw StateError('Há uma correção financeira pendente. Aguarde a recuperação antes de editar novamente.');
    }
    final correctionContext = await _financialCallable(
      'getInvoicePurchaseCorrectionContext', {
        'cardId': cardId,
        'transactionId': original.id,
        'transactionWalletId': original.walletId,
      },
    );
    final invoiceId = correctionContext['invoiceId']?.toString().trim() ?? '';
    if (invoiceId.isEmpty) {
      throw StateError('A cobrança não possui fatura vinculada.');
    }
    final expectedRevision = correctionContext['expectedRevision'];
    if (expectedRevision is! int || expectedRevision < 0) {
      throw StateError('A revisão da fatura não pôde ser confirmada.');
    }
    final payload = <String, dynamic>{
      'cardId': cardId,
      'invoiceId': invoiceId,
      'transactionId': original.id,
      'transactionWalletId': original.walletId,
      'newAmountCents': (updated.value * 100).round(),
      'reason': normalizedReason,
      if (memberSharesCents case final shares?) 'memberShares': shares,
      'metadata': {
        'description': updated.description,
        'date': updated.date.toIso8601String(),
        'dueDate': updated.dueDate?.toIso8601String(),
        'category': updated.category,
        'subcategory': updated.subcategory,
        'notes': updated.notes,
      },
    };
    final fingerprint = financialAmendmentFingerprint({
      'operation': 'invoicePurchaseAmendment',
      ...payload,
    });
    final unresolved = await _financialCommandStore.findUnresolved(
      uid: uid, walletId: original.walletId,
    );
    if (unresolved != null && unresolved.amendmentFingerprint != fingerprint) {
      throw StateError('Há uma correção financeira pendente. Recupere-a antes de continuar.');
    }
    final pending = unresolved ?? await _financialCommandStore.find(
      transactionId: original.id, amendmentFingerprint: fingerprint,
    );
    if (pending != null && (pending.uid != uid ||
        pending.walletId != original.walletId || pending.payload == null ||
        pending.payload!['cardId'] != cardId ||
        pending.payload!['invoiceId'] != invoiceId)) {
      throw StateError('A correção pendente não pode ser recuperada com segurança.');
    }
    final commandId = pending?.commandId ?? const Uuid().v4();
    final request = pending?.payload ?? <String, dynamic>{
      ...payload, 'commandId': commandId,
      'expectedRevision': expectedRevision,
    };
    if (pending == null) {
      await _financialCommandStore.save(
        PendingFinancialCommand(
          commandId: commandId,
          transactionId: original.id,
          amendmentFingerprint: fingerprint,
          uid: uid,
          walletId: original.walletId,
          payload: request,
        ),
      );
    }
    var result = await _financialCallable('amendReopenedCreditCardPurchase', request);
    if (_requireUserId() != uid) throw StateError('Sessão alterada durante a correção.');
    result = await _reconcileIfRequired(result);
    _requireCompletedFinancialCommand(result);
    if (_requireUserId() != uid) throw StateError('Sessão alterada durante a reconciliação.');
    await _financialCommandStore.remove(commandId);
    return TransactionModel.fromMap(
      Map<String, dynamic>.from(result['transaction'] as Map),
    );
  }

  /// Reenvia a correção persistida, sem reconstruir valores a partir da fatura
  /// que pode ter avançado depois da perda da resposta.
  Future<TransactionModel?> recoverPendingInvoicePurchaseAmendment({
    required String walletId,
  }) async {
    final uid = _requireUserId();
    final pending = await _financialCommandStore.findUnresolved(
      uid: uid, walletId: walletId,
    );
    if (pending == null || pending.payload?['cardId'] == null) return null;
    final request = pending.payload!;
    if (request['commandId'] != pending.commandId ||
        request['transactionId'] != pending.transactionId ||
        request['transactionWalletId'] != walletId ||
        request['invoiceId']?.toString().isEmpty != false ||
        request['expectedRevision'] is! int ||
        financialAmendmentFingerprint({
          'operation': 'invoicePurchaseAmendment',
          ...Map<String, dynamic>.from(request)
            ..remove('commandId')
            ..remove('expectedRevision'),
        }) != pending.amendmentFingerprint) {
      throw StateError('Comando de correção de fatura inconsistente.');
    }
    var result = await _financialCallable('amendReopenedCreditCardPurchase', request);
    if (_requireUserId() != uid) throw StateError('Sessão alterada durante a recuperação.');
    result = await _reconcileIfRequired(result);
    _requireCompletedFinancialCommand(result);
    if (_requireUserId() != uid) throw StateError('Sessão alterada durante a reconciliação.');
    await _financialCommandStore.remove(pending.commandId);
    return TransactionModel.fromMap(Map<String, dynamic>.from(result['transaction'] as Map));
  }

  void _requireCompletedFinancialCommand(dynamic data) {
    final response = Map<String, dynamic>.from(data as Map);
    if (response['reconciliationStatus'] == 'pending' ||
        response['reconciliationStatus'] == 'failed' ||
        response['completed'] == false) {
      throw const FinancialReconciliationPendingException();
    }
  }

  Future<Map<String, dynamic>> _reconcileIfRequired(
    Map<String, dynamic> result,
  ) async {
    if (result['reconciliationStatus'] != 'pending') return result;
    final reconciliationId =
        result['reconciliationId']?.toString().trim() ?? '';
    if (reconciliationId.isEmpty) {
      throw const FinancialReconciliationPendingException();
    }
    final response = await _financialCallable('reconcileSettlementAmendment', {
      'reconciliationId': reconciliationId,
    });
    final reconciliation = Map<String, dynamic>.from(
      response['reconciliation'] as Map? ?? const <String, dynamic>{},
    );
    final status = reconciliation['status']?.toString();
    return <String, dynamic>{
      ...result,
      'reconciliationStatus': status,
      'completed': status == 'applied' || status == 'notRequired',
    };
  }

  static Future<Map<String, dynamic>> _defaultFinancialCallable(
    String name,
    Map<String, dynamic> data,
  ) async {
    final result = await FirebaseFunctions.instance
        .httpsCallable(name)
        .call(data);
    return Map<String, dynamic>.from(result.data as Map);
  }


}
