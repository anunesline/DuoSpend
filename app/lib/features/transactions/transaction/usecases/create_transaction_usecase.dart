import '../../../home/data/models/wallet_model.dart';
import '../../../home/data/repositories/credit_card_repository.dart';
import '../../../home/data/repositories/wallet_repository.dart';
import '../../../../shared/knowledge/taxonomy/duo_taxonomy.dart';
import '../../data/models/transaction_item_model.dart';
import '../../data/models/transaction_model.dart';
import '../../data/repositories/transaction_repository.dart';
import '../../domain/financial_split/financial_split_result.dart';
import '../../domain/financial_split/financial_split_rules.dart';
import '../../domain/financial_split/financial_split_service.dart';
import '../../domain/models/payment_method.dart';
import '../../domain/purchase/models/purchase_model.dart';
import '../../domain/purchase/services/balance_settlement_synchronizer.dart';
import '../../domain/services/shared_transaction_confirmation_service.dart';
import '../../domain/services/recurring_transaction_service.dart';
import '../../domain/services/pending_settlement_creation_store.dart';
import '../../domain/usecases/create_installment_transactions_usecase.dart';
import '../../domain/usecases/create_recurring_transaction_usecase.dart';

class CreateTransactionResult {
  final TransactionModel transaction;
  final WalletModel transactionWallet;
  final WalletModel? financialWallet;
  final FinancialSplitResult financialSplit;
  final List<TransactionModel> transactions;
  /// The source transaction may be committed while this projection is pending.
  final String settlementReconciliationStatus;

  const CreateTransactionResult({
    required this.transaction,
    required this.transactionWallet,
    this.financialWallet,
    required this.financialSplit,
    this.transactions = const [],
    this.settlementReconciliationStatus = 'notRequired',
  });
}

class CreateTransactionUseCase {
  final TransactionRepository _transactionRepository;
  final WalletRepository _walletRepository;
  final CreditCardRepository _creditCardRepository;
  final FinancialSplitService _financialSplitService;
  final BalanceSettlementSynchronizer _settlementSynchronizer;
  final SharedTransactionConfirmationService _confirmationService;
  final CreateRecurringTransactionUseCase? _createRecurringTransactionUseCase;
  final CreateInstallmentTransactionsUseCase
  _createInstallmentTransactionsUseCase;
  final PendingSettlementCreationStore _pendingCreationStore;

  CreateTransactionUseCase({
    required TransactionRepository transactionRepository,
    required WalletRepository walletRepository,
    CreditCardRepository? creditCardRepository,
    required FinancialSplitService financialSplitService,
    required BalanceSettlementSynchronizer settlementSynchronizer,
    SharedTransactionConfirmationService confirmationService =
        const SharedTransactionConfirmationService(),
    CreateRecurringTransactionUseCase? createRecurringTransactionUseCase,
    CreateInstallmentTransactionsUseCase createInstallmentTransactionsUseCase =
        const CreateInstallmentTransactionsUseCase(),
    PendingSettlementCreationStore pendingCreationStore =
        const PendingSettlementCreationStore(),
  }) : _transactionRepository = transactionRepository,
       _walletRepository = walletRepository,
       _creditCardRepository = creditCardRepository ?? CreditCardRepository(),
       _financialSplitService = financialSplitService,
       _settlementSynchronizer = settlementSynchronizer,
       _confirmationService = confirmationService,
       _createRecurringTransactionUseCase = createRecurringTransactionUseCase,
       _createInstallmentTransactionsUseCase =
           createInstallmentTransactionsUseCase,
       _pendingCreationStore = pendingCreationStore;

