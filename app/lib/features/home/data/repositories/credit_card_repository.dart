import 'dart:collection';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:uuid/uuid.dart';

import '../models/credit_card_invoice_model.dart';
import '../models/shared_card_invoice_summary.dart';
import '../models/credit_card_model.dart';
import '../models/wallet_model.dart';
import 'wallet_repository.dart';
import '../../../transactions/data/models/transaction_model.dart';
import '../../../transactions/domain/purchase/models/purchase_model.dart';
import 'invoice_command_store.dart';

class CardPurchaseHistory extends UnmodifiableListView<TransactionModel> {
  CardPurchaseHistory(super.source, {required this.hasUnresolvedLinks});

  final bool hasUnresolvedLinks;
}

class CreditCardRepository {
  static const String _cardsCollection = 'creditCards';
  static const String _invoicesCollection = 'invoices';
  static const String _chargesCollection = 'charges';
  static const String _walletsCollection = 'wallets';
  static const String _usersCollection = 'users';
  static const String _legacyMainWalletId = 'principal';

  final FirebaseFirestore _firestore;
  final FirebaseAuth _auth;
  final Future<Map<String, dynamic>> Function(String, Map<String, dynamic>)?
  _callable;
  final InvoiceCommandStore _invoiceCommandStore;

  CreditCardRepository({
    FirebaseFirestore? firestore,
    FirebaseAuth? auth,
    this._callable,
    InvoiceCommandStore? invoiceCommandStore,
  }) : _firestore = firestore ?? FirebaseFirestore.instance,
       _auth = auth ?? FirebaseAuth.instance,
       _invoiceCommandStore =
           invoiceCommandStore ?? SharedPreferencesInvoiceCommandStore();

  Future<Map<String, dynamic>> _callFunction(
    String name,
    Map<String, dynamic> payload,
  ) async {
    final callable = _callable;
    if (callable != null) return callable(name, payload);
    final result = await FirebaseFunctions.instance
        .httpsCallable(name)
        .call(payload);
    return Map<String, dynamic>.from(result.data as Map);
  }

  String? get currentUserId => _auth.currentUser?.uid.trim();

  Future<List<CreditCardModel>> _listCards({String? walletId}) async {
    final result = await _callFunction('listV1Cards', {
      if (walletId != null) 'walletId': walletId,
    });
    final cards = (result['cards'] as List)
        .map((row) => CreditCardModel.fromMap(Map<String, dynamic>.from(row as Map)))
        .toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return List.unmodifiable(cards);
  }

  Future<List<CreditCardModel>> getCards() async {
    _requireUserId();
    return _listCards();
  }

  Future<List<CreditCardModel>> getActiveCards() async =>
      List.unmodifiable((await getCards()).where((card) => card.isActive));

  Future<List<CreditCardModel>> getEligibleCards({
    required WalletModel wallet,
    required String currentUserId,
  }) async {
    if (_requireUserId() != currentUserId) {
      throw StateError('Usuário inválido para a consulta de cartões.');
    }
    final cards = await _listCards(walletId: wallet.isShared ? wallet.id : null);
    return List.unmodifiable(cards.where((card) => card.isActive));
  }

  Future<CreditCardModel?> _getCard(String cardId, {String? walletId}) async {
    _requireUserId();
    if (cardId.trim().isEmpty) return null;
    final result = await _callFunction('getV1Card', {
      'cardId': cardId.trim(),
      if (walletId != null) 'walletId': walletId,
    });
    final row = result['card'];
    return row == null ? null : CreditCardModel.fromMap(Map<String, dynamic>.from(row as Map));
  }

  Future<CreditCardModel?> getCardById(String cardId) => _getCard(cardId);

  Future<CreditCardModel?> getAuthorizedCardById({
    required String cardId,
    required WalletModel transactionWallet,
  }) => _getCard(cardId, walletId: transactionWallet.isShared ? transactionWallet.id : null);

