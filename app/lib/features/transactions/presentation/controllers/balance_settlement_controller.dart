import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../home/data/models/wallet_model.dart';
import '../../data/models/balance_settlement_model.dart';
import '../../data/repositories/balance_settlement_repository.dart';
import '../../domain/purchase/usecases/settle_balance_use_case.dart';
import '../../domain/services/pending_settlement_creation_store.dart';

class BalanceSettlementController extends ChangeNotifier {
  final BalanceSettlementRepository _repository;
  final SettleBalanceUseCase _settleBalanceUseCase;
  final PendingSettlementCreationStore _pendingCreationStore;

  BalanceSettlementController({
    BalanceSettlementRepository? repository,
    SettleBalanceUseCase? settleBalanceUseCase,
    PendingSettlementCreationStore pendingCreationStore =
        const PendingSettlementCreationStore(),
  }) : _repository =
           repository ?? BalanceSettlementRepository(),
       _settleBalanceUseCase =
           settleBalanceUseCase ?? SettleBalanceUseCase(),
       _pendingCreationStore = pendingCreationStore;

  List<BalanceSettlementModel> _settlements = [];

  final Set<String> _processingSettlementIds = {};

  bool _isLoading = false;
  String? _errorMessage;
  String? _walletId;
  final Map<(String, String), BalanceSettlementModel> _confirmedReceipts = {};
  final Set<(String, String)> _unknownReceipts = {};
  final Set<String> _receiptRefreshNeeded = {};
  final Set<String> _recoveredWallets = {};
  String? _reconciliationNotice;
  String? get reconciliationNotice => _reconciliationNotice;

  String _receiptPrefix(String uid, String walletId) =>
      'orbit.receipt.pending.${Uri.encodeComponent(uid)}/${Uri.encodeComponent(walletId)}/';

  Future<void> _recoverPendingReceipts(String walletId) async {
    final uid = _repository.authenticatedUid;
    if (uid == null) return;
    final store = await SharedPreferences.getInstance();
    final prefix = _receiptPrefix(uid, walletId);
    for (final localKey in store.getKeys().where((key) => key.startsWith(prefix))) {
      if (_repository.authenticatedUid != uid || _walletId != walletId) return;
      final id = Uri.decodeComponent(localKey.substring(prefix.length));
      final key = (walletId, id);
      if (isProcessing(id)) continue;
      _unknownReceipts.add(key);
      try {
        final status = await _repository.getReceiptStatus(walletId: walletId,
          settlementId: id, receiverWalletId: store.getString(localKey));
        if (_repository.authenticatedUid != uid || _walletId != walletId) return;
        if (status.status != 'settled' || status.destinationMatches != true) continue;
        if (!await store.remove(localKey)) continue;
        if (_repository.authenticatedUid != uid || _walletId != walletId) return;
        _unknownReceipts.remove(key);
        _recoveredWallets.add(walletId);
        for (final item in _settlements.where((row) => row.walletId == walletId && row.id == id).toList()) {
          _confirmedReceipts[key] = item.copyWith(status: 'settled');
          _replaceSettlement(_confirmedReceipts[key]!);
        }
      } catch (error) {
        debugPrint('Estado do recebimento ainda indisponível: $error');
      }
    }
  }

  bool isReceiptUnknown(BalanceSettlementModel settlement) =>
      _unknownReceipts.contains((settlement.walletId, settlement.id));

  String? receiptNoticeFor(String walletId) {
    if (_unknownReceipts.any((key) => key.$1 == walletId)) {
      return 'Ainda não foi possível verificar se o recebimento foi confirmado. Atualize os acertos antes de agir.';
    }
    if (_receiptRefreshNeeded.contains(walletId)) {
      return 'Recebimento confirmado. Não foi possível atualizar os acertos.';
    }
    if (_recoveredWallets.contains(walletId)) return 'Recebimento confirmado no servidor.';
    return null;
  }

  List<BalanceSettlementModel> get settlements {
    return List<BalanceSettlementModel>.unmodifiable(
      _settlements,
    );
  }

  List<BalanceSettlementModel> get pendingSettlements {
    return List<BalanceSettlementModel>.unmodifiable(
      _settlements.where(
        (settlement) => !settlement.isSettled,
      ),
    );
  }

  List<BalanceSettlementModel> get completedSettlements {
    return List<BalanceSettlementModel>.unmodifiable(
      _settlements.where(
        (settlement) => settlement.isSettled,
      ),
    );
  }

  bool get isLoading => _isLoading;

  String? get errorMessage => _errorMessage;

  String? get walletId => _walletId;

  bool get hasSettlements => _settlements.isNotEmpty;

  bool get hasPendingSettlements {
    return pendingSettlements.isNotEmpty;
  }

