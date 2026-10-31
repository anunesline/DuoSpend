import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_functions/cloud_functions.dart';

import '../../../home/data/models/credit_card_invoice_model.dart';
import '../../../home/data/models/credit_card_model.dart';
import '../../../home/data/models/wallet_model.dart';
import '../../../home/data/repositories/wallet_repository.dart';
import '../../../../shared/knowledge/taxonomy/duo_taxonomy.dart';
import '../../data/models/transaction_model.dart';
import '../financial_split/financial_split_rules.dart';
import '../models/recurring_transaction_frequency.dart';
import 'recurring_transaction_service.dart';
import '../purchase/services/balance_settlement_synchronizer.dart';

enum RecurringEditScope { onlyThis, thisAndFollowing }

class TransactionMaintenanceService {
  final FirebaseFirestore _firestore;
  final FirebaseAuth _auth;
  final WalletRepository _walletRepository;
  final BalanceSettlementSynchronizer _settlementSynchronizer;

  TransactionMaintenanceService({
    FirebaseFirestore? firestore,
    FirebaseAuth? auth,
    WalletRepository? walletRepository,
    BalanceSettlementSynchronizer? settlementSynchronizer,
  }) : _firestore = firestore ?? FirebaseFirestore.instance,
       _auth = auth ?? FirebaseAuth.instance,
       _walletRepository = walletRepository ?? WalletRepository(),
       _settlementSynchronizer =
           settlementSynchronizer ?? BalanceSettlementSynchronizer();

