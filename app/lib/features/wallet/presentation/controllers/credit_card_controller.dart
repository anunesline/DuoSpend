import 'package:flutter/foundation.dart';

import '../../../home/data/models/credit_card_invoice_model.dart';
import '../../../home/data/models/shared_card_invoice_summary.dart';
import '../../../home/data/models/credit_card_model.dart';
import '../../../home/data/models/wallet_model.dart';
import '../../../home/data/repositories/credit_card_repository.dart';
import '../../../home/data/repositories/wallet_repository.dart';
import '../../../transactions/data/models/transaction_model.dart';

class CreditCardController extends ChangeNotifier {
  final CreditCardRepository _repository;
  final Future<List<WalletModel>> Function()? _loadWallets;

  CreditCardController({CreditCardRepository? repository, this._loadWallets})
    : _repository = repository ?? CreditCardRepository();

  List<CreditCardModel> _cards = const [];
  final Map<String, List<CreditCardInvoiceModel>> _invoicesByCardId = {};
  final Map<String, List<SharedCardInvoiceSummary>> _sharedSummariesByCardId = {};
  final Map<String, List<TransactionModel>> _purchasesByCardId = {};

  bool _isLoading = false;
  final Set<String> _processingIds = {};
  String? _errorMessage;
  bool _disposed = false;

  List<CreditCardModel> get cards => List<CreditCardModel>.unmodifiable(_cards);

  bool get isLoading => _isLoading;
  String? get errorMessage => _errorMessage;
  bool get hasCards => _cards.isNotEmpty;
  String? get currentUserId => _repository.currentUserId;

  List<SharedCardInvoiceSummary> sharedSummariesFor(String cardId) =>
      List.unmodifiable(_sharedSummariesByCardId[cardId] ?? const []);

  bool isProcessing(String id) {
    return _processingIds.contains(id.trim());
  }

  List<CreditCardInvoiceModel> invoicesFor(String cardId) {
    return List<CreditCardInvoiceModel>.unmodifiable(
      _invoicesByCardId[cardId] ?? const [],
    );
  }

  List<TransactionModel> purchasesFor(String cardId) =>
      _purchasesByCardId[cardId] is CardPurchaseHistory
      ? _purchasesByCardId[cardId]!
      : List<TransactionModel>.unmodifiable(_purchasesByCardId[cardId] ?? const []);

  Future<void> loadPurchases(String cardId) async {
    final normalized = cardId.trim();
    if (normalized.isEmpty || isProcessing('purchases:$normalized')) return;
    _setProcessing('purchases:$normalized', true);
    try {
      _purchasesByCardId[normalized] = await _repository.getCardPurchases(
        cardId: normalized,
      );
      _errorMessage = null;
    } catch (error) {
      _purchasesByCardId.remove(normalized);
      _errorMessage = error is StateError
          ? error.message
          : 'Não foi possível carregar as compras do cartão.';
      debugPrint('Erro ao carregar compras: $error');
    } finally {
      _setProcessing('purchases:$normalized', false);
    }
  }

  Future<List<TransactionModel>> loadInvoicePurchases({
    required String cardId,
    required String invoiceId,
  }) {
    return _repository.getInvoicePurchases(
      cardId: cardId,
      invoiceId: invoiceId,
    );
  }

  Future<CreditCardModel?> updateCard(CreditCardModel card) async {
    if (isProcessing('update:${card.id}')) return null;
    _setProcessing('update:${card.id}', true);
    try {
      final updated = await _repository.updateCard(card: card);
      _cards = _cards
          .map((item) => item.id == updated.id ? updated : item)
          .toList();
      _errorMessage = null;
      return updated;
    } catch (error) {
      _errorMessage = _formatError(error);
      return null;
    } finally {
      _setProcessing('update:${card.id}', false);
    }
  }

  Future<bool> setHouseholdSharing({
    required String cardId,
    required String householdWalletId,
    required bool enabled,
  }) async {
    if (isProcessing('sharing:$cardId')) return false;
    _setProcessing('sharing:$cardId', true);
    try {
      await _repository.setHouseholdSharing(
        cardId: cardId,
        householdWalletId: householdWalletId,
        enabled: enabled,
      );
      await loadCards();
      return true;
    } catch (error) {
      _errorMessage = _formatError(error);
      return false;
    } finally {
      _setProcessing('sharing:$cardId', false);
    }
  }

  Future<bool> setCardActive(CreditCardModel card, bool isActive) async {
    if (isProcessing('active:${card.id}')) return false;
    _setProcessing('active:${card.id}', true);
    try {
      await _repository.setCardActive(cardId: card.id, isActive: isActive);
      _cards = _cards
          .map(
            (item) =>
                item.id == card.id ? item.copyWith(isActive: isActive) : item,
          )
          .toList();
      return true;
    } catch (error) {
      _errorMessage = _formatError(error);
      return false;
    } finally {
      _setProcessing('active:${card.id}', false);
    }
  }

