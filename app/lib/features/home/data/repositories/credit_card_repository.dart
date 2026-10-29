import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';

import '../models/credit_card_invoice_model.dart';
import '../models/credit_card_model.dart';
import '../models/wallet_model.dart';
import 'wallet_repository.dart';
import '../../../transactions/data/models/transaction_model.dart';

class CreditCardRepository {
  static const String _cardsCollection = 'creditCards';
  static const String _invoicesCollection = 'invoices';
  static const String _chargesCollection = 'charges';
  static const String _walletsCollection = 'wallets';
  static const String _usersCollection = 'users';
  static const String _legacyMainWalletId = 'principal';

  final FirebaseFirestore _firestore;
  final FirebaseAuth _auth;
  final Future<Map<String, dynamic>> Function(String, Map<String, dynamic>)? _callable;

  CreditCardRepository({
    FirebaseFirestore? firestore,
    FirebaseAuth? auth,
    Future<Map<String, dynamic>> Function(String, Map<String, dynamic>)? callable,
  }) : _firestore = firestore ?? FirebaseFirestore.instance,
       _auth = auth ?? FirebaseAuth.instance,
       _callable = callable;

  Future<Map<String, dynamic>> _callFunction(
    String name,
    Map<String, dynamic> payload,
  ) async {
    final callable = _callable;
    if (callable != null) return callable(name, payload);
    final result = await FirebaseFunctions.instance.httpsCallable(name).call(payload);
    return Map<String, dynamic>.from(result.data as Map);
  }

  String? get currentUserId => _auth.currentUser?.uid.trim();

  Future<List<CreditCardModel>> getCards() async {
    final userId = _requireUserId();
    final snapshot = await _firestore
        .collection(_cardsCollection)
        .where('ownerMemberId', isEqualTo: userId)
        .get();

    final cards =
        snapshot.docs
            .map((document) {
              final data = Map<String, dynamic>.from(document.data());
              data['id'] = document.id;
              return CreditCardModel.fromMap(data);
            })
            .toList(growable: true)
          ..sort(
            (first, second) =>
                first.name.toLowerCase().compareTo(second.name.toLowerCase()),
          );

    return List<CreditCardModel>.unmodifiable(cards);
  }

  Future<List<CreditCardModel>> getActiveCards() async {
    final cards = await getCards();
    return List<CreditCardModel>.unmodifiable(
      cards.where((card) => card.isActive),
    );
  }

  /// Returns cards usable in the selected wallet context without exposing a
  /// private partner card in Solo or Nós.
  Future<List<CreditCardModel>> getEligibleCards({
    required WalletModel wallet,
    required String currentUserId,
  }) async {
    _requireUserId();
    final snapshot = await _firestore.collection(_cardsCollection).get();
    final cards = snapshot.docs.map((document) {
      final data = Map<String, dynamic>.from(document.data())
        ..['id'] = document.id;
      return CreditCardModel.fromMap(data);
    }).toList();
    final shared = wallet.isShared;
    final eligible = cards
        .where(
          (card) =>
              card.isActive &&
              (card.ownerMemberId == currentUserId ||
                  (shared &&
                      card.sharedWithHousehold &&
                      wallet.memberIds.contains(card.ownerMemberId))),
        )
        .toList(growable: false);
    assert(() {
      final active = cards.where((card) => card.isActive).toList();
      final activeBalance = active.where((card) => card.isBalance).length;
      final activeCredit = active.where((card) => card.isCredit).length;
      final deniedByOwnership = active
          .where(
            (card) =>
                card.ownerMemberId != currentUserId &&
                !(shared &&
                    card.sharedWithHousehold &&
                    wallet.memberIds.contains(card.ownerMemberId)),
          )
          .length;
      debugPrint(
        'CreditCardRepository eligibility: total=${cards.length}, '
        'inactive=${cards.length - active.length}, '
        'activeBalance=$activeBalance, activeCredit=$activeCredit, '
        'excludedOwnershipOrSharing=$deniedByOwnership, '
        'eligible=${eligible.length}.',
      );
      return true;
    }());
    return List.unmodifiable(eligible);
  }

  Future<CreditCardModel?> getCardById(String cardId) async {
    final userId = _requireUserId();
    final normalizedCardId = cardId.trim();

    if (normalizedCardId.isEmpty) {
      return null;
    }

    final document = await _cardReference(normalizedCardId).get();

    if (!document.exists || document.data() == null) {
      return null;
    }

    final data = Map<String, dynamic>.from(document.data()!);
    data['id'] = document.id;
    final card = CreditCardModel.fromMap(data);

    if (card.ownerMemberId != userId) {
      return null;
    }

    return card;
  }