  Future<CreditCardModel> createCard({
    required String name,
    String? walletId,
    CardModality modality = CardModality.credit,
    double? creditLimit,
    int? closingDay,
    int? dueDay,
    double? balanceAmount,
    String? lastFourDigits,
    bool sharedWithHousehold = false,
  }) async {
    final userId = _requireUserId();
    final normalizedName = name.trim();
    final normalizedWalletId = walletId?.trim();
    final normalizedDigits = lastFourDigits?.trim();

    if (normalizedName.isEmpty) {
      throw ArgumentError.value(
        name,
        'name',
        'O nome do cartão não pode ficar vazio.',
      );
    }

    _validateCardInput(
      name: normalizedName,
      modality: modality,
      creditLimit: creditLimit,
      closingDay: closingDay,
      dueDay: dueDay,
      balanceAmount: balanceAmount,
    );

    if (normalizedDigits != null &&
        normalizedDigits.isNotEmpty &&
        !RegExp(r'^\d{4}$').hasMatch(normalizedDigits)) {
      throw ArgumentError.value(
        lastFourDigits,
        'lastFourDigits',
        'Informe exatamente os quatro últimos dígitos.',
      );
    }

    if (sharedWithHousehold) {
      await _validateHouseholdSharing(userId);
    }

    if (normalizedWalletId != null && normalizedWalletId.isNotEmpty) {
      final walletReference = _walletReference(
        userId: userId,
        walletId: normalizedWalletId,
      );
      final walletDocument = await walletReference.get();

      _validateIndividualWallet(
        document: walletDocument,
        ownerMemberId: userId,
      );
    }

    final response = await _callFunction('createCreditCard', {
      'walletId': normalizedWalletId?.isEmpty == true ? null : normalizedWalletId,
      'name': normalizedName,
      'lastFourDigits': normalizedDigits?.isEmpty == true ? null : normalizedDigits,
      'modality': modality.name,
      'creditLimit': creditLimit,
      'closingDay': closingDay,
      'dueDay': dueDay,
      'balanceAmount': balanceAmount,
      'sharedWithHousehold': sharedWithHousehold,
    });
    return CreditCardModel.fromMap(Map<String, dynamic>.from(response['card'] as Map));
  }

  void _validateCardInput({
    required String name,
    required CardModality modality,
    required double? creditLimit,
    required int? closingDay,
    required int? dueDay,
    required double? balanceAmount,
  }) {
    if (name.trim().isEmpty) {
      throw ArgumentError('O nome do cartão não pode ficar vazio.');
    }
    if (modality == CardModality.credit) {
      if (creditLimit == null || !creditLimit.isFinite || creditLimit <= 0) {
        throw ArgumentError('O limite precisa ser maior que zero.');
      }
      if (closingDay == null || dueDay == null) {
        throw ArgumentError('Informe fechamento e vencimento do cartão.');
      }
      _validateBillingDay(closingDay, 'closingDay');
      _validateBillingDay(dueDay, 'dueDay');
      return;
    }
    if (creditLimit != null || closingDay != null || dueDay != null) {
      throw ArgumentError(
        'Cartão de saldo não possui limite ou ciclo de fatura.',
      );
    }
    if (balanceAmount == null || !balanceAmount.isFinite || balanceAmount < 0) {
      throw ArgumentError('Informe um saldo válido para o cartão.');
    }
  }

  Future<List<CreditCardInvoiceModel>> getInvoices({
    required String cardId,
  }) async {
    _requireUserId();
    final response = await _callFunction('listV1CardInvoices', {'cardId': cardId});
    final invoices = (response['invoices'] as List)
        .map((row) => CreditCardInvoiceModel.fromMap(Map<String, dynamic>.from(row as Map)))
        .toList(growable: true)
          ..sort((first, second) {
            final yearComparison = second.referenceYear.compareTo(
              first.referenceYear,
            );

            if (yearComparison != 0) {
              return yearComparison;
            }

            return second.referenceMonth.compareTo(first.referenceMonth);
          });

    return List<CreditCardInvoiceModel>.unmodifiable(invoices);
  }

  Future<List<SharedCardInvoiceSummary>> getSharedInvoiceSummaries({
    required String cardId,
  }) async {
    _requireUserId();
    final response = await _callFunction(
      'listV1SharedCardInvoiceSummaries', {'cardId': cardId.trim()});
    final summaries = (response['summaries'] as List)
        .map((row) => SharedCardInvoiceSummary.fromMap(
            Map<String, dynamic>.from(row as Map)))
        .toList()
      ..sort((a, b) => b.dueDate.compareTo(a.dueDate));
    return List.unmodifiable(summaries);
  }