  Future<TransactionModel> updateTransaction({
    required TransactionModel original,
    required String description,
    required double value,
    required DateTime date,
    DateTime? dueDate,
    required String category,
    required String subcategory,
    String? notes,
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

    if (original.paymentMethod == 'creditCard' &&
        (valueChanged || dateChanged)) {
      throw StateError(
        'Em compras no crédito, valor e data pertencem à fatura. '
        'Você pode editar descrição, categoria e observações.',
      );
    }

    if (original.hasFinancialSplit && valueChanged) {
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

    final transactionReference = _transactionReference(
      userId: userId,
      wallet: wallet,
      transactionId: original.id,
    );

    if (!valueChanged || !original.isFinanciallySettled) {
      await transactionReference.update(updated.toMap());
      return updated;
    }

    final result = await FirebaseFunctions.instance
        .httpsCallable('correctSettledTransaction')
        .call({
          'action': 'valueCorrection',
          'transactionId': original.id,
          'transactionWalletId': original.walletId,
          'newValue': value,
          'description': normalizedDescription,
          'date': date.toIso8601String(),
          'dueDate': dueDate?.toIso8601String(),
          'category': normalizedCategory,
          'subcategory': normalizedSubcategory,
          'notes': notes?.trim(),
        });
    return TransactionModel.fromMap(
      Map<String, dynamic>.from(
        Map<String, dynamic>.from(result.data as Map)['transaction'] as Map,
      ),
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

    final updated = original.copyWith(walletId: destinationWallet.id);
    final sourceReference = _transactionReference(
      userId: userId,
      wallet: sourceWallet,
      transactionId: original.id,
    );
    final destinationReference = _transactionReference(
      userId: userId,
      wallet: destinationWallet,
      transactionId: original.id,
    );
    final migrationReference = _firestore
        .collection('financialOperations')
        .doc(
          '${original.id}:wallet-migration:${sourceWallet.id}:${destinationWallet.id}',
        );
    await _firestore.runTransaction((firestoreTransaction) async {
      final migration = await firestoreTransaction.get(migrationReference);
      if (migration.exists) return;
      final persistedDocument = await firestoreTransaction.get(sourceReference);
      if (!persistedDocument.exists || persistedDocument.data() == null) {
        throw StateError('Transação não encontrada.');
      }
      final persisted = TransactionModel.fromMap(persistedDocument.data()!);
      if (persisted.isFinanciallySettled != original.isFinanciallySettled ||
          !_sameAmount(persisted.value, original.value)) {
        throw StateError(
          'A transação mudou. Atualize a tela e tente novamente.',
        );
      }
      firestoreTransaction.delete(sourceReference);
      firestoreTransaction.set(destinationReference, updated.toMap());
      firestoreTransaction.set(migrationReference, {
        'operationType': 'transactionWalletMigration',
        'transactionId': original.id,
        'sourceWalletId': sourceWallet.id,
        'destinationWalletId': destinationWallet.id,
        'actorUserId': userId,
        'state': 'applied',
        'createdAt': DateTime.now().toIso8601String(),
      });
    });
    return updated;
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

    final updated = original.copyWith(
      paidByMemberId: payer,
      paymentSourceId: sourceWallet.id,
    );
    final transactionReference = _transactionReference(
      userId: userId,
      wallet: transactionWallet,
      transactionId: original.id,
    );
    final newSourceReference = _financialWalletReference(
      userId: userId,
      walletId: sourceWallet.id,
    );
    final oldSource = await _resolveFinancialWallet(original);
    final oldSourceReference = _financialWalletReference(
      userId: userId,
      walletId: oldSource.id,
    );
    final assignmentReference = _firestore
        .collection('financialOperations')
        .doc('${original.id}:financial-assignment:${oldSource.id}:$sourceId');

    if (original.isFinanciallySettled) {
      final result = await FirebaseFunctions.instance
          .httpsCallable('correctSettledTransaction')
          .call({
            'action': 'assignmentCorrection',
            'transactionId': original.id,
            'transactionWalletId': original.walletId,
            'newSourceWalletId': sourceWallet.id,
            'newPayerMemberId': payer,
          });
      return TransactionModel.fromMap(
        Map<String, dynamic>.from(
          Map<String, dynamic>.from(result.data as Map)['transaction'] as Map,
        ),
      );
    }

    await _firestore.runTransaction((firestoreTransaction) async {
      final persistedDocument = await firestoreTransaction.get(
        transactionReference,
      );
      if (!persistedDocument.exists || persistedDocument.data() == null) {
        throw StateError('Transação não encontrada.');
      }
      final persisted = TransactionModel.fromMap(persistedDocument.data()!);
      if (persisted.isFinanciallySettled != original.isFinanciallySettled ||
          !_sameAmount(persisted.value, original.value)) {
        throw StateError(
          'A transação mudou. Atualize a tela e tente novamente.',
        );
      }

      firestoreTransaction.update(transactionReference, updated.toMap());
      if (persisted.isFinanciallySettled && oldSource.id != sourceWallet.id) {
        final effect = _balanceEffect(persisted);
        firestoreTransaction.update(oldSourceReference, {
          'balance': FieldValue.increment(-effect),
          'updatedAt': DateTime.now().toIso8601String(),
        });
        firestoreTransaction.update(newSourceReference, {
          'balance': FieldValue.increment(effect),
          'updatedAt': DateTime.now().toIso8601String(),
        });
      }
      if (oldSource.id != sourceWallet.id ||
          persisted.paidByMemberId?.trim() != payer) {
        firestoreTransaction.set(assignmentReference, {
          'operationType': 'financialAssignmentMigration',
          'transactionId': original.id,
          'sourceWalletId': oldSource.id,
          'destinationWalletId': sourceWallet.id,
          'previousPayerMemberId': persisted.paidByMemberId,
          'payerMemberId': payer,
          'amount': persisted.value,
          'direction': persisted.type == 'income' ? 'credit' : 'debit',
          'state': 'applied',
          'actorUserId': userId,
          'createdAt': DateTime.now().toIso8601String(),
        });
      }
    });

    return updated;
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

    final transactionReference = _transactionReference(
      userId: userId,
      wallet: wallet,
      transactionId: original.id,
    );
    final updated = original.copyWith(plannedPayerMemberId: plannedPayer);

    await _firestore.runTransaction((firestoreTransaction) async {
      final persistedDocument = await firestoreTransaction.get(
        transactionReference,
      );
      if (!persistedDocument.exists || persistedDocument.data() == null) {
        throw StateError('Transação não encontrada.');
      }
      final persisted = TransactionModel.fromMap(persistedDocument.data()!);
      if (persisted.isFinanciallySettled) {
        throw StateError(
          'A transação já foi efetivada. Atualize a tela e tente novamente.',
        );
      }
      firestoreTransaction.update(transactionReference, {
        'plannedPayerMemberId': plannedPayer,
        'paidByMemberId': null,
      });
    });

    return updated;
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
    if (normalized == original.purchaseFor) return original;

    final reference = _transactionReference(
      userId: userId,
      wallet: wallet,
      transactionId: original.id,
    );
    await _firestore.runTransaction((transaction) async {
      final document = await transaction.get(reference);
      if (!document.exists || document.data() == null) {
        throw StateError('Transação não encontrada.');
      }
      transaction.update(reference, {'purchaseFor': normalized});
    });
    return original.copyWith(purchaseFor: normalized);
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

    final recurringId = original.recurringId?.trim();
    final frequencyValue = original.recurringFrequency;
    if (recurringId == null ||
        recurringId.isEmpty ||
        frequencyValue == null ||
        frequencyValue.trim().isEmpty) {
      throw StateError('A recorrência está incompleta.');
    }
    final recurrence = const RecurringTransactionService();
    if (!recurrence.isOccurrenceDate(
      transaction: original,
      occurrenceDate: occurrenceDate,
    )) {
      throw StateError('A ocorrência selecionada não pertence à recorrência.');
    }

    final frequency = RecurringTransactionFrequency.fromValue(frequencyValue);
    final startDate = original.recurringStartDate ?? original.date;
    final occurrences = recurrence.generateOccurrences(
      transaction: original,
      rangeStart: startDate,
      rangeEnd: occurrenceDate,
      limit: 10000,
    );
    final index = occurrences.indexWhere(
      (item) => _sameDay(item, occurrenceDate),
    );
    if (index == -1) {
      throw StateError('Não foi possível localizar a ocorrência selecionada.');
    }
    final previous = index == 0 ? null : occurrences[index - 1];
    final next = recurrence.calculateNextOccurrence(
      currentDate: occurrences[index],
      frequency: frequency,
    );
    final editedOccurrence = original.copyWith(
      id: _recurringOccurrenceId(original.id, occurrences[index]),
      description: normalizedDescription,
      value: value,
      date: date,
      category: normalizedCategory.isEmpty
          ? original.category
          : normalizedCategory,
      subcategory: normalizedSubcategory.isEmpty
          ? original.subcategory
          : normalizedSubcategory,
      notes: notes?.trim(),
      isRecurring: false,
      financialStatus: 'pending',
      clearFinancialSettledAt: true,
    );
    final futureSource = scope == RecurringEditScope.thisAndFollowing
        ? editedOccurrence
        : original;
    final transactionReference = _transactionReference(
      userId: userId,
      wallet: wallet,
      transactionId: original.id,
    );
    final occurrenceReference = _transactionReference(
      userId: userId,
      wallet: wallet,
      transactionId: editedOccurrence.id,
    );
    await _firestore.runTransaction((firestoreTransaction) async {
      // Recurrence occurrence IDs are deterministic. Read each candidate date
      // before writing so an already materialized occurrence is not projected
      // a second time by the new future template.
      var futureOccurrenceDate = next;
      var skippedMaterializedOccurrences = 0;
      while (true) {
        final futureOccurrenceId = _recurringOccurrenceId(
          original.id,
          futureOccurrenceDate,
        );
        final futureOccurrenceReference = _transactionReference(
          userId: userId,
          wallet: wallet,
          transactionId: futureOccurrenceId,
        );
        final futureOccurrenceSnapshot = await firestoreTransaction.get(
          futureOccurrenceReference,
        );
        if (!futureOccurrenceSnapshot.exists ||
            futureOccurrenceSnapshot.data() == null) {
          break;
        }
        final persistedFutureOccurrence = TransactionModel.fromMap(
          futureOccurrenceSnapshot.data()!,
        );
        if (persistedFutureOccurrence.isRecurring) {
          break;
        }
        skippedMaterializedOccurrences++;
        if (skippedMaterializedOccurrences >= 100) {
          throw StateError(
            'Há muitas ocorrências já registradas nesta série. '
            'Revise a recorrência antes de continuar.',
          );
        }
        futureOccurrenceDate = recurrence.calculateNextOccurrence(
          currentDate: futureOccurrenceDate,
          frequency: frequency,
        );
      }
      final shouldKeepFutureSeries =
          original.recurringNeverEnds ||
          (original.recurringEndDate != null &&
              !futureOccurrenceDate.isAfter(original.recurringEndDate!));

      final existingOccurrence = await firestoreTransaction.get(
        occurrenceReference,
      );
      if (existingOccurrence.exists && existingOccurrence.data() != null) {
        final persisted = TransactionModel.fromMap(existingOccurrence.data()!);
        if (persisted.isFinanciallySettled) {
          throw StateError(
            'Uma ocorrência já efetivada não pode ser reescrita.',
          );
        }
      }
      if (previous == null) {
        firestoreTransaction.delete(transactionReference);
      } else {
        firestoreTransaction.update(
          transactionReference,
          original
              .copyWith(recurringEndDate: previous, recurringNeverEnds: false)
              .toMap(),
        );
      }
      firestoreTransaction.set(occurrenceReference, editedOccurrence.toMap());
      if (shouldKeepFutureSeries) {
        final futureTemplate = futureSource.copyWith(
          id: _firestore.collection('transactions').doc().id,
          date: futureOccurrenceDate,
          isRecurring: true,
          recurringId: recurringId,
          recurringStartDate: futureOccurrenceDate,
          recurringEndDate: original.recurringEndDate,
          clearRecurringEndDate: original.recurringNeverEnds,
          recurringNeverEnds: original.recurringNeverEnds,
          financialStatus: 'pending',
          clearFinancialSettledAt: true,
        );
        firestoreTransaction.set(
          _transactionReference(
            userId: userId,
            wallet: wallet,
            transactionId: futureTemplate.id,
          ),
          futureTemplate.toMap(),
        );
      }
    });
    return editedOccurrence;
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
        userId: userId,
      );
    }

    if (wallet.isShared) {
      await _settlementSynchronizer.synchronize(
        walletId: wallet.id,
        wallet: wallet,
      );
    }
  }

  Future<void> _deleteRegularTransaction({
    required TransactionModel transaction,
    required WalletModel wallet,
    required String userId,
  }) async {
    final transactionReference = _transactionReference(
      userId: userId,
      wallet: wallet,
      transactionId: transaction.id,
    );

    if (!transaction.isFinanciallySettled) {
      await transactionReference.delete();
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

    /*
    final cardId = transaction.paymentSourceId?.trim();
    if (cardId == null || cardId.isEmpty) {
      throw StateError('A compra não possui um cartão de origem válido.');
    }

    final cardReference = _firestore.collection('creditCards').doc(cardId);
    final chargeReference = cardReference
        .collection('charges')
        .doc(transaction.id);
    final transactionReference = _transactionReference(
      userId: userId,
      wallet: wallet,
      transactionId: transaction.id,
    );

    await _firestore.runTransaction((firestoreTransaction) async {
      final cardDocument = await firestoreTransaction.get(cardReference);
      final chargeDocument = await firestoreTransaction.get(chargeReference);
      final transactionDocument = await firestoreTransaction.get(
        transactionReference,
      );

      if (!transactionDocument.exists || transactionDocument.data() == null) {
        return;
      }
      if (!cardDocument.exists || cardDocument.data() == null) {
        throw StateError('Cartão não encontrado.');
      }
      if (!chargeDocument.exists || chargeDocument.data() == null) {
        throw StateError('Cobrança do cartão não encontrada.');
      }

      final card = CreditCardModel.fromMap({
        ...cardDocument.data()!,
        'id': cardDocument.id,
      });
      if (card.isBalance) {
        final amount = transaction.value;
        firestoreTransaction.update(cardReference, {
          'balanceAmount': FieldValue.increment(amount),
        });
        firestoreTransaction.delete(chargeReference);
        firestoreTransaction.delete(transactionReference);
        return;
      }

      final invoiceId = chargeDocument.data()!['invoiceId']?.toString().trim();
      if (invoiceId == null || invoiceId.isEmpty) {
        throw StateError('Fatura da compra não encontrada.');
      }
      final invoiceReference = cardReference
          .collection('invoices')
          .doc(invoiceId);
      final invoiceDocument = await firestoreTransaction.get(invoiceReference);
      if (!invoiceDocument.exists || invoiceDocument.data() == null) {
        throw StateError('Fatura da compra não encontrada.');
      }

      final invoice = CreditCardInvoiceModel.fromMap(invoiceDocument.data()!);
      if (invoice.isPaid) {
        throw StateError(
          'Esta fatura já foi paga. Excluir a compra exigiria um estorno; '
          'registre o estorno em vez de apagar o histórico.',
        );
      }

      final amount = transaction.value;
      final newTotal = (invoice.total - amount)
          .clamp(0, double.infinity)
          .toDouble();
      firestoreTransaction.update(cardReference, {
        'usedLimit': FieldValue.increment(-amount),
      });
      if (newTotal <= 0.004) {
        firestoreTransaction.delete(invoiceReference);
      } else {
        firestoreTransaction.update(invoiceReference, {
          'total': newTotal,
          'updatedAt': DateTime.now().toIso8601String(),
        });
      }
      firestoreTransaction.delete(chargeReference);
      firestoreTransaction.delete(transactionReference);
    });
    */
  }

  Future<WalletModel> _requireTransactionWallet(String walletId) async {
    final wallet = await _walletRepository.getWalletById(walletId);
    if (wallet == null) {
      throw StateError('Carteira da transação não encontrada.');
    }
    return wallet;
  }

  Future<WalletModel> _resolveFinancialWallet(
    TransactionModel transaction,
  ) async {
    final sourceId = transaction.paymentSourceId?.trim();
    if (sourceId != null && sourceId.isNotEmpty) {
      final wallet = await _walletRepository.getWalletById(sourceId);
      if (wallet != null && wallet.hasMember(_requireUserId())) return wallet;
    }

    final payerId = transaction.paidByMemberId?.trim();
    if (payerId != null && payerId.isNotEmpty) {
      final wallet = await _walletRepository.getFinancialWalletForMember(
        payerId,
      );
      if (wallet != null) return wallet;
    }

    throw StateError('Carteira financeira da transação não encontrada.');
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

  double _balanceEffect(TransactionModel transaction) {
    return transaction.type == 'income'
        ? transaction.value
        : -transaction.value;
  }

  bool _sameAmount(double first, double second) {
    return (first * 100).round() == (second * 100).round();
  }

  bool _sameMoment(DateTime first, DateTime second) {
    return first.millisecondsSinceEpoch == second.millisecondsSinceEpoch;
  }

  bool _sameDay(DateTime first, DateTime second) =>
      first.year == second.year &&
      first.month == second.month &&
      first.day == second.day;

  String _recurringOccurrenceId(String templateId, DateTime date) =>
      '$templateId-${date.toIso8601String()}';

  String _requireUserId() {
    final userId = _auth.currentUser?.uid.trim();
    if (userId == null || userId.isEmpty) {
      throw StateError('É necessário estar autenticado.');
    }
    return userId;
  }

  DocumentReference<Map<String, dynamic>> _transactionReference({
    required String userId,
    required WalletModel wallet,
    required String transactionId,
  }) {
    if (wallet.isShared) {
      return _firestore
          .collection('wallets')
          .doc(wallet.id)
          .collection('transactions')
          .doc(transactionId);
    }
    return _firestore
        .collection('users')
        .doc(userId)
        .collection('transactions')
        .doc(transactionId);
  }

  DocumentReference<Map<String, dynamic>> _financialWalletReference({
    required String userId,
    required String walletId,
  }) {
    if (walletId == 'principal') {
      return _firestore
          .collection('users')
          .doc(userId)
          .collection('wallets')
          .doc('principal');
    }
    return _firestore.collection('wallets').doc(walletId);
  }
}