  /// Reads a card for an operation in a shared wallet without changing the
  /// private owner-only semantics of [getCardById].
  Future<CreditCardModel?> getAuthorizedCardById({
    required String cardId,
    required WalletModel transactionWallet,
  }) async {
    final userId = _requireUserId();
    if (!transactionWallet.isShared || !transactionWallet.hasMember(userId)) {
      return getCardById(cardId);
    }
    final document = await _cardReference(cardId.trim()).get();
    if (!document.exists || document.data() == null) return null;
    final card = CreditCardModel.fromMap({
      ...document.data()!,
      'id': document.id,
    });
    final isOwner = card.ownerMemberId == userId;
    final isAuthorizedSharedCard =
        card.sharedWithHousehold &&
        transactionWallet.memberIds.contains(card.ownerMemberId);
    if (!isOwner && !isAuthorizedSharedCard) return null;
    return card;
  }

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

    final cardDocument = _firestore.collection(_cardsCollection).doc();
    final card = CreditCardModel(
      id: cardDocument.id,
      ownerMemberId: userId,
      walletId: normalizedWalletId?.isEmpty == true ? null : normalizedWalletId,
      name: normalizedName,
      lastFourDigits: normalizedDigits == null || normalizedDigits.isEmpty
          ? null
          : normalizedDigits,
      modality: modality,
      creditLimit: creditLimit,
      closingDay: closingDay,
      dueDay: dueDay,
      balanceAmount: balanceAmount,
      sharedWithHousehold: sharedWithHousehold,
    );

    await cardDocument.set(card.toMap());

    return card;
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
    final card = await getCardById(cardId);

    if (card == null) {
      throw StateError('Cartão não encontrado.');
    }
    if (!card.isCredit) return const [];

    final snapshot = await _cardReference(
      card.id,
    ).collection(_invoicesCollection).get();
    final invoices =
        snapshot.docs
            .map((document) => CreditCardInvoiceModel.fromMap(document.data()))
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

  Future<List<TransactionModel>> getCardPurchases({
    required String cardId,
    WalletModel? transactionWallet,
  }) async {
    final card = transactionWallet == null
        ? await getCardById(cardId)
        : await getAuthorizedCardById(
            cardId: cardId,
            transactionWallet: transactionWallet,
          );
    if (card == null) return const [];
    final charges = await _cardReference(
      card.id,
    ).collection(_chargesCollection).get();
    final ids = charges.docs.map((doc) => doc.id).toSet();
    if (ids.isEmpty) return const [];
    final transactions = await _firestore
        .collectionGroup('transactions')
        .where('paymentSourceId', isEqualTo: card.id)
        .get();
    final result =
        transactions.docs
            .where((doc) => ids.contains(doc.id))
            .map(
              (doc) => TransactionModel.fromMap({...doc.data(), 'id': doc.id}),
            )
            .toList()
          ..sort((a, b) => b.date.compareTo(a.date));
    return List<TransactionModel>.unmodifiable(result);
  }

  Future<List<TransactionModel>> getInvoicePurchases({
    required String cardId,
    required String invoiceId,
  }) async {
    final card = await getCardById(cardId);
    if (card == null) return const [];
    final chargeDocs = await _cardReference(card.id)
        .collection(_chargesCollection)
        .where('invoiceId', isEqualTo: invoiceId)
        .get();
    final ids = chargeDocs.docs.map((doc) => doc.id).toSet();
    if (ids.isEmpty) return const [];
    final transactionDocs = await _firestore
        .collectionGroup('transactions')
        .where('paymentSourceId', isEqualTo: card.id)
        .get();
    final result =
        transactionDocs.docs
            .where((doc) => ids.contains(doc.id))
            .map(
              (doc) => TransactionModel.fromMap({...doc.data(), 'id': doc.id}),
            )
            .toList()
          ..sort((a, b) => b.date.compareTo(a.date));
    return List<TransactionModel>.unmodifiable(result);
  }