  bool get isProcessingAnySettlement {
    return _processingSettlementIds.isNotEmpty;
  }

  bool isProcessing(String settlementId) {
    final normalizedSettlementId = settlementId.trim();

    if (normalizedSettlementId.isEmpty) {
      return false;
    }

    return _processingSettlementIds.contains(
      normalizedSettlementId,
    );
  }

  Future<void> loadSettlements({
    required String walletId,
  }) async {
    final normalizedWalletId = walletId.trim();

    if (normalizedWalletId.isEmpty) {
      _setError(
        'Não foi possível identificar a carteira.',
      );
      return;
    }

    _walletId = normalizedWalletId;
    _setLoading(true);

    try {
      await _recoverPendingReceipts(normalizedWalletId);
      var creationUnknown = false;
      final uid = _repository.authenticatedUid;
      if (uid != null) {
        try {
          final pending = await _pendingCreationStore.load(uid, normalizedWalletId);
          if (pending != null) {
            final result = await _pendingCreationStore.recover(pending,
              currentUid: () => _repository.authenticatedUid);
            creationUnknown = result != 'applied' && result != 'notRequired';
          }
        } catch (error) {
          creationUnknown = true;
          debugPrint('Criação financeira ainda indeterminada: $error');
        }
      }
      try {
        final status = await _repository.recoverPendingReconciliation(normalizedWalletId);
        _reconciliationNotice = creationUnknown || status == 'pending' || status == 'failed'
            ? 'A transação foi registrada, mas os acertos ainda estão pendentes. Atualize para conferir.'
            : null;
      } catch (error) {
        _reconciliationNotice =
            'Ainda não foi possível verificar a atualização dos acertos. Atualize para conferir.';
        debugPrint('Reconciliação de acertos ainda indisponível: $error');
      }
      if (_walletId != normalizedWalletId) return;
      final persisted = await _repository.getSettlements(
        walletId: normalizedWalletId,
      );
      if (_walletId != normalizedWalletId) return;
      _applyPersistedSettlements(normalizedWalletId, persisted);

      _clearError();
    } catch (error) {
      if (_confirmedReceipts.keys.any((key) => key.$1 == normalizedWalletId)) {
        _receiptRefreshNeeded.add(normalizedWalletId);
      }
      _setError(
        'Não foi possível carregar os acertos. '
        'Tente novamente.',
      );

      debugPrint(
        'Erro ao carregar acertos: $error',
      );
    } finally {
      _setLoading(false);
    }
  }

  Future<bool> createPendingSettlement({
    required String walletId,
    required String fromMemberId,
    required String toMemberId,
    required double amount,
  }) async {
    final normalizedWalletId = walletId.trim();
    final normalizedFromMemberId = fromMemberId.trim();
    final normalizedToMemberId = toMemberId.trim();

    if (normalizedWalletId.isEmpty ||
        normalizedFromMemberId.isEmpty ||
        normalizedToMemberId.isEmpty) {
      _setError(
        'Não foi possível identificar os participantes do acerto.',
      );

      return false;
    }

    if (normalizedFromMemberId == normalizedToMemberId) {
      _setError(
        'O pagador e o recebedor precisam ser pessoas diferentes.',
      );

      return false;
    }

    if (amount <= 0) {
      _setError(
        'O valor do acerto precisa ser maior que zero.',
      );

      return false;
    }

    final existingSettlement = _findActiveSettlement(
      walletId: normalizedWalletId,
      fromMemberId: normalizedFromMemberId,
      toMemberId: normalizedToMemberId,
    );

    if (existingSettlement != null) {
      return true;
    }

    _setLoading(true);

    try {
      final now = DateTime.now();

      final settlement = BalanceSettlementModel(
        id: now.microsecondsSinceEpoch.toString(),
        walletId: normalizedWalletId,
        fromMemberId: normalizedFromMemberId,
        toMemberId: normalizedToMemberId,
        amount: amount,
        createdAt: now,
      );

      await _repository.saveSettlement(settlement);

      _settlements.insert(0, settlement);
      _clearError();
      notifyListeners();

      return true;
    } catch (error) {
      _setError(
        'Não foi possível registrar o acerto pendente.',
      );

      debugPrint(
        'Erro ao registrar acerto: $error',
      );

      return false;
    } finally {
      _setLoading(false);
    }
  }