  Future<List<TransactionModel>> getCardPurchases({
    required String cardId,
    WalletModel? transactionWallet,
  }) async {
    return _loadProvenCardPurchases(cardId, scopeWalletId: transactionWallet?.id);
  }

  Future<List<TransactionModel>> getInvoicePurchases({
    required String cardId,
    required String invoiceId,
  }) async {
    return _loadProvenCardPurchases(cardId, invoiceId: invoiceId);
  }

  Future<List<TransactionModel>> _loadProvenCardPurchases(
    String cardId, {
    String? invoiceId,
    String? scopeWalletId,
  }) async {
    final response = await _callFunction('getCardPurchaseHistory', {
      'cardId': cardId,
      'invoiceId': ?invoiceId,
      'scopeWalletId': ?scopeWalletId,
    });
    final result = (response['transactions'] as List)
        .map((row) => TransactionModel.fromMap(Map<String, dynamic>.from(row as Map)))
        .toList()
      ..sort((a, b) => b.date.compareTo(a.date));
    final links = response['links'] as List;
    return CardPurchaseHistory(
      result,
      hasUnresolvedLinks: links.any((link) => link['status'] != 'proven'),
    );
  }

  Future<CreditCardModel> updateCard({required CreditCardModel card}) async {
    final userId = _requireUserId();
    if (card.ownerMemberId != userId) {
      throw StateError('Você não pode editar este cartão.');
    }
    _validateCardInput(
      name: card.name,
      modality: card.modality,
      creditLimit: card.creditLimit,
      closingDay: card.closingDay,
      dueDay: card.dueDay,
      balanceAmount: card.balanceAmount,
    );
    final result = await _callFunction('updateCreditCardDetails', {
      'cardId': card.id,
      'walletId': card.walletId,
      'name': card.name,
      'lastFourDigits': card.lastFourDigits,
      'creditLimit': card.creditLimit,
      'closingDay': card.closingDay,
      'dueDay': card.dueDay,
      'balanceAmount': card.balanceAmount,
      'sharedWithHousehold': card.sharedWithHousehold,
    });
    return CreditCardModel.fromMap(
      Map<String, dynamic>.from(result['card'] as Map),
    );
  }

  Future<void> setHouseholdSharing({
    required String cardId,
    required String householdWalletId,
    required bool enabled,
  }) async {
    await _callFunction('setHouseholdSharing', {
      'cardId': cardId.trim(),
      'householdWalletId': householdWalletId.trim(),
      'enabled': enabled,
    });
  }

  Future<void> _validateHouseholdSharing(String userId) async {
    final wallets = await WalletRepository(
      firestore: _firestore,
      auth: _auth,
    ).getAllUserWallets();
    final hasHousehold = wallets.any(
      (wallet) =>
          wallet.isShared &&
          wallet.hasMember(userId) &&
          wallet.memberIds.any((memberId) => memberId != userId),
    );
    if (!hasHousehold) {
      throw StateError(
        'É necessário participar de uma carteira compartilhada para usar Nós.',
      );
    }
  }

  Future<void> setCardActive({
    required String cardId,
    required bool isActive,
  }) async {
    await _callFunction('setCreditCardActive', {
      'cardId': cardId.trim(),
      'isActive': isActive,
    });
  }

  Future<bool> cardHasFinancialHistory(String cardId) async {
    final reference = _cardReference(cardId);
    final invoices = await reference
        .collection(_invoicesCollection)
        .limit(1)
        .get();
    if (invoices.docs.isNotEmpty) return true;
    final charges = await reference
        .collection(_chargesCollection)
        .limit(1)
        .get();
    if (charges.docs.isNotEmpty) return true;
    final userId = _requireUserId();
    final transactions = await _firestore
        .collection(_usersCollection)
        .doc(userId)
        .collection('transactions')
        .where('paymentSourceId', isEqualTo: cardId)
        .limit(1)
        .get();
    if (transactions.docs.isNotEmpty) return true;
    final sharedTransactions = await _firestore
        .collectionGroup('transactions')
        .where('paymentSourceId', isEqualTo: cardId)
        .limit(1)
        .get();
    return sharedTransactions.docs.isNotEmpty;
  }