  Future<bool> deleteCard(CreditCardModel card) async {
    if (isProcessing('delete:${card.id}')) return false;
    _setProcessing('delete:${card.id}', true);
    try {
      await _repository.deleteCard(cardId: card.id);
      _cards = _cards.where((item) => item.id != card.id).toList();
      return true;
    } catch (error) {
      _errorMessage = _formatError(error);
      return false;
    } finally {
      _setProcessing('delete:${card.id}', false);
    }
  }

  Future<void> loadCards() async {
    _setLoading(true);

    try {
      final ownCards = await _repository.getCards();
      final wallets =
          await (_loadWallets?.call() ??
              WalletRepository().getAllUserWallets());
      final sharedCards = <CreditCardModel>[];
      final userId = _repository.currentUserId;
      if (userId != null) {
        for (final wallet in wallets.where((item) => item.isShared)) {
          sharedCards.addAll(
            await _repository.getEligibleCards(
              wallet: wallet,
              currentUserId: userId,
            ),
          );
        }
      }
      _cards =
          {
            for (final card in [...ownCards, ...sharedCards]) card.id: card,
          }.values.toList(growable: false)..sort(
            (first, second) =>
                first.name.toLowerCase().compareTo(second.name.toLowerCase()),
          );
      _errorMessage = null;
    } catch (error) {
      _errorMessage = 'Não foi possível carregar os cartões.';
      debugPrint('Erro ao carregar cartões: $error');
    } finally {
      _setLoading(false);
    }
  }