  Future<CreditCardModel> updateCard({required CreditCardModel card}) async {
    final userId = _requireUserId();
    if (card.ownerMemberId != userId) {
      throw StateError('Você não pode editar este cartão.');
    }
    final current = await _cardReference(card.id).get();
    final currentData = current.data() ?? <String, dynamic>{};
    if (card.sharedWithHousehold != (currentData['sharedWithHousehold'] == true)) {
      throw StateError(
        'O compartilhamento deve ser alterado pela operação segura de carteira Nós.',
      );
    }
    _validateCardInput(
      name: card.name,
      modality: card.modality,
      creditLimit: card.creditLimit,
      closingDay: card.closingDay,
      dueDay: card.dueDay,
      balanceAmount: card.balanceAmount,
    );
    if (card.walletId != null && card.walletId!.isNotEmpty) {
      final document = await _walletReference(
        userId: userId,
        walletId: card.walletId!,
      ).get();
      _validateIndividualWallet(document: document, ownerMemberId: userId);
    }
    final writable = card.toMap()
      ..remove('ownerMemberId')
      ..remove('sharedWithHousehold')
      ..remove('householdWalletId');
    await _cardReference(card.id).set(writable, SetOptions(merge: true));
    return card;
  }

  Future<void> setHouseholdSharing({
    required String cardId,
    required String householdWalletId,
    required bool enabled,
  }) async {
    await FirebaseFunctions.instance.httpsCallable('setHouseholdSharing').call({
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
    final card = await getCardById(cardId);
    if (card == null) throw StateError('Cartão não encontrado.');
    await _cardReference(card.id).update({'isActive': isActive});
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
    final card = await getCardById(cardId);
    if (card == null) throw StateError('Cartão não encontrado.');
    if (await cardHasFinancialHistory(cardId)) {
      throw StateError(
        'Este cartão possui histórico financeiro e deve ser arquivado.',
      );
    }
    await _cardReference(card.id).delete();
  }

  Future<CreditCardInvoiceModel> registerPurchase({
    required String cardId,
    required TransactionModel transactionModel,
    required WalletModel transactionWallet,
  }) async {
    final userId = _requireUserId();
    final normalizedCardId = cardId.trim();
    final normalizedTransactionId = transactionModel.id.trim();
    final paidByMemberId = transactionModel.paidByMemberId?.trim() ?? '';
    final amount = transactionModel.value;
    final purchaseDate = transactionModel.date;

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

    if (paidByMemberId != userId) {
      throw StateError(
        'Somente o titular pode registrar uma compra neste cartão.',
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
    await FirebaseFunctions.instance
        .httpsCallable('registerBalanceCardPurchase')
        .call({
          'cardId': normalizedCardId,
          'transactionWalletId': transactionWallet.id,
          'transaction': transactionModel.toMap(),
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
    final result = await FirebaseFunctions.instance
        .httpsCallable('initializeCreditCardInvoice')
        .call({
          'cardId': cardId.trim(),
          'amount': amount,
          'referenceDate': date.toIso8601String(),
        });
    return CreditCardInvoiceModel.fromMap(
      Map<String, dynamic>.from(result.data as Map),
    );
  }

  Future<CreditCardInvoiceModel> payInvoice({
    required String cardId,
    required String invoiceId,
    String? walletId,
    DateTime? paidAt,
  }) async {
    final normalizedCardId = cardId.trim();
    final normalizedInvoiceId = invoiceId.trim();
    if (normalizedCardId.isEmpty || normalizedInvoiceId.isEmpty) {
      throw ArgumentError('O cartão e a fatura precisam ser identificados.');
    }
    final data = await _callFunction('payCreditCardInvoice', {
      'cardId': normalizedCardId,
      'invoiceId': normalizedInvoiceId,
      'walletId': walletId?.trim(),
      'paidAt': paidAt?.toIso8601String(),
    });
    return CreditCardInvoiceModel.fromMap(
      Map<String, dynamic>.from(data['invoice'] as Map),
    );
  }

  DocumentReference<Map<String, dynamic>> _transactionReference({
    required String userId,
    required WalletModel wallet,
    required String transactionId,
  }) {
    if (wallet.isShared) {
      return _firestore
          .collection(_walletsCollection)
          .doc(wallet.id)
          .collection('transactions')
          .doc(transactionId);
    }

    return _firestore
        .collection(_usersCollection)
        .doc(userId)
        .collection('transactions')
        .doc(transactionId);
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

  void _validatePersistedCreditPurchase({
    required TransactionModel persisted,
    required TransactionModel requested,
    required String cardId,
  }) {
    if (persisted.id.trim() != requested.id.trim() ||
        persisted.type != 'expense' ||
        persisted.paymentMethod != 'creditCard' ||
        persisted.paymentSourceId?.trim() != cardId ||
        persisted.walletId.trim() != requested.walletId.trim() ||
        persisted.paidByMemberId?.trim() != requested.paidByMemberId?.trim() ||
        !_amountsMatch(persisted.value, requested.value)) {
      throw StateError('O transactionId já pertence a outra compra.');
    }
  }

  bool _canConvertPendingPurchase({
    required TransactionModel persisted,
    required TransactionModel requested,
  }) =>
      persisted.isFinanciallyPending &&
      persisted.id.trim() == requested.id.trim() &&
      persisted.walletId.trim() == requested.walletId.trim() &&
      persisted.type == 'expense' &&
      requested.type == 'expense' &&
      _amountsMatch(persisted.value, requested.value);

  bool _amountsMatch(double first, double second) {
    return (first * 100).round() == (second * 100).round();
  }

  bool _hasSufficientBalance(double balance, double amount) {
    return (balance * 100).round() >= (amount * 100).round();
  }

  double _parseDouble(dynamic value) {
    if (value is num) {
      return value.toDouble();
    }

    return double.tryParse(value?.toString() ?? '') ?? 0;
  }

  CreditCardInvoiceModel _buildInvoice({
    required CreditCardModel card,
    required DateTime purchaseDate,
  }) {
    if (!card.isCredit || card.closingDay == null || card.dueDay == null) {
      throw StateError('Cartão sem ciclo de fatura.');
    }
    final closingDay = card.closingDay!;
    final dueDay = card.dueDay!;
    var referenceYear = purchaseDate.year;
    var referenceMonth = purchaseDate.month;

    if (purchaseDate.day > closingDay) {
      final nextMonth = DateTime(referenceYear, referenceMonth + 1);
      referenceYear = nextMonth.year;
      referenceMonth = nextMonth.month;
    }

    final closingDate = _dateWithClampedDay(
      referenceYear,
      referenceMonth,
      closingDay,
    );
    final dueMonth = dueDay > closingDay
        ? DateTime(referenceYear, referenceMonth)
        : DateTime(referenceYear, referenceMonth + 1);
    final dueDate = _dateWithClampedDay(dueMonth.year, dueMonth.month, dueDay);
    final now = DateTime.now();
    final invoiceId =
        '${referenceYear.toString().padLeft(4, '0')}-'
        '${referenceMonth.toString().padLeft(2, '0')}';

    return CreditCardInvoiceModel(
      id: invoiceId,
      cardId: card.id,
      ownerMemberId: card.ownerMemberId,
      referenceYear: referenceYear,
      referenceMonth: referenceMonth,
      closingDate: closingDate,
      dueDate: dueDate,
      createdAt: now,
      updatedAt: now,
    );
  }

  CreditCardInvoiceModel _invoiceWithTotal(
    CreditCardInvoiceModel invoice,
    double total,
    DateTime updatedAt, {
    double? initialBalance,
  }) {
    return CreditCardInvoiceModel(
      id: invoice.id,
      cardId: invoice.cardId,
      ownerMemberId: invoice.ownerMemberId,
      referenceYear: invoice.referenceYear,
      referenceMonth: invoice.referenceMonth,
      closingDate: invoice.closingDate,
      dueDate: invoice.dueDate,
      total: total,
      initialBalance: initialBalance ?? invoice.initialBalance,
      status: invoice.status,
      paidAt: invoice.paidAt,
      paymentWalletId: invoice.paymentWalletId,
      createdAt: invoice.createdAt,
      updatedAt: updatedAt,
    );
  }

  CreditCardInvoiceModel _paidInvoice(
    CreditCardInvoiceModel invoice, {
    required DateTime paymentDate,
    required String paymentWalletId,
  }) {
    return CreditCardInvoiceModel(
      id: invoice.id,
      cardId: invoice.cardId,
      ownerMemberId: invoice.ownerMemberId,
      referenceYear: invoice.referenceYear,
      referenceMonth: invoice.referenceMonth,
      closingDate: invoice.closingDate,
      dueDate: invoice.dueDate,
      total: invoice.total,
      initialBalance: invoice.initialBalance,
      status: CreditCardInvoiceModel.paidStatus,
      paidAt: paymentDate,
      paymentWalletId: paymentWalletId,
      createdAt: invoice.createdAt,
      updatedAt: paymentDate,
    );
  }

  DateTime _dateWithClampedDay(int year, int month, int day) {
    final lastDay = DateTime(year, month + 1, 0).day;
    final safeDay = day > lastDay ? lastDay : day;
    return DateTime(year, month, safeDay);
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