  Future<void> deleteCard({required String cardId}) async {
    _requireUserId();
    throw StateError(
      'A exclusão do cartão está bloqueada. Desative o cartão para preservar o histórico.',
    );
  }

  Future<CreditCardInvoiceModel> registerPurchase({
    required String cardId,
    required TransactionModel transactionModel,
    required WalletModel transactionWallet,
    PurchaseModel? receipt,
  }) async {
    final userId = _requireUserId();
    final normalizedCardId = cardId.trim();
    final normalizedTransactionId = transactionModel.id.trim();
    final amount = transactionModel.value;

    if (normalizedCardId.isEmpty || normalizedTransactionId.isEmpty) {
      throw ArgumentError('O cartão e a transação precisam ser identificados.');
    }

    if (!amount.isFinite || amount <= 0) {
      throw ArgumentError.value(
        amount,
        'amount',
        'O valor da compra precisa ser maior que zero.',
      );
    }

    if (transactionModel.type != 'expense') {
      throw StateError(
        'Somente despesas podem ser lançadas no cartão de crédito.',
      );
    }

    if (transactionModel.paymentMethod != 'creditCard' ||
        transactionModel.paymentSourceId?.trim() != normalizedCardId ||
        !transactionModel.isSettledByInvoice) {
      throw StateError(
        'A transação não está vinculada a uma fatura do cartão informado.',
      );
    }

    _validateTransactionWallet(
      wallet: transactionWallet,
      userId: userId,
      transactionModel: transactionModel,
    );

    final data = await _callFunction('registerCreditCardPurchase', {
      'cardId': normalizedCardId,
      'transactionWalletId': transactionWallet.id,
      'transaction': transactionModel.toMap(),
      if (receipt != null) 'receipt': receipt.toMap(),
    });
    return CreditCardInvoiceModel.fromMap(
      Map<String, dynamic>.from(data['invoice'] as Map),
    );
  }

  /// Registra uma compra em cartão de saldo no mesmo commit que reduz o saldo
  /// disponível. Não cria cobrança, fatura ou obrigação futura.
  Future<void> registerBalancePurchase({
    required String cardId,
    required TransactionModel transactionModel,
    required WalletModel transactionWallet,
    PurchaseModel? receipt,
  }) async {
    _requireUserId();
    final normalizedCardId = cardId.trim();
    final transactionId = transactionModel.id.trim();
    final amount = transactionModel.value;
    if (normalizedCardId.isEmpty ||
        transactionId.isEmpty ||
        !amount.isFinite ||
        amount <= 0) {
      throw ArgumentError(
        'O cartão, a transação e o valor precisam ser válidos.',
      );
    }
    if (transactionModel.type != 'expense' ||
        transactionModel.paymentMethod != 'creditCard' ||
        transactionModel.paymentSourceId?.trim() != normalizedCardId ||
        !transactionModel.isFinanciallySettled) {
      throw StateError(
        'A compra deve ser uma despesa efetivada no cartão de saldo.',
      );
    }
    await _callFunction('registerBalanceCardPurchase', {
      'cardId': normalizedCardId,
      'transactionWalletId': transactionWallet.id,
      'transaction': transactionModel.toMap(),
      if (receipt != null) 'receipt': receipt.toMap(),
    });
  }

  Future<CreditCardInvoiceModel> initializeCurrentInvoice({
    required String cardId,
    required double amount,
    DateTime? referenceDate,
  }) async {
    _requireUserId();
    if (!amount.isFinite || amount < 0) {
      throw ArgumentError.value(amount, 'amount', 'Informe um valor válido.');
    }
    final date = referenceDate ?? DateTime.now();
    final result = await _callFunction('initializeCreditCardInvoice', {
      'cardId': cardId.trim(),
      'amount': amount,
      'referenceDate': date.toIso8601String(),
    });
    return CreditCardInvoiceModel.fromMap(result);
  }