  Future<CreateTransactionResult> call({
    required String transactionId,
    required String description,
    required double value,
    required String type,
    required String walletId,
    required String category,
    required String subcategory,
    required String paidByMemberId,
    required String purchaseFor,
    required String? partnerMemberId,
    required List<TransactionItemModel> items,
    String? consumerId,
    String? splitType,
    Map<String, double>? customMemberShares,
    WalletModel? wallet,
    bool isRecurring = false,
    String? recurringFrequency,
    DateTime? recurringStartDate,
    DateTime? recurringEndDate,
    bool recurringNeverEnds = true,
    bool isInstallment = false,
    int installmentCount = 2,
    DateTime? firstInstallmentDate,
    String? notes,
    PaymentMethod? paymentMethod,
    String? paymentSourceId,
    String? financialWalletId,
    DateTime? transactionDate,
    DateTime? createdAt,
    String? createdByUserId,
    String? plannedPayerMemberId,
    bool paymentPending = false,
    PurchaseModel? cardReceipt,
  }) async {
    if (cardReceipt != null &&
        (paymentPending || paymentMethod?.isCreditCard != true || isInstallment || isRecurring)) {
      throw StateError('O comprovante precisa corresponder a uma única compra no cartão.');
    }
    final normalizedTransactionId = transactionId.trim();
    final normalizedDescription = description.trim();
    final normalizedWalletId = walletId.trim();
    final normalizedCategory = DuoTaxonomy.canonicalCategory(category);
    final normalizedSubcategory = subcategory.trim();
    final normalizedPaidByMemberId = paidByMemberId.trim();
    final normalizedPlannedPayerId =
        (plannedPayerMemberId ?? normalizedPaidByMemberId).trim();
    final normalizedConsumerId = consumerId?.trim();
    final normalizedNotes = notes?.trim();
    final normalizedPaymentSourceId = paymentSourceId?.trim();
    final normalizedFinancialWalletId = financialWalletId?.trim();
    final creationTimestamp = createdAt ?? DateTime.now();

    _validateInput(
      transactionId: normalizedTransactionId,
      description: normalizedDescription,
      value: value,
      type: type,
      walletId: normalizedWalletId,
      category: normalizedCategory,
      subcategory: normalizedSubcategory,
      paidByMemberId: normalizedPlannedPayerId,
    );

    if (!paymentPending) {
      _validatePaymentConfiguration(
        paymentMethod: paymentMethod,
        paymentSourceId: normalizedPaymentSourceId,
      );
    }

    final transactionWallet = await _resolveTransactionWallet(
      walletId: normalizedWalletId,
      wallet: wallet,
    );

    var usesBalanceCard = false;
    var creditCardHasCycle = false;
    var sharedCardPurchase = false;
    var cardOwnerMemberId = normalizedPaidByMemberId;
    if (paymentMethod?.isCreditCard ?? false) {
      final card = await _creditCardRepository.getAuthorizedCardById(
        cardId: normalizedPaymentSourceId!,
        transactionWallet: transactionWallet,
      );
      if (card == null || !card.isActive) {
        throw Exception('Cartão indisponível.');
      }
      sharedCardPurchase =
          transactionWallet.isShared &&
          card.sharedWithHousehold &&
          transactionWallet.memberIds.contains(card.ownerMemberId);
      cardOwnerMemberId = card.ownerMemberId;
      usesBalanceCard = card.isBalance;
      if (usesBalanceCard && isInstallment) {
        throw Exception('Cartão de saldo não permite compras parceladas.');
      }
      creditCardHasCycle =
          card.isCredit && card.closingDay != null && card.dueDay != null;
      if (isInstallment && !creditCardHasCycle) {
        throw StateError(
          'Cartão de crédito sem ciclo de fatura para parcelamento.',
        );
      }
    }

    if (isRecurring && isInstallment) {
      throw Exception(
        'Uma transação não pode ser recorrente e parcelada ao mesmo tempo.',
      );
    }

    // Compras em cartão não movimentam uma carteira externa no momento do
    // lançamento. Crédito cria uma fatura e cartão de saldo movimenta o saldo
    // do próprio instrumento; portanto, ambos podem existir sem walletId.
    final financialWallet =
        paymentPending || (paymentMethod?.isCreditCard ?? false)
        ? null
        : await _resolveFinancialWallet(
            paidByMemberId: normalizedPaidByMemberId,
            financialWalletId: normalizedFinancialWalletId,
          );

    // A compra em cartão compartilhado nunca cria responsabilidade automática.
    // Sem valores explicitamente definidos pelo titular, o backend materializa
    // pendingOwnerDefinition; o cartão continua com seu titular como pagador.
    final resolvedSplitType = sharedCardPurchase
        ? (customMemberShares == null ? 'none' : 'custom')
        : (splitType ??
              FinancialSplitRules.automaticSplitTypeForPurchase(purchaseFor));

    final financialSplit = _financialSplitService.calculateSplit(
      value: value,
      payerMemberId: sharedCardPurchase
          ? cardOwnerMemberId
          : normalizedPaidByMemberId,
      partnerMemberId: partnerMemberId,
      purchaseFor: purchaseFor,
      splitType: resolvedSplitType,
      customMemberShares: customMemberShares,
    );

    final hasFinancialSplit =
        financialSplit.splitType != 'none' &&
        financialSplit.memberShares.isNotEmpty;

    final confirmationDecision = _confirmationService.resolve(
      wallet: transactionWallet,
      transactionType: type,
      hasFinancialSplit: hasFinancialSplit,
      isSettlement: false,
    );

    final baseTransaction = TransactionModel(
      id: normalizedTransactionId,
      description: normalizedDescription,
      value: value,
      type: type,
      date: transactionDate ?? creationTimestamp,
      createdAt: creationTimestamp,
      walletId: transactionWallet.id,
      consumerId: normalizedConsumerId == null || normalizedConsumerId.isEmpty
          ? null
          : normalizedConsumerId,
      category: normalizedCategory,
      subcategory: normalizedSubcategory,
      paidByMemberId: paymentPending
          ? null
          : (sharedCardPurchase ? cardOwnerMemberId : normalizedPaidByMemberId),
      plannedPayerMemberId: paymentPending ? normalizedPlannedPayerId : null,
      createdByUserId: createdByUserId?.trim(),
      purchaseFor: financialSplit.purchaseFor,
      splitType: financialSplit.splitType,
      memberShares: financialSplit.memberShares,
      confirmationStatus: confirmationDecision.status,
      confirmationRequestedAt: confirmationDecision.requestedAt,
      isRecurring: isRecurring,
      recurringFrequency: recurringFrequency,
      recurringStartDate: recurringStartDate,
      recurringEndDate: recurringEndDate,
      recurringNeverEnds: recurringNeverEnds,
      paymentMethod: paymentMethod?.value,
      paymentSourceId: _resolvePersistedPaymentSourceId(
        paymentSourceId: normalizedPaymentSourceId,
        financialWalletId: normalizedFinancialWalletId,
      ),
      notes: normalizedNotes == null || normalizedNotes.isEmpty
          ? null
          : normalizedNotes,
      items: items
          .map((item) => item.copyWith(transactionId: normalizedTransactionId))
          .toList(),
    );

    final recurringUseCase =
        _createRecurringTransactionUseCase ??
        CreateRecurringTransactionUseCase(
          recurringService: const RecurringTransactionService(),
        );

    final generatedTransactions = isInstallment
        ? _createInstallmentTransactionsUseCase.execute(
            transaction: baseTransaction,
            installmentCount: installmentCount,
            // Crédito usa a data real da compra. O repositório aplica o mesmo
            // ciclo do cartão a cada parcela ao criar as faturas.
            firstInstallmentDate: paymentMethod?.isCreditCard == true
                ? baseTransaction.date
                : firstInstallmentDate ?? DateTime.now(),
          )
        : <TransactionModel>[recurringUseCase.execute(baseTransaction)];
    final transactionsWithShares = isInstallment
        ? _applyInstallmentShares(
            transactions: generatedTransactions,
            totalShares: financialSplit.memberShares,
          )
        : generatedTransactions;
    var transactions = _applyFinancialStatuses(
      transactions: transactionsWithShares,
      paymentMethod: paymentMethod,
      forceSettled: usesBalanceCard,
    );
    if (paymentPending) {
      transactions = transactions
          .map(
            (item) => item.copyWith(
              paidByMemberId: null,
              plannedPayerMemberId: normalizedPlannedPayerId,
              clearPaymentMethod: true,
              clearPaymentSourceId: true,
              financialStatus: 'pending',
              clearFinancialSettledAt: true,
            ),
          )
          .toList(growable: false);
    }
    final transaction = transactions.first;
    late final String settlementSourceKind;
    late final String settlementSourceKey;
    final cardOperation = !paymentPending && (paymentMethod?.isCreditCard ?? false);
    final appliesImmediately = !cardOperation && !paymentPending &&
        transaction.isFinanciallySettled && financialWallet != null &&
        (paymentMethod == null || paymentMethod.affectsBalanceImmediately);
    settlementSourceKind = cardOperation
        ? (usesBalanceCard ? 'balance-card-purchase' : 'credit-card-purchase')
        : (appliesImmediately ? 'financial-creation' : 'unposted-creation');
    settlementSourceKey = cardOperation
        ? '$normalizedPaymentSourceId:${transactions.last.id}'
        : (transactions.map((item) => item.id).toList()..sort()).join(':');
    PendingSettlementCreation? pendingCreation;
    if (transactionWallet.isShared &&
        (confirmationDecision.shouldSynchronizeSettlement || cardOperation) &&
        transactions.any((item) => !item.isFinanciallyPending &&
            !item.isFinanciallyReversed && item.paidByMemberId != null &&
            item.memberShares.isNotEmpty)) {
      final uid = _transactionRepository.authenticatedUid;
      if (uid == null || uid.isEmpty) throw StateError('Sessão não autenticada.');
      final commands = cardOperation
          ? transactions.map((item) => <String, dynamic>{
              'name': usesBalanceCard
                  ? 'registerBalanceCardPurchase' : 'registerCreditCardPurchase',
              'payload': <String, dynamic>{'cardId': normalizedPaymentSourceId,
                'transactionWalletId': transactionWallet.id,
                'transaction': item.toMap(),
                if (cardReceipt != null) 'receipt': cardReceipt.toMap()},
            }).toList(growable: false)
          : <Map<String, dynamic>>[{'name': appliesImmediately
              ? 'createFinancialTransactions' : 'createUnpostedTransactions',
            'payload': <String, dynamic>{
              if (appliesImmediately) ...{
                'transactionWalletId': transactionWallet.id,
                'financialWalletId': financialWallet.id,
              } else 'sharedWalletId': transactionWallet.id,
              'transactions': transactions.map((item) => item.copyWith(
                createdByUserId: item.createdByUserId?.trim().isNotEmpty == true
                    ? item.createdByUserId!.trim() : uid,
              ).toMap()).toList(growable: false),
            }}];
      pendingCreation = PendingSettlementCreation(uid: uid,
        walletId: transactionWallet.id, sourceKind: settlementSourceKind,
        sourceKey: settlementSourceKey, commands: commands);
      await _pendingCreationStore.stage(pendingCreation);
    }

    try {
    if (cardOperation) {
      // Cada parcela é idempotente pelo próprio transactionId.
      // O limite total fica comprometido e cada parcela entra
      // na fatura correspondente à sua data.
      for (final installment in transactions) {
        if (usesBalanceCard) {
          await _creditCardRepository.registerBalancePurchase(
            cardId: normalizedPaymentSourceId!,
            transactionModel: installment,
            transactionWallet: transactionWallet,
            receipt: cardReceipt,
          );
        } else {
          await _creditCardRepository.registerPurchase(
            cardId: normalizedPaymentSourceId!,
            transactionModel: installment,
            transactionWallet: transactionWallet,
            receipt: cardReceipt,
          );
        }
      }
    } else {
      if (appliesImmediately) {
        await _transactionRepository.createTransactionsWithFinancialImpact(
          transactions,
          transactionWallet: transactionWallet,
          financialWallet: financialWallet,
        );
      } else {
        await _transactionRepository.addTransactions(
          transactions,
          wallet: transactionWallet,
        );
      }
    }
    } catch (_) {
      if (pendingCreation != null) {
        throw StateError('O resultado da transação ainda não foi confirmado. Atualize os acertos antes de tentar outra ação.');
      }
      rethrow;
    }

    var settlementReconciliationStatus = 'notRequired';
    if (transactionWallet.isShared &&
        confirmationDecision.shouldSynchronizeSettlement) {
      try {
        settlementReconciliationStatus = await _settlementSynchronizer.synchronize(
          walletId: transactionWallet.id,
          sourceKind: settlementSourceKind,
          sourceKey: settlementSourceKey,
          wallet: transactionWallet,
        );
      } catch (_) {
        // A source already committed must never be reported as rolled back.
        settlementReconciliationStatus = 'unknown';
      }
    }
    if (pendingCreation != null &&
        (settlementReconciliationStatus == 'applied' ||
            settlementReconciliationStatus == 'notRequired')) {
      try {
        await _pendingCreationStore.clear(pendingCreation);
      } catch (_) {
        // The backend already committed. A later recovery replays this exact command.
        settlementReconciliationStatus = 'unknown';
      }
    }

    return CreateTransactionResult(
      transaction: transaction,
      transactionWallet: transactionWallet,
      financialWallet: financialWallet,
      financialSplit: financialSplit,
      transactions: List<TransactionModel>.unmodifiable(transactions),
      settlementReconciliationStatus: settlementReconciliationStatus,
    );
  }