  Future<bool> declarePayment({
    required BalanceSettlementModel settlement,
    required String payerWalletId,
    DateTime? declaredAt,
    String? notes,
  }) async {
    if (settlement.isSettled) {
      return true;
    }

    if (!_canProcessSettlement(settlement)) {
      return false;
    }

    _setSettlementProcessing(
      settlement.id,
      true,
    );

    try {
      final updatedSettlement =
          await _settleBalanceUseCase.declarePayment(
            settlement: settlement,
            payerWalletId: payerWalletId,
            declaredAt: declaredAt,
            notes: notes,
          );

      _replaceSettlement(updatedSettlement);
      _clearError();

      await _reloadCurrentWalletSettlements();

      return true;
    } catch (error) {
      _setError(
        'Não foi possível informar o pagamento. '
        'Tente novamente.',
      );

      debugPrint(
        'Erro ao declarar pagamento do acerto: $error',
      );

      return false;
    } finally {
      _setSettlementProcessing(
        settlement.id,
        false,
      );
    }
  }

  Future<bool> cancelPaymentDeclaration({
    required BalanceSettlementModel settlement,
  }) async {
    if (settlement.isSettled) {
      _setError(
        'Este acerto já foi concluído.',
      );
      return false;
    }

    if (!_canProcessSettlement(settlement)) {
      return false;
    }

    _setSettlementProcessing(
      settlement.id,
      true,
    );

    try {
      final updatedSettlement =
          await _settleBalanceUseCase
              .cancelPaymentDeclaration(
                settlement: settlement,
              );

      _replaceSettlement(updatedSettlement);
      _clearError();

      await _reloadCurrentWalletSettlements();

      return true;
    } catch (error) {
      _setError(
        'Não foi possível cancelar o aviso de pagamento. '
        'Tente novamente.',
      );

      debugPrint(
        'Erro ao cancelar declaração de pagamento: $error',
      );

      return false;
    } finally {
      _setSettlementProcessing(
        settlement.id,
        false,
      );
    }
  }

  Future<bool> confirmReceipt({
    required BalanceSettlementModel settlement,
    required WalletModel wallet,
    required String receiverWalletId,
    DateTime? confirmedAt,
    String? notes,
  }) async {
    final key = (wallet.id, settlement.id);
    if (settlement.isSettled || _confirmedReceipts.containsKey(key)) {
      return true;
    }
    if (isReceiptUnknown(settlement)) return false;

    if (!_canProcessSettlement(settlement)) {
      return false;
    }

    _setSettlementProcessing(
      settlement.id,
      true,
    );

    SharedPreferences? store;
    String? localKey;
    var submitted = false;
    try {
      final uid = _repository.authenticatedUid;
      if (uid == null) throw StateError('Usuário não autenticado.');
      store = await SharedPreferences.getInstance();
      localKey = '${_receiptPrefix(uid, wallet.id)}${Uri.encodeComponent(settlement.id)}';
      if (_repository.authenticatedUid != uid) throw StateError('Sessão alterada.');
      if (store.containsKey(localKey)) {
        _unknownReceipts.add(key);
        return false;
      }
      if (!await store.setString(localKey, receiverWalletId.trim())) {
        throw StateError('Não foi possível guardar a confirmação pendente.');
      }
      if (_repository.authenticatedUid != uid) throw StateError('Sessão alterada.');
      submitted = true;
      final updatedSettlement =
          await _settleBalanceUseCase.confirmReceipt(
            settlement: settlement,
            wallet: wallet,
            receiverWalletId: receiverWalletId,
            confirmedAt: confirmedAt,
            notes: notes,
          );

      if (!updatedSettlement.isSettled || updatedSettlement.id != settlement.id || updatedSettlement.walletId != wallet.id) {
        throw const FormatException('Resposta de confirmação inconclusiva.');
      }
      _confirmedReceipts[key] = updatedSettlement;
      try {
        await store.remove(localKey);
      } catch (_) {
        // A pending marker can safely be reconciled by read after restart.
      }
      if (_walletId == null || _walletId == wallet.id) _replaceSettlement(updatedSettlement);
      _clearError();
      notifyListeners();
      try {
        await _settleBalanceUseCase.synchronizeAfterReceipt(wallet.id);
        if (_walletId == wallet.id) await loadSettlements(walletId: wallet.id);
      } catch (error) {
        _receiptRefreshNeeded.add(wallet.id);
        debugPrint('Recebimento confirmado; sincronização indisponível: $error');
      }

      return true;
    } catch (error) {
      if (!submitted || _isDefinitiveReceiptRejection(error)) {
        if (submitted && localKey != null) {
          try {
            await store?.remove(localKey);
          } catch (_) {
            // Preserve the original rejection if local cleanup fails.
          }
        }
        _setError('Não foi possível confirmar o recebimento. Tente novamente.');
      } else {
        _unknownReceipts.add(key);
        _clearError();
      }

      debugPrint(
        'Erro ao confirmar recebimento do acerto: $error',
      );

      return false;
    } finally {
      _setSettlementProcessing(
        settlement.id,
        false,
      );
    }
  }