  Future<CreditCardInvoiceModel> payInvoice({
    required String cardId,
    required String invoiceId,
    required int expectedRevision,
    String? walletId,
    int? amountCents,
  }) async {
    final normalizedCardId = cardId.trim();
    final normalizedInvoiceId = invoiceId.trim();
    if (normalizedCardId.isEmpty || normalizedInvoiceId.isEmpty) {
      throw ArgumentError('O cartão e a fatura precisam ser identificados.');
    }
    final data = await _runInvoiceCommand('payCreditCardInvoice', {
      'cardId': normalizedCardId,
      'invoiceId': normalizedInvoiceId,
      'walletId': walletId?.trim(),
      'amountCents': amountCents,
      'expectedRevision': expectedRevision,
    });
    return CreditCardInvoiceModel.fromMap(
      Map<String, dynamic>.from(data['invoice'] as Map),
    );
  }

  Future<CreditCardInvoiceModel> reopenInvoice({
    required String cardId,
    required String invoiceId,
    required int expectedRevision,
    required String reason,
    required bool confirmed,
  }) async {
    final normalizedReason = reason.trim();
    if (normalizedReason.isEmpty) {
      throw ArgumentError('Informe o motivo da reabertura.');
    }
    if (!confirmed) {
      throw ArgumentError('Confirme explicitamente a reabertura.');
    }
    final data = await _runInvoiceCommand('reopenCreditCardInvoice', {
      'cardId': cardId.trim(),
      'invoiceId': invoiceId.trim(),
      'expectedRevision': expectedRevision,
      'reason': normalizedReason,
      'confirmed': true,
    });
    return CreditCardInvoiceModel.fromMap(
      Map<String, dynamic>.from(data['invoice'] as Map),
    );
  }

  Future<CreditCardInvoiceModel> closeInvoice({
    required String cardId,
    required String invoiceId,
    required int expectedRevision,
  }) async {
    final data = await _runInvoiceCommand('closeCreditCardInvoice', {
      'cardId': cardId.trim(),
      'invoiceId': invoiceId.trim(),
      'expectedRevision': expectedRevision,
    });
    return CreditCardInvoiceModel.fromMap(
      Map<String, dynamic>.from(data['invoice'] as Map),
    );
  }

  Future<CreditCardInvoiceHistory> getInvoiceHistory({
    required String cardId,
    required String invoiceId,
  }) async {
    final data = await _callFunction('getCreditCardInvoiceHistory', {
      'cardId': cardId.trim(),
      'invoiceId': invoiceId.trim(),
    });
    return CreditCardInvoiceHistory.fromMap(data);
  }

  Future<CreditCardCreditLedger> getCardCreditLedger({
    required String cardId,
  }) async {
    final data = await _callFunction('getCreditCardCreditHistory', {
      'cardId': cardId.trim(),
    });
    return CreditCardCreditLedger.fromMap(data);
  }

  Future<Map<String, dynamic>> payCardCreditRecovery({
    required String cardId,
    required String recoveryId,
    required int amountCents,
    required int expectedRevision,
  }) => _runInvoiceCommand('payCardCreditRecovery', {
    'cardId': cardId.trim(),
    'recoveryId': recoveryId.trim(),
    'amountCents': amountCents,
    'expectedRevision': expectedRevision,
  });

  Future<Map<String, dynamic>> reverseCardCreditApplication({
    required String cardId,
    required String applicationId,
    required int amountCents,
    required int expectedRevision,
    required String reason,
  }) {
    if (reason.trim().isEmpty) {
      throw ArgumentError('Informe o motivo da reversão da aplicação.');
    }
    return _runInvoiceCommand('reverseCardCreditApplication', {
      'cardId': cardId.trim(),
      'applicationId': applicationId.trim(),
      'amountCents': amountCents,
      'expectedRevision': expectedRevision,
      'reason': reason.trim(),
    });
  }

  Future<Map<String, dynamic>> definePurchaseResponsibilities({
    required String cardId,
    required String transactionWalletId,
    required String transactionId,
    required int expectedRevision,
    required Map<String, double> memberShares,
    required String reason,
  }) {
    if (reason.trim().isEmpty) {
      throw ArgumentError('Informe o motivo da divisão de responsabilidades.');
    }
    return _runResponsibilityCommand({
      'cardId': cardId.trim(),
      'transactionWalletId': transactionWalletId.trim(),
      'transactionId': transactionId.trim(),
      'expectedRevision': expectedRevision,
      'memberShares': memberShares,
      'reason': reason.trim(),
    });
  }