  Future<CreditCardModel?> createCard({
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
    if (_isLoading) {
      return null;
    }

    _setLoading(true);

    try {
      final card = await _repository.createCard(
        name: name,
        walletId: walletId,
        modality: modality,
        creditLimit: creditLimit,
        closingDay: closingDay,
        dueDay: dueDay,
        balanceAmount: balanceAmount,
        lastFourDigits: lastFourDigits,
        sharedWithHousehold: false,
      );

      _cards = [..._cards, card]
        ..sort(
          (first, second) =>
              first.name.toLowerCase().compareTo(second.name.toLowerCase()),
        );
      _errorMessage = null;

      return card;
    } catch (error) {
      _errorMessage = _formatError(error);
      debugPrint('Erro ao criar cartão: $error');
      return null;
    } finally {
      _setLoading(false);
    }
  }

  Future<void> loadInvoices(String cardId) async {
    final normalizedCardId = cardId.trim();

    if (normalizedCardId.isEmpty || isProcessing(normalizedCardId)) {
      return;
    }

    _setProcessing(normalizedCardId, true);

    try {
      _invoicesByCardId[normalizedCardId] = await _repository.getInvoices(
        cardId: normalizedCardId,
      );
      _errorMessage = null;
    } catch (error) {
      _errorMessage = 'Não foi possível carregar as faturas.';
      debugPrint('Erro ao carregar faturas: $error');
    } finally {
      _setProcessing(normalizedCardId, false);
    }
  }

  Future<void> loadSharedInvoiceSummaries(String cardId) async {
    final id = cardId.trim();
    if (id.isEmpty || isProcessing('summaries:$id')) return;
    _setProcessing('summaries:$id', true);
    try {
      _sharedSummariesByCardId[id] =
          await _repository.getSharedInvoiceSummaries(cardId: id);
      _errorMessage = null;
    } catch (error) {
      _sharedSummariesByCardId.remove(id);
      _errorMessage = 'Não foi possível carregar o resumo da fatura.';
      debugPrint('Erro ao carregar resumo da fatura: $error');
    } finally {
      _setProcessing('summaries:$id', false);
    }
  }

  Future<bool> payInvoice({
    required CreditCardModel card,
    required CreditCardInvoiceModel invoice,
    String? walletId,
  }) async {
    final processingId = '${card.id}:${invoice.id}';

    if (isProcessing(processingId)) {
      return false;
    }

    _setProcessing(processingId, true);

    try {
      final paidInvoice = await _repository.payInvoice(
        cardId: card.id,
        invoiceId: invoice.id,
        expectedRevision: invoice.invoiceRevision,
        walletId: walletId,
      );

      final invoices = List<CreditCardInvoiceModel>.from(
        _invoicesByCardId[card.id] ?? const [],
      );
      final index = invoices.indexWhere((item) => item.id == paidInvoice.id);

      if (index == -1) {
        invoices.insert(0, paidInvoice);
      } else {
        invoices[index] = paidInvoice;
      }

      _invoicesByCardId[card.id] = invoices;
      await loadCards();
      _errorMessage = null;

      return true;
    } catch (error) {
      _errorMessage = _formatError(error);
      debugPrint('Erro ao pagar fatura: $error');
      return false;
    } finally {
      _setProcessing(processingId, false);
    }
  }

  Future<bool> reopenInvoice({
    required CreditCardModel card,
    required CreditCardInvoiceModel invoice,
    required String reason,
  }) async {
    final key = 'reopen:${card.id}:${invoice.id}';
    if (isProcessing(key)) return false;
    _setProcessing(key, true);
    try {
      final reopened = await _repository.reopenInvoice(
        cardId: card.id,
        invoiceId: invoice.id,
        expectedRevision: invoice.invoiceRevision,
        reason: reason,
        confirmed: true,
      );
      _replaceInvoice(card.id, reopened);
      _errorMessage = null;
      return true;
    } catch (error) {
      _errorMessage = _formatError(error);
      return false;
    } finally {
      _setProcessing(key, false);
    }
  }

  Future<bool> closeInvoice({
    required CreditCardModel card,
    required CreditCardInvoiceModel invoice,
  }) async {
    final key = 'close:${card.id}:${invoice.id}';
    if (isProcessing(key)) return false;
    _setProcessing(key, true);
    try {
      final closed = await _repository.closeInvoice(
        cardId: card.id,
        invoiceId: invoice.id,
        expectedRevision: invoice.invoiceRevision,
      );
      _replaceInvoice(card.id, closed);
      _errorMessage = null;
      return true;
    } catch (error) {
      _errorMessage = _formatError(error);
      return false;
    } finally {
      _setProcessing(key, false);
    }
  }

  Future<CreditCardInvoiceHistory> loadInvoiceHistory({
    required String cardId,
    required String invoiceId,
  }) => _repository.getInvoiceHistory(cardId: cardId, invoiceId: invoiceId);

  Future<CreditCardCreditLedger> loadCardCreditLedger(String cardId) =>
      _repository.getCardCreditLedger(cardId: cardId);

  Future<bool> payCreditRecovery({
    required String cardId,
    required String recoveryId,
    required int amountCents,
    required int expectedRevision,
  }) async {
    try {
      await _repository.payCardCreditRecovery(
        cardId: cardId,
        recoveryId: recoveryId,
        amountCents: amountCents,
        expectedRevision: expectedRevision,
      );
      _errorMessage = null;
      return true;
    } catch (error) {
      _errorMessage = _formatError(error);
      return false;
    }
  }

  Future<bool> reverseCreditApplication({
    required String cardId,
    required String applicationId,
    required int amountCents,
    required int expectedRevision,
    required String reason,
  }) async {
    try {
      await _repository.reverseCardCreditApplication(
        cardId: cardId,
        applicationId: applicationId,
        amountCents: amountCents,
        expectedRevision: expectedRevision,
        reason: reason,
      );
      _errorMessage = null;
      return true;
    } catch (error) {
      _errorMessage = _formatError(error);
      return false;
    }
  }

  Future<TransactionModel?> definePurchaseResponsibilities({
    required CreditCardModel card,
    required TransactionModel purchase,
    required Map<String, double> memberShares,
    required String reason,
  }) async {
    final key = 'responsibility:${card.id}:${purchase.id}';
    if (isProcessing(key)) return null;
    _setProcessing(key, true);
    try {
      final result = await _repository.definePurchaseResponsibilities(
        cardId: card.id,
        transactionWalletId: purchase.walletId,
        transactionId: purchase.id,
        expectedRevision: purchase.financialRevision,
        memberShares: memberShares,
        reason: reason,
      );
      final transaction = TransactionModel.fromMap(
        Map<String, dynamic>.from(result['transaction'] as Map),
      );
      final purchases = List<TransactionModel>.from(
        _purchasesByCardId[card.id] ?? const [],
      );
      final index = purchases.indexWhere((item) => item.id == transaction.id);
      if (index >= 0) purchases[index] = transaction;
      _purchasesByCardId[card.id] = purchases;
      _errorMessage = null;
      return transaction;
    } catch (error) {
      _errorMessage = _formatError(error);
      return null;
    } finally {
      _setProcessing(key, false);
    }
  }

  void _replaceInvoice(String cardId, CreditCardInvoiceModel invoice) {
    final invoices = List<CreditCardInvoiceModel>.from(
      _invoicesByCardId[cardId] ?? const [],
    );
    final index = invoices.indexWhere((item) => item.id == invoice.id);
    if (index == -1) {
      invoices.insert(0, invoice);
    } else {
      invoices[index] = invoice;
    }
    _invoicesByCardId[cardId] = invoices;
    notifyListeners();
  }

  Future<CreditCardInvoiceModel?> initializeCurrentInvoice({
    required CreditCardModel card,
    required double amount,
  }) async {
    final key = 'initial:${card.id}';
    if (isProcessing(key)) return null;
    _setProcessing(key, true);
    try {
      final invoice = await _repository.initializeCurrentInvoice(
        cardId: card.id,
        amount: amount,
      );
      await loadInvoices(card.id);
      await loadCards();
      _errorMessage = null;
      return invoice;
    } catch (error) {
      _errorMessage = _formatError(error);
      return null;
    } finally {
      _setProcessing(key, false);
    }
  }

  void clearError() {
    if (_disposed) return;
    _errorMessage = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  void _setLoading(bool value) {
    if (_disposed) return;
    _isLoading = value;
    notifyListeners();
  }

  void _setProcessing(String id, bool value) {
    if (_disposed) return;
    if (value) {
      _processingIds.add(id);
    } else {
      _processingIds.remove(id);
    }
    notifyListeners();
  }

  String _formatError(Object error) {
    return error
        .toString()
        .replaceFirst('Bad state: ', '')
        .replaceFirst('Invalid argument(s): ', '')
        .replaceFirst('Exception: ', '');
  }
}