  List<TransactionModel> _applyFinancialStatuses({
    required List<TransactionModel> transactions,
    required PaymentMethod? paymentMethod,
    bool forceSettled = false,
  }) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);

    return List<TransactionModel>.unmodifiable(
      transactions.map((transaction) {
        if (forceSettled) {
          return transaction.copyWith(
            financialStatus: 'settled',
            financialSettledAt: now,
          );
        }
        if (paymentMethod?.isCreditCard ?? false) {
          return transaction.copyWith(
            financialStatus: 'invoice',
            clearFinancialSettledAt: true,
          );
        }

        final effectiveDate = transaction.isRecurring
            ? transaction.recurringStartDate ?? transaction.date
            : transaction.date;
        final transactionDay = DateTime(
          effectiveDate.year,
          effectiveDate.month,
          effectiveDate.day,
        );
        final isDeferred =
            paymentMethod != null && !paymentMethod.affectsBalanceImmediately;
        final isFuture = transactionDay.isAfter(today);
        final isLaterInstallment =
            transaction.isInstallment &&
            (transaction.installmentNumber ?? 1) > 1;

        if (isDeferred || isFuture || isLaterInstallment) {
          return transaction.copyWith(
            financialStatus: 'pending',
            clearFinancialSettledAt: true,
          );
        }

        return transaction.copyWith(
          financialStatus: 'settled',
          financialSettledAt: now,
        );
      }),
    );
  }

  List<TransactionModel> _applyInstallmentShares({
    required List<TransactionModel> transactions,
    required Map<String, double> totalShares,
  }) {
    if (transactions.isEmpty || totalShares.isEmpty) {
      return transactions;
    }

    final memberIds = totalShares.keys.toList(growable: false);
    final remainingByMember = <String, int>{
      for (final memberId in memberIds)
        memberId: ((totalShares[memberId] ?? 0) * 100).round(),
    };
    final totalInCents = transactions.fold<int>(
      0,
      (sum, transaction) => sum + (transaction.value * 100).round(),
    );
    var processedInCents = 0;
    final result = <TransactionModel>[];

    for (var index = 0; index < transactions.length; index++) {
      final transaction = transactions[index];
      final installmentInCents = (transaction.value * 100).round();
      final isLast = index == transactions.length - 1;
      final shares = <String, double>{};
      var allocatedInCents = 0;

      for (var memberIndex = 0; memberIndex < memberIds.length; memberIndex++) {
        final memberId = memberIds[memberIndex];
        final isLastMember = memberIndex == memberIds.length - 1;
        final remaining = remainingByMember[memberId] ?? 0;
        final memberCents = isLast
            ? remaining
            : isLastMember
            ? installmentInCents - allocatedInCents
            : ((totalShares[memberId] ?? 0) *
                      100 *
                      installmentInCents /
                      totalInCents)
                  .round()
                  .clamp(0, remaining)
                  .toInt();

        shares[memberId] = memberCents / 100;
        remainingByMember[memberId] = remaining - memberCents;
        allocatedInCents += memberCents;
      }

      processedInCents += installmentInCents;
      result.add(transaction.copyWith(memberShares: shares));
    }

    if (processedInCents != totalInCents) {
      throw StateError('Falha ao distribuir as parcelas.');
    }

    return List<TransactionModel>.unmodifiable(result);
  }

  Future<WalletModel> _resolveTransactionWallet({
    required String walletId,
    required WalletModel? wallet,
  }) async {
    final resolvedWallet =
        wallet ?? await _walletRepository.getWalletById(walletId);

    if (resolvedWallet == null) {
      throw Exception('Não foi possível localizar a carteira da transação.');
    }

    if (resolvedWallet.id.trim() != walletId) {
      throw Exception(
        'A carteira informada não corresponde ao walletId da transação.',
      );
    }

    return resolvedWallet;
  }

  Future<WalletModel> _resolveFinancialWallet({
    required String paidByMemberId,
    required String? financialWalletId,
  }) async {
    final hasSelectedWallet =
        financialWalletId != null && financialWalletId.isNotEmpty;

    final financialWallet = hasSelectedWallet
        ? await _walletRepository.getWalletById(financialWalletId)
        : await _walletRepository.getFinancialWalletForMember(paidByMemberId);

    if (financialWallet == null) {
      throw Exception(
        'Não foi possível localizar a carteira financeira do pagador.',
      );
    }

    if (!financialWallet.isIndividual && !financialWallet.isShared) {
      throw Exception(
        'A origem financeira da transação precisa ser uma carteira válida.',
      );
    }

    if (hasSelectedWallet &&
        financialWallet.isIndividual &&
        financialWallet.ownerId.trim() != paidByMemberId.trim()) {
      throw Exception(
        'A carteira financeira selecionada não pertence ao pagador.',
      );
    }

    if (hasSelectedWallet &&
        financialWallet.isShared &&
        !financialWallet.hasMember(paidByMemberId)) {
      throw Exception(
        'O pagador não pertence à carteira compartilhada selecionada.',
      );
    }

    return financialWallet;
  }

  String? _resolvePersistedPaymentSourceId({
    required String? paymentSourceId,
    required String? financialWalletId,
  }) {
    if (paymentSourceId != null && paymentSourceId.isNotEmpty) {
      return paymentSourceId;
    }

    if (financialWalletId != null && financialWalletId.isNotEmpty) {
      return financialWalletId;
    }

    return null;
  }

  void _validatePaymentConfiguration({
    required PaymentMethod? paymentMethod,
    required String? paymentSourceId,
  }) {
    if (paymentMethod == null) {
      return;
    }

    if (paymentMethod.requiresPaymentSource &&
        (paymentSourceId == null || paymentSourceId.isEmpty)) {
      throw Exception(
        'Selecione a origem financeira para ${paymentMethod.label}.',
      );
    }
  }

  void _validateInput({
    required String transactionId,
    required String description,
    required double value,
    required String type,
    required String walletId,
    required String category,
    required String subcategory,
    required String paidByMemberId,
  }) {
    if (transactionId.isEmpty) {
      throw Exception('A transação precisa ter um ID.');
    }

    if (description.isEmpty) {
      throw Exception('Informe a descrição da transação.');
    }

    if (value <= 0) {
      throw Exception('O valor da transação deve ser maior que zero.');
    }

    if (type != 'income' && type != 'expense') {
      throw Exception('Tipo de transação inválido: $type.');
    }

    if (walletId.isEmpty) {
      throw Exception('Carteira da transação não informada.');
    }

    if (category.isEmpty) {
      throw Exception('Categoria financeira não informada.');
    }

    if (subcategory.isEmpty) {
      throw Exception('Subcategoria financeira não informada.');
    }

    if (paidByMemberId.isEmpty) {
      throw Exception('Pagador da transação não informado.');
    }
  }
}