  bool _isDefinitiveReceiptRejection(Object error) =>
      error is ArgumentError || error is StateError ||
      (error is FirebaseFunctionsException && const {
        'invalid-argument', 'failed-precondition', 'permission-denied',
        'unauthenticated', 'not-found', 'already-exists',
      }.contains(error.code));

  void _applyPersistedSettlements(String walletId, List<BalanceSettlementModel> persisted) {
    final byId = {for (final row in persisted) row.id: row};
    var confirmedMissing = false;
    for (final entry in _confirmedReceipts.entries.where((entry) => entry.key.$1 == walletId)) {
      if (byId[entry.key.$2]?.isSettled != true) {
        confirmedMissing = true;
        byId[entry.key.$2] = entry.value;
      }
    }
    if (!confirmedMissing) _receiptRefreshNeeded.remove(walletId);
    _settlements = byId.values.toList();
  }

  Future<bool> hasSettlementTransaction({
    required BalanceSettlementModel settlement,
    required WalletModel wallet,
  }) async {
    try {
      final exists =
          await _settleBalanceUseCase
              .hasSettlementTransaction(
                settlement: settlement,
                wallet: wallet,
              );

      _clearError();

      return exists;
    } catch (error) {
      _setError(
        'Não foi possível verificar a transação do acerto.',
      );

      debugPrint(
        'Erro ao verificar transação de settlement: $error',
      );

      return false;
    }
  }

  Future<bool> deleteSettlement(
    BalanceSettlementModel settlement,
  ) async {
    if (!_canProcessSettlement(settlement)) {
      return false;
    }

    _setSettlementProcessing(
      settlement.id,
      true,
    );

    try {
      await _repository.deleteSettlement(
        walletId: settlement.walletId,
        settlementId: settlement.id,
      );

      _settlements.removeWhere(
        (item) => item.id == settlement.id,
      );

      _clearError();
      notifyListeners();

      return true;
    } catch (error) {
      _setError(
        'Não foi possível excluir o acerto.',
      );

      debugPrint(
        'Erro ao excluir acerto: $error',
      );

      return false;
    } finally {
      _setSettlementProcessing(
        settlement.id,
        false,
      );
    }
  }

  void clearError() {
    _clearError();
    notifyListeners();
  }

  Future<void> _reloadCurrentWalletSettlements() async {
    final currentWalletId =
        _walletId?.trim().isNotEmpty == true
        ? _walletId!.trim()
        : null;

    if (currentWalletId == null) {
      notifyListeners();
      return;
    }

    try {
      final persisted = await _repository.getSettlements(
        walletId: currentWalletId,
      );
      if (_walletId != currentWalletId) return;
      _applyPersistedSettlements(currentWalletId, persisted);

      _clearError();
      notifyListeners();
    } catch (error) {
      debugPrint(
        'Erro ao recarregar acertos após ação: $error',
      );

      notifyListeners();
    }
  }

  bool _canProcessSettlement(
    BalanceSettlementModel settlement,
  ) {
    final normalizedSettlementId = settlement.id.trim();

    if (normalizedSettlementId.isEmpty) {
      _setError(
        'Não foi possível identificar o acerto.',
      );
      return false;
    }

    if (isProcessing(normalizedSettlementId)) {
      return false;
    }

    return true;
  }

  BalanceSettlementModel? _findActiveSettlement({
    required String walletId,
    required String fromMemberId,
    required String toMemberId,
  }) {
    for (final settlement in _settlements) {
      final isSameSettlement =
          settlement.walletId == walletId &&
          settlement.fromMemberId == fromMemberId &&
          settlement.toMemberId == toMemberId &&
          !settlement.isSettled;

      if (isSameSettlement) {
        return settlement;
      }
    }

    return null;
  }

  void _replaceSettlement(
    BalanceSettlementModel updatedSettlement,
  ) {
    final index = _settlements.indexWhere(
      (settlement) =>
          settlement.id == updatedSettlement.id,
    );

    if (index == -1) {
      _settlements.insert(
        0,
        updatedSettlement,
      );
      return;
    }

    _settlements[index] = updatedSettlement;
  }

  void _setSettlementProcessing(
    String settlementId,
    bool isProcessing,
  ) {
    final normalizedSettlementId = settlementId.trim();

    if (normalizedSettlementId.isEmpty) {
      return;
    }

    if (isProcessing) {
      _processingSettlementIds.add(
        normalizedSettlementId,
      );
    } else {
      _processingSettlementIds.remove(
        normalizedSettlementId,
      );
    }

    notifyListeners();
  }

  void _setLoading(bool value) {
    if (_isLoading == value) {
      return;
    }

    _isLoading = value;
    notifyListeners();
  }

  void _setError(String message) {
    _errorMessage = message;
    notifyListeners();
  }

  void _clearError() {
    _errorMessage = null;
  }
}