  Future<Map<String, dynamic>> _runResponsibilityCommand(
    Map<String, dynamic> request,
  ) async {
    const operation = 'defineCardPurchaseResponsibilities';
    final uid = _requireUserId();
    final walletId = request['transactionWalletId'] as String;
    final fingerprint = invoiceCommandFingerprint(request);
    final entityId = [request['cardId'], null].join(':');
    final pending = await _invoiceCommandStore.find(
      operation: operation, entityId: entityId,
      payloadFingerprint: fingerprint,
    );
    final unresolved = await _invoiceCommandStore.findUnresolved(
      uid: uid, walletId: walletId, operation: operation,
    );
    if (unresolved != null && unresolved.payloadFingerprint != fingerprint) {
      throw StateError('Há uma mudança de responsabilidade sem confirmação. Recupere-a antes de continuar.');
    }
    if (pending != null && (pending.uid != uid ||
        pending.walletId != walletId || pending.payload == null)) {
      throw StateError('A mudança de responsabilidade pendente não pode ser recuperada com segurança.');
    }
    final commandId = pending?.commandId ?? const Uuid().v4();
    final payload = pending?.payload ?? <String, dynamic>{
      ...request, 'commandId': commandId,
    };
    if (pending == null) {
      await _invoiceCommandStore.save(PendingInvoiceCommand(
        commandId: commandId, operation: operation, entityId: entityId,
        payloadFingerprint: fingerprint, uid: uid, walletId: walletId,
        payload: payload,
      ));
    }
    return _completeResponsibilityCommand(uid: uid,
      commandId: commandId, payload: payload);
  }

  Future<Map<String, dynamic>> _completeResponsibilityCommand({
    required String uid,
    required String commandId,
    required Map<String, dynamic> payload,
  }) async {
    var result = await _callFunction('defineCardPurchaseResponsibilities', payload);
    if (_requireUserId() != uid) throw StateError('Sessão alterada durante a operação financeira.');
    if (result['reconciliationStatus'] == 'pending') {
      final reconciliationId = result['reconciliationId']?.toString().trim() ?? '';
      if (reconciliationId.isEmpty) throw StateError('A reconciliação financeira permanece pendente.');
      final response = await _callFunction('reconcileSettlementAmendment',
        {'reconciliationId': reconciliationId});
      final reconciliation = Map<String, dynamic>.from(
        response['reconciliation'] as Map? ?? const <String, dynamic>{});
      final status = reconciliation['status']?.toString();
      if (status != 'applied' && status != 'notRequired') {
        throw StateError('A reconciliação financeira permanece pendente.');
      }
      result = {...result, 'reconciliationStatus': status, 'completed': true};
    }
    if (result['completed'] != true) {
      throw StateError('O resultado da responsabilidade ainda não foi confirmado.');
    }
    if (_requireUserId() != uid) throw StateError('Sessão alterada durante a operação financeira.');
    await _invoiceCommandStore.remove(commandId);
    return result;
  }

  Future<Map<String, dynamic>?> recoverPendingPurchaseResponsibilities({
    required String walletId,
  }) async {
    const operation = 'defineCardPurchaseResponsibilities';
    final uid = _requireUserId();
    final pending = await _invoiceCommandStore.findUnresolved(
      uid: uid, walletId: walletId, operation: operation,
    );
    if (pending == null) return null;
    final payload = pending.payload;
    if (payload == null || payload['commandId'] != pending.commandId ||
        payload['transactionWalletId'] != walletId ||
        invoiceCommandFingerprint({
          for (final entry in payload.entries)
            if (entry.key != 'commandId') entry.key: entry.value,
        }) != pending.payloadFingerprint) {
      throw StateError('Comando de responsabilidade persistido inconsistente.');
    }
    return _completeResponsibilityCommand(uid: uid,
      commandId: pending.commandId, payload: payload);
  }

  Future<Map<String, dynamic>> _runInvoiceCommand(
    String operation,
    Map<String, dynamic> payload,
  ) async {
    final entityId = [
      payload['cardId'],
      payload['invoiceId'] ?? payload['recoveryId'] ?? payload['applicationId'],
    ].join(':');
    final stablePayload = Map<String, dynamic>.from(payload)
      ..removeWhere((_, value) => value == null);
    final fingerprint = invoiceCommandFingerprint(stablePayload);
    final pending = await _invoiceCommandStore.find(
      operation: operation,
      entityId: entityId,
      payloadFingerprint: fingerprint,
    );
    final commandId = pending?.commandId ?? const Uuid().v4();
    if (pending == null) {
      await _invoiceCommandStore.save(
        PendingInvoiceCommand(
          commandId: commandId,
          operation: operation,
          entityId: entityId,
          payloadFingerprint: fingerprint,
        ),
      );
    }
    var result = await _callFunction(operation, {
      ...stablePayload,
      'commandId': commandId,
    });
    if (result['reconciliationStatus'] == 'pending') {
      final reconciliationId =
          result['reconciliationId']?.toString().trim() ?? '';
      if (reconciliationId.isEmpty) {
        throw StateError('A reconciliação financeira permanece pendente.');
      }
      final reconciliationResult = await _callFunction(
        'reconcileSettlementAmendment',
        {'reconciliationId': reconciliationId},
      );
      final reconciliation = Map<String, dynamic>.from(
        reconciliationResult['reconciliation'] as Map? ??
            const <String, dynamic>{},
      );
      final status = reconciliation['status']?.toString();
      if (status != 'applied' && status != 'notRequired') {
        throw StateError('A reconciliação financeira permanece pendente.');
      }
      result = <String, dynamic>{
        ...result,
        'reconciliationStatus': status,
        'completed': true,
      };
    }
    await _invoiceCommandStore.remove(commandId);
    return result;
  }

  void _validateTransactionWallet({
    required WalletModel wallet,
    required String userId,
    required TransactionModel transactionModel,
  }) {
    if (wallet.id.trim() != transactionModel.walletId.trim()) {
      throw StateError('A transação não pertence à carteira informada.');
    }

    if (wallet.isShared && !wallet.hasMember(userId)) {
      throw StateError('O usuário não participa da carteira compartilhada.');
    }

    if (wallet.isIndividual && !wallet.isOwner(userId)) {
      throw StateError('O usuário não é titular da carteira individual.');
    }
  }

  DocumentReference<Map<String, dynamic>> _cardReference(String cardId) {
    return _firestore.collection(_cardsCollection).doc(cardId);
  }

  DocumentReference<Map<String, dynamic>> _walletReference({
    required String userId,
    required String walletId,
  }) {
    if (walletId == _legacyMainWalletId) {
      return _firestore
          .collection(_usersCollection)
          .doc(userId)
          .collection(_walletsCollection)
          .doc(_legacyMainWalletId);
    }

    return _firestore.collection(_walletsCollection).doc(walletId);
  }

  void _validateIndividualWallet({
    required DocumentSnapshot<Map<String, dynamic>> document,
    required String ownerMemberId,
  }) {
    if (!document.exists || document.data() == null) {
      throw StateError('Carteira vinculada não encontrada.');
    }

    final data = document.data()!;
    final isLegacyMainWallet =
        document.reference.path ==
        '$_usersCollection/$ownerMemberId/'
            '$_walletsCollection/$_legacyMainWalletId';
    final rawOwnerId = data['ownerId']?.toString().trim() ?? '';
    final rawType = data['type']?.toString().trim() ?? '';
    final ownerId = rawOwnerId.isEmpty && isLegacyMainWallet
        ? ownerMemberId
        : rawOwnerId;
    final type = rawType.isEmpty && isLegacyMainWallet ? 'individual' : rawType;

    if (ownerId != ownerMemberId || type != 'individual') {
      throw StateError(
        'O cartão precisa estar vinculado a uma carteira individual do titular.',
      );
    }
  }

  void _validateBillingDay(int day, String argumentName) {
    if (day < 1 || day > 31) {
      throw ArgumentError.value(
        day,
        argumentName,
        'O dia precisa estar entre 1 e 31.',
      );
    }
  }

  String _requireUserId() {
    final userId = _auth.currentUser?.uid.trim();

    if (userId == null || userId.isEmpty) {
      throw StateError('É necessário estar autenticado.');
    }

    return userId;
  }
}
